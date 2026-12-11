package storage

import (
	"path"
	"slices"
	"strings"
	"time"
)

// StaleAfter is how old a copy may be and still count. It is the same 30-day
// window docs/architecture/backup.md uses for backup_stale.
const StaleAfter = 30 * 24 * time.Hour

// Level is how protected the files are.
type Level string

const (
	// LevelUnprotected means no counting copy.
	LevelUnprotected Level = "unprotected"
	// LevelBasic means exactly one counting copy, after partitions of one disk are grouped.
	LevelBasic Level = "basic"
	// LevelProtected means two or more counting copies.
	LevelProtected Level = "protected"
)

// NextStep is the one action the status recommends.
type NextStep string

const (
	// NextStepAssignRole means give the snapshot-backup role to another drive:
	// no backup drive can give the weakest data drive another counting copy.
	NextStepAssignRole NextStep = "assign-backup-role"
	// NextStepStartBackup means a backup drive could give the weakest data
	// drive another counting copy by backing up onto it.
	NextStepStartBackup NextStep = "start-backup"
	// NextStepKeepElsewhere means every data drive is protected; keep one backup drive somewhere else.
	NextStepKeepElsewhere NextStep = "keep-one-elsewhere"
)

// BackupState is where one backup drive stands.
type BackupState string

const (
	// BackupStateRetired means its health verdict is Replace soon, so none of its copies count.
	BackupStateRetired BackupState = "retired"
	// BackupStateReceiving means a snapshot backup onto it is pending or running.
	BackupStateReceiving BackupState = "receiving"
	// BackupStateAway means it holds the role and is not connected. Its copies still count.
	BackupStateAway BackupState = "away"
	// BackupStateNoCopies means it holds no copy of any drive yet.
	BackupStateNoCopies BackupState = "no-copies"
	// BackupStateCurrent means it holds a copy inside StaleAfter of every data drive on another disk.
	BackupStateCurrent BackupState = "current"
	// BackupStateBehind means a data drive's copy is missing or older than StaleAfter.
	BackupStateBehind BackupState = "behind"
)

const (
	// ReasonStale is why a copy older than StaleAfter does not count.
	ReasonStale = "This copy is more than 30 days old."
	// ReasonSameDisk is why a copy on the same physical disk as its data drive does not count.
	ReasonSameDisk = "This copy is on the same disk as the drive."
	// ReasonDuplicateDisk is why a second partition of a backup disk that already counts does not count.
	ReasonDuplicateDisk = "This copy is on the same disk as another copy of the drive."
	// ReasonReplaceSoon is why a copy on a drive whose health verdict is Replace soon does not count.
	ReasonReplaceSoon = "The drive holding this copy should be replaced soon, so the copy does not count."
)

// Role is the role assigned to one device. Serial is empty for the internal
// drive. Name is what to call the drive when it is not connected.
type Role struct {
	Serial string
	Role   string
	Name   string
}

// Device is one connected device. DevicePath is the partition path, such as
// /dev/disk3s5 or /dev/sda1. An empty DevicePath stands alone.
type Device struct {
	Serial     string
	Name       string
	DevicePath string
	// ReplaceSoon is true when the drive's health verdict is replace soon. Its
	// copies do not count. Watch and Unknown leave this false and still
	// follow the 30-day rule.
	ReplaceSoon bool
}

// Copy is a backup drive's copy of one data drive: a run on the backup drive
// naming the data drive, dated when the run completed. The newest per pair is
// the one that counts.
type Copy struct {
	BackupSerial string
	SourceSerial string
	CopiedAt     time.Time
}

// StatusParams is everything [Status] needs. The caller has already loaded it.
type StatusParams struct {
	// Now is the time staleness is judged against. The zero time means time.Now.
	Now time.Time
	// Roles are the device roles, including default-storage and unassigned.
	Roles []Role
	// Devices are the connected devices, internal included. A role whose
	// serial is missing here is an unplugged drive: it has no path and stands
	// alone.
	Devices []Device
	// Copies are the copies the backup drives' runs hold.
	Copies []Copy
	// Receiving are the backup drives a snapshot backup is pending or running onto.
	Receiving []string
}

// DataDriveCopy is one backup drive's copy of a data drive.
type DataDriveCopy struct {
	BackupSerial string    `json:"backupSerial"`
	BackupName   string    `json:"backupName"`
	CopiedAt     time.Time `json:"copiedAt"`
	// Counts is whether this copy protects the drive.
	Counts bool `json:"counts"`
	// Reason is why Counts is false. Empty when Counts is true.
	Reason string `json:"reason"`
}

// DataDrive is one drive holding files, and the copies of it.
type DataDrive struct {
	// Serial is empty for built-in storage.
	Serial string `json:"serial"`
	Name   string `json:"name"`
	Level  Level  `json:"level" enum:"unprotected,basic,protected"`
	// Copies is one per backup drive with a copy of this drive, newest first.
	Copies []DataDriveCopy `json:"copies"`
}

// HeldCopy is one data drive a backup drive holds a copy of.
type HeldCopy struct {
	Serial   string    `json:"serial"`
	Name     string    `json:"name"`
	CopiedAt time.Time `json:"copiedAt"`
}

// BackupDrive is one snapshot-backup drive and what it holds.
type BackupDrive struct {
	Serial string      `json:"serial"`
	Name   string      `json:"name"`
	State  BackupState `json:"state" enum:"no-copies,receiving,current,behind,away,retired"`
	// Holds is one per current data drive this drive has a copy of, newest first.
	Holds []HeldCopy `json:"holds"`
	// NewestCopy is the newest of Holds. Nil when Holds is empty.
	NewestCopy *time.Time `json:"newestCopy"`
}

// StatusResult is how protected the files are, and what to do next.
type StatusResult struct {
	// Level is the weakest data drive's. Unprotected when there is none.
	Level    Level    `json:"level" enum:"unprotected,basic,protected"`
	Sentence string   `json:"sentence"`
	NextStep NextStep `json:"nextStep" enum:"assign-backup-role,start-backup,keep-one-elsewhere"`
	// DataDrives is ordered by serial, so built-in storage comes first.
	DataDrives []DataDrive `json:"dataDrives"`
	// BackupDrives is ordered by serial.
	BackupDrives []BackupDrive `json:"backupDrives"`
}

// Status derives the protection level from roles, devices, and copies.
// It does not open the database or the filesystem.
func Status(params StatusParams) StatusResult {
	now := params.Now
	if now.IsZero() {
		now = time.Now()
	}
	in := collect(params)

	dataDrives := make([]DataDrive, 0, len(in.data))
	for _, data := range in.data {
		dataDrives = append(dataDrives, judgeDataDrive(data, in, now))
	}
	backupDrives := make([]BackupDrive, 0, len(in.backups))
	for _, backup := range in.backups {
		backupDrives = append(backupDrives, judgeBackupDrive(backup, in, now))
	}

	weakest := -1
	for i, data := range dataDrives {
		if weakest < 0 || levelRank(data.Level) < levelRank(dataDrives[weakest].Level) {
			weakest = i
		}
	}
	level := LevelUnprotected
	next := NextStepAssignRole
	sentence := "No drive holds files to back up. Assign the backup role to another drive."
	if weakest >= 0 {
		level = dataDrives[weakest].Level
		next = chooseNextStep(in.data[weakest], dataDrives[weakest], in)
		sentence = describe(dataDrives[weakest], next)
	}
	return StatusResult{
		Level:        level,
		Sentence:     sentence,
		NextStep:     next,
		DataDrives:   dataDrives,
		BackupDrives: backupDrives,
	}
}

const roleSnapshotBackup = "snapshot-backup"

// drive is one data or backup drive joined with its device.
type drive struct {
	serial      string
	name        string
	diskKey     string
	connected   bool
	replaceSoon bool
}

// inputs is StatusParams joined up: the data drives and backup drives, each
// ordered by serial, and the newest copy per backup drive and data drive.
type inputs struct {
	data      []drive
	backups   []drive
	copies    map[string]map[string]time.Time
	receiving map[string]bool
}

// collect joins roles, devices, and copies into data drives and backup
// drives, each ordered by serial.
func collect(params StatusParams) inputs {
	devices := make(map[string]Device, len(params.Devices))
	for _, device := range params.Devices {
		prev, ok := devices[device.Serial]
		if !ok || (prev.DevicePath == "" && device.DevicePath != "") {
			devices[device.Serial] = device
		}
	}

	in := inputs{
		copies:    make(map[string]map[string]time.Time),
		receiving: make(map[string]bool, len(params.Receiving)),
	}
	isBackup := make(map[string]bool)
	for _, role := range params.Roles {
		if role.Role != roleSnapshotBackup || isBackup[role.Serial] {
			continue
		}
		isBackup[role.Serial] = true
		device, connected := devices[role.Serial]
		name := device.Name
		if name == "" {
			name = role.Name
		}
		in.backups = append(in.backups, drive{
			serial:      role.Serial,
			name:        name,
			diskKey:     groupKey(role.Serial, device.DevicePath),
			connected:   connected,
			replaceSoon: device.ReplaceSoon,
		})
	}
	for serial, device := range devices {
		if isBackup[serial] {
			continue
		}
		in.data = append(in.data, drive{
			serial:    serial,
			name:      device.Name,
			diskKey:   groupKey(serial, device.DevicePath),
			connected: true,
		})
	}
	bySerial := func(a, b drive) int { return strings.Compare(a.serial, b.serial) }
	slices.SortFunc(in.backups, bySerial)
	slices.SortFunc(in.data, bySerial)

	for _, c := range params.Copies {
		if c.CopiedAt.IsZero() {
			continue
		}
		held := in.copies[c.BackupSerial]
		if held == nil {
			held = make(map[string]time.Time)
			in.copies[c.BackupSerial] = held
		}
		if prev, ok := held[c.SourceSerial]; !ok || c.CopiedAt.After(prev) {
			held[c.SourceSerial] = c.CopiedAt
		}
	}
	for _, serial := range params.Receiving {
		in.receiving[serial] = true
	}
	return in
}

// judgeDataDrive lists every backup drive's copy of data, says which count,
// and derives its level. Of two counting copies on one backup disk, the newer
// counts, then the lower serial.
func judgeDataDrive(data drive, in inputs, now time.Time) DataDrive {
	copies := make([]DataDriveCopy, 0)
	disks := make([]string, 0)
	for _, backup := range in.backups {
		at, ok := in.copies[backup.serial][data.serial]
		if !ok {
			continue
		}
		c := DataDriveCopy{BackupSerial: backup.serial, BackupName: backup.name, CopiedAt: at}
		switch {
		case backup.replaceSoon:
			c.Reason = ReasonReplaceSoon
		case backup.diskKey == data.diskKey:
			c.Reason = ReasonSameDisk
		case now.Sub(at) >= StaleAfter:
			c.Reason = ReasonStale
		}
		copies = append(copies, c)
		disks = append(disks, backup.diskKey)
	}

	counting := 0
	chosen := make(map[string]int)
	for i := range copies {
		if copies[i].Reason != "" {
			continue
		}
		j, ok := chosen[disks[i]]
		switch {
		case !ok:
			chosen[disks[i]] = i
			counting++
		case copies[i].CopiedAt.After(copies[j].CopiedAt):
			copies[j].Reason = ReasonDuplicateDisk
			chosen[disks[i]] = i
		default:
			copies[i].Reason = ReasonDuplicateDisk
		}
	}
	for i := range copies {
		copies[i].Counts = copies[i].Reason == ""
	}
	slices.SortStableFunc(copies, func(a, b DataDriveCopy) int { return b.CopiedAt.Compare(a.CopiedAt) })

	level := LevelUnprotected
	switch {
	case counting >= 2:
		level = LevelProtected
	case counting == 1:
		level = LevelBasic
	}
	return DataDrive{Serial: data.serial, Name: data.name, Level: level, Copies: copies}
}

// judgeBackupDrive lists the data drives backup holds a copy of and where it
// stands. The first state that applies wins.
func judgeBackupDrive(backup drive, in inputs, now time.Time) BackupDrive {
	held := in.copies[backup.serial]
	holds := make([]HeldCopy, 0)
	current := true
	for _, data := range in.data {
		at, ok := held[data.serial]
		if ok {
			holds = append(holds, HeldCopy{Serial: data.serial, Name: data.name, CopiedAt: at})
		}
		if data.diskKey != backup.diskKey && (!ok || now.Sub(at) >= StaleAfter) {
			current = false
		}
	}
	slices.SortStableFunc(holds, func(a, b HeldCopy) int { return b.CopiedAt.Compare(a.CopiedAt) })

	result := BackupDrive{Serial: backup.serial, Name: backup.name, Holds: holds}
	if len(holds) > 0 {
		newest := holds[0].CopiedAt
		result.NewestCopy = &newest
	}
	switch {
	case backup.replaceSoon:
		result.State = BackupStateRetired
	case in.receiving[backup.serial]:
		result.State = BackupStateReceiving
	case !backup.connected:
		result.State = BackupStateAway
	case len(held) == 0:
		result.State = BackupStateNoCopies
	case current:
		result.State = BackupStateCurrent
	default:
		result.State = BackupStateBehind
	}
	return result
}

// chooseNextStep picks the one recommendation from the weakest data drive's
// view. A backup drive that could add a counting copy of it asks for a
// backup. Otherwise the next copy needs a drive that does not have the role
// yet.
func chooseNextStep(weakest drive, judged DataDrive, in inputs) NextStep {
	if judged.Level == LevelProtected {
		return NextStepKeepElsewhere
	}
	counted := make(map[string]bool)
	for _, backup := range in.backups {
		for _, c := range judged.Copies {
			if c.Counts && c.BackupSerial == backup.serial {
				counted[backup.diskKey] = true
			}
		}
	}
	for _, backup := range in.backups {
		if !backup.replaceSoon && backup.diskKey != weakest.diskKey && !counted[backup.diskKey] {
			return NextStepStartBackup
		}
	}
	return NextStepAssignRole
}

// describe is one plain sentence about the whole Quark from its weakest data
// drive's view.
func describe(weakest DataDrive, next NextStep) string {
	switch weakest.Level {
	case LevelProtected:
		return "Every drive is on two backup drives. Keep one somewhere else."
	case LevelBasic:
		if next == NextStepStartBackup {
			return "Every drive has a copy on one backup drive. Back up onto your other backup drive."
		}
		return "Every drive has a copy on one backup drive. Add a second backup drive and keep it somewhere else."
	}
	lead := weakest.Name + " is only on this Quark."
	if len(weakest.Copies) > 0 {
		lead = weakest.Name + " has no recent backup."
	}
	if next == NextStepStartBackup {
		return lead + " Back up onto your backup drive."
	}
	return lead + " Assign the backup role to another drive."
}

// levelRank orders levels from weakest to strongest.
func levelRank(level Level) int {
	return map[Level]int{LevelBasic: 1, LevelProtected: 2}[level]
}

// groupKey is the whole disk a drive belongs to. An empty device path gets a
// key nothing else shares, so an unplugged drive stands alone.
func groupKey(serial, devicePath string) string {
	if key := wholeDiskKey(devicePath); key != "" {
		return "disk:" + key
	}
	return "serial:" + serial
}

// wholeDiskKey is the physical disk a partition path names.
// /dev/disk3s5 and /dev/disk3s1 share disk3. /dev/sda1 and /dev/sda2 share sda.
// An empty path returns an empty key.
func wholeDiskKey(devicePath string) string {
	base := path.Base(devicePath)
	if devicePath == "" || base == "." || base == "/" {
		return ""
	}
	if key, ok := macDiskKey(base); ok {
		return key
	}
	if key, ok := prefixedPartitionKey(base, "nvme"); ok {
		return key
	}
	if key, ok := prefixedPartitionKey(base, "mmcblk"); ok {
		return key
	}
	if key, ok := letterDiskKey(base); ok {
		return key
	}
	return base
}

// macDiskKey matches disk3, disk3s5, and disk3s1s1. The number before the
// first "s" is the whole disk.
func macDiskKey(base string) (string, bool) {
	rest, ok := strings.CutPrefix(base, "disk")
	if !ok || rest == "" || rest[0] < '0' || rest[0] > '9' {
		return "", false
	}
	i := 0
	for i < len(rest) && rest[i] >= '0' && rest[i] <= '9' {
		i++
	}
	disk := "disk" + rest[:i]
	for i < len(rest) {
		if rest[i] != 's' {
			return "", false
		}
		j := i + 1
		for j < len(rest) && rest[j] >= '0' && rest[j] <= '9' {
			j++
		}
		if j == i+1 {
			return "", false
		}
		i = j
	}
	return disk, true
}

// prefixedPartitionKey matches nvme0n1p2 and mmcblk0p1. A trailing "p" plus
// digits is the partition; the rest is the whole disk.
func prefixedPartitionKey(base, prefix string) (string, bool) {
	if !strings.HasPrefix(base, prefix) {
		return "", false
	}
	if i := strings.LastIndex(base, "p"); i > len(prefix) && allDigits(base[i+1:]) {
		return base[:i], true
	}
	return base, true
}

// letterDiskKey matches sda1 and vda2. The trailing digits are the
// partition. A name that is already just the letters is the whole disk.
func letterDiskKey(base string) (string, bool) {
	i := 0
	for i < len(base) && base[i] >= 'a' && base[i] <= 'z' {
		i++
	}
	if i == 0 {
		return "", false
	}
	if i == len(base) {
		return base, true
	}
	if !allDigits(base[i:]) {
		return "", false
	}
	return base[:i], true
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
