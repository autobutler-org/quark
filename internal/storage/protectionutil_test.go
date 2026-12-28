// cspell:ignore mmcblk protectionutil sda sdb sdc sdd

package storage_test

import (
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/storage"
)

var testNow = time.Date(2026, 4, 1, 12, 0, 0, 0, time.UTC)

// builtIn is the internal drive, a data drive unless it takes the backup role.
var builtIn = storage.Device{Serial: "", Name: "Built-in storage", DevicePath: "/dev/mmcblk0p2"}

func backupRole(serial string) storage.Role {
	return storage.Role{Serial: serial, Role: "snapshot-backup"}
}

func copyOf(backup, source string, at time.Time) storage.Copy {
	return storage.Copy{BackupSerial: backup, SourceSerial: source, CopiedAt: at}
}

func dataDrive(t *testing.T, got storage.StatusResult, serial string) storage.DataDrive {
	t.Helper()
	for _, drive := range got.DataDrives {
		if drive.Serial == serial {
			return drive
		}
	}
	t.Fatalf("no data drive %q in %+v", serial, got.DataDrives)
	return storage.DataDrive{}
}

func backupDrive(t *testing.T, got storage.StatusResult, serial string) storage.BackupDrive {
	t.Helper()
	for _, drive := range got.BackupDrives {
		if drive.Serial == serial {
			return drive
		}
	}
	t.Fatalf("no backup drive %q in %+v", serial, got.BackupDrives)
	return storage.BackupDrive{}
}

func TestStatus_NoBackupDrive(t *testing.T) {
	t.Parallel()
	got := storage.Status(storage.StatusParams{
		Now:     testNow,
		Roles:   []storage.Role{{Serial: "", Role: "default-storage"}},
		Devices: []storage.Device{builtIn},
	})
	if got.Level != storage.LevelUnprotected || got.NextStep != storage.NextStepAssignRole {
		t.Fatalf("status = %+v, want unprotected and assign-backup-role", got)
	}
	const want = "Built-in storage is only on this Quark. Assign the backup role to another drive."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
	if len(got.DataDrives) != 1 || got.DataDrives[0].Level != storage.LevelUnprotected {
		t.Fatalf("data drives = %+v, want built-in storage unprotected", got.DataDrives)
	}
	if got.DataDrives[0].Copies == nil || len(got.DataDrives[0].Copies) != 0 {
		t.Errorf("copies = %#v, want an empty list", got.DataDrives[0].Copies)
	}
	if got.BackupDrives == nil || len(got.BackupDrives) != 0 {
		t.Errorf("backup drives = %#v, want an empty list", got.BackupDrives)
	}
}

func TestStatus_OneFreshCopyIsBasic(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-storage.StaleAfter + time.Second)
	got := storage.Status(storage.StatusParams{
		Now:   testNow,
		Roles: []storage.Role{{Serial: "", Role: "default-storage"}, backupRole("usb-a")},
		Devices: []storage.Device{
			builtIn,
			{Serial: "usb-a", Name: "Backup A", DevicePath: "/dev/sdb1"},
		},
		Copies: []storage.Copy{
			copyOf("usb-a", "", testNow.Add(-storage.StaleAfter-time.Hour)),
			copyOf("usb-a", "", fresh),
		},
	})
	if got.Level != storage.LevelBasic || got.NextStep != storage.NextStepAssignRole {
		t.Fatalf("status = %+v, want basic and assign-backup-role", got)
	}
	const want = "Every drive has a copy on one backup drive. Add a second backup drive and keep it somewhere else."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
	data := dataDrive(t, got, "")
	if data.Name != "Built-in storage" || data.Level != storage.LevelBasic || len(data.Copies) != 1 {
		t.Fatalf("built-in = %+v, want basic with one copy", data)
	}
	if c := data.Copies[0]; c.BackupSerial != "usb-a" || c.BackupName != "Backup A" || !c.CopiedAt.Equal(fresh) || !c.Counts || c.Reason != "" {
		t.Errorf("copy = %+v, want the newest record on Backup A, counting", c)
	}
	backup := backupDrive(t, got, "usb-a")
	if backup.State != storage.BackupStateCurrent || backup.Name != "Backup A" {
		t.Errorf("backup = %+v, want current", backup)
	}
	if len(backup.Holds) != 1 || backup.Holds[0].Serial != "" || backup.Holds[0].Name != "Built-in storage" || !backup.Holds[0].CopiedAt.Equal(fresh) {
		t.Errorf("holds = %+v, want built-in storage at %v", backup.Holds, fresh)
	}
	if backup.NewestCopy == nil || !backup.NewestCopy.Equal(fresh) {
		t.Errorf("newest copy = %v, want %v", backup.NewestCopy, fresh)
	}
}

func TestStatus_TwoFreshCopiesAreProtected(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now:   testNow,
		Roles: []storage.Role{backupRole("usb-a"), backupRole("usb-b")},
		Devices: []storage.Device{
			builtIn,
			{Serial: "usb-a", Name: "Shelf", DevicePath: "/dev/sdb1"},
			{Serial: "usb-b", Name: "Office", DevicePath: "/dev/sdc1"},
		},
		Copies: []storage.Copy{copyOf("usb-a", "", fresh), copyOf("usb-b", "", fresh.Add(time.Minute))},
	})
	if got.Level != storage.LevelProtected || got.NextStep != storage.NextStepKeepElsewhere {
		t.Fatalf("status = %+v, want protected and keep-one-elsewhere", got)
	}
	const want = "Every drive is on two backup drives. Keep one somewhere else."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
	copies := dataDrive(t, got, "").Copies
	if len(copies) != 2 || copies[0].BackupSerial != "usb-b" || copies[1].BackupSerial != "usb-a" {
		t.Errorf("copies = %+v, want both, newest first", copies)
	}
}

// A backup drive is never a data drive, so a record of one backup drive on
// another is not reported, and only the drives holding files are judged.
func TestStatus_BackupDrivesAreNotDataDrives(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now: testNow,
		Roles: []storage.Role{
			backupRole("usb-a"), backupRole("usb-b"), {Serial: "main", Role: "default-storage"},
		},
		Devices: []storage.Device{
			builtIn,
			{Serial: "main", Name: "Main", DevicePath: "/dev/sdd1"},
			{Serial: "usb-a", Name: "A", DevicePath: "/dev/sdb1"},
			{Serial: "usb-b", Name: "B", DevicePath: "/dev/sdc1"},
		},
		Copies: []storage.Copy{
			copyOf("usb-a", "", fresh), copyOf("usb-a", "main", fresh), copyOf("usb-a", "usb-b", fresh),
		},
	})
	if len(got.DataDrives) != 2 || got.DataDrives[0].Serial != "" || got.DataDrives[1].Serial != "main" {
		t.Fatalf("data drives = %+v, want built-in storage and main", got.DataDrives)
	}
	if len(got.BackupDrives) != 2 {
		t.Fatalf("backup drives = %+v, want usb-a and usb-b", got.BackupDrives)
	}
	if holds := backupDrive(t, got, "usb-a").Holds; len(holds) != 2 {
		t.Errorf("usb-a holds = %+v, want only the two data drives", holds)
	}
	if got.Level != storage.LevelBasic || got.NextStep != storage.NextStepStartBackup {
		t.Errorf("status = %+v, want basic and start-backup onto usb-b", got)
	}
	if state := backupDrive(t, got, "usb-b").State; state != storage.BackupStateNoCopies {
		t.Errorf("usb-b state = %s, want no-copies", state)
	}
}

// A copy on built-in storage protects a USB main-storage drive (#4022), and a
// backup drive on the same disk as the data drive is no copy of it.
func TestStatus_DifferentDiskRule(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now: testNow,
		Roles: []storage.Role{
			backupRole(""), backupRole("main-part"), {Serial: "main", Role: "default-storage"},
		},
		Devices: []storage.Device{
			builtIn,
			{Serial: "main", Name: "Main", DevicePath: "/dev/sda1"},
			{Serial: "main-part", Name: "Same disk", DevicePath: "/dev/sda2"},
		},
		Copies: []storage.Copy{copyOf("", "main", fresh), copyOf("main-part", "main", fresh)},
	})
	main := dataDrive(t, got, "main")
	if main.Level != storage.LevelBasic || len(main.Copies) != 2 {
		t.Fatalf("main = %+v, want basic with two copies", main)
	}
	for _, c := range main.Copies {
		switch c.BackupSerial {
		case "":
			if !c.Counts || c.BackupName != "Built-in storage" {
				t.Errorf("copy on built-in storage = %+v, want it to count", c)
			}
		case "main-part":
			if c.Counts || c.Reason != storage.ReasonSameDisk {
				t.Errorf("copy on the same disk = %+v, want it not to count", c)
			}
		}
	}
	if len(got.DataDrives) != 1 {
		t.Errorf("data drives = %+v, want only main: built-in storage is a backup drive", got.DataDrives)
	}
	// The same-disk drive can never give main another copy, and nothing else can.
	if got.NextStep != storage.NextStepAssignRole {
		t.Errorf("next = %s, want assign-backup-role", got.NextStep)
	}
}

func TestStatus_StaleCopy(t *testing.T) {
	t.Parallel()
	// A copy exactly StaleAfter old is stale, matching backup_stale.
	stale := testNow.Add(-storage.StaleAfter)
	got := storage.Status(storage.StatusParams{
		Now:     testNow,
		Roles:   []storage.Role{backupRole("usb-a")},
		Devices: []storage.Device{builtIn, {Serial: "usb-a", Name: "A", DevicePath: "/dev/sdb1"}},
		Copies:  []storage.Copy{copyOf("usb-a", "", stale)},
	})
	if got.Level != storage.LevelUnprotected || got.NextStep != storage.NextStepStartBackup {
		t.Fatalf("status = %+v, want unprotected and start-backup", got)
	}
	const want = "Built-in storage has no recent backup. Back up onto your backup drive."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
	copies := dataDrive(t, got, "").Copies
	if len(copies) != 1 || copies[0].Counts || copies[0].Reason != storage.ReasonStale {
		t.Errorf("copies = %+v, want one stale copy", copies)
	}
	if state := backupDrive(t, got, "usb-a").State; state != storage.BackupStateBehind {
		t.Errorf("state = %s, want behind", state)
	}
}

func TestStatus_ReplaceSoonIsRetired(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now:   testNow,
		Roles: []storage.Role{backupRole("worn"), backupRole("good")},
		Devices: []storage.Device{
			builtIn,
			{Serial: "worn", Name: "Worn", DevicePath: "/dev/sdb1", ReplaceSoon: true},
			{Serial: "good", Name: "Good", DevicePath: "/dev/sdc1"},
		},
		Copies:    []storage.Copy{copyOf("worn", "", fresh), copyOf("good", "", fresh)},
		Receiving: []string{"worn"},
	})
	if got.Level != storage.LevelBasic || got.NextStep != storage.NextStepAssignRole {
		t.Fatalf("status = %+v, want basic and assign-backup-role", got)
	}
	for _, c := range dataDrive(t, got, "").Copies {
		if c.BackupSerial == "worn" && (c.Counts || c.Reason != storage.ReasonReplaceSoon) {
			t.Errorf("copy on the worn drive = %+v, want it not to count", c)
		}
	}
	if state := backupDrive(t, got, "worn").State; state != storage.BackupStateRetired {
		t.Errorf("worn state = %s, want retired before receiving", state)
	}
}

func TestStatus_TwoPartitionsOfOneBackupDiskCountOnce(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	for name, paths := range map[string][2]string{
		"mac":   {"/dev/disk3s1", "/dev/disk3s5"},
		"linux": {"/dev/sda1", "/dev/sda2"},
	} {
		t.Run(name, func(t *testing.T) {
			got := storage.Status(storage.StatusParams{
				Now:   testNow,
				Roles: []storage.Role{backupRole("part-b"), backupRole("part-a")},
				Devices: []storage.Device{
					builtIn,
					{Serial: "part-a", Name: "A", DevicePath: paths[0]},
					{Serial: "part-b", Name: "B", DevicePath: paths[1]},
				},
				Copies: []storage.Copy{copyOf("part-a", "", fresh), copyOf("part-b", "", fresh)},
			})
			if got.Level != storage.LevelBasic || got.NextStep != storage.NextStepAssignRole {
				t.Fatalf("status = %+v, want basic and assign-backup-role", got)
			}
			for _, c := range dataDrive(t, got, "").Copies {
				counts := c.BackupSerial == "part-a"
				if c.Counts != counts || (!counts && c.Reason != storage.ReasonDuplicateDisk) {
					t.Errorf("copy %+v, want only part-a to count", c)
				}
			}
		})
	}
}

// The whole Quark is as protected as its weakest data drive, and the next
// step names the backup drive that could give that drive another copy.
func TestStatus_LevelIsTheWeakestDataDrive(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now:   testNow,
		Roles: []storage.Role{backupRole("usb-a"), backupRole("usb-b")},
		Devices: []storage.Device{
			builtIn,
			{Serial: "photos", Name: "Photos", DevicePath: "/dev/sdd1"},
			{Serial: "usb-a", Name: "A", DevicePath: "/dev/sdb1"},
			{Serial: "usb-b", Name: "B", DevicePath: "/dev/sdc1"},
		},
		Copies: []storage.Copy{
			copyOf("usb-a", "", fresh), copyOf("usb-b", "", fresh), copyOf("usb-a", "photos", fresh),
		},
	})
	if dataDrive(t, got, "").Level != storage.LevelProtected || dataDrive(t, got, "photos").Level != storage.LevelBasic {
		t.Fatalf("data drives = %+v, want built-in protected and photos basic", got.DataDrives)
	}
	if got.Level != storage.LevelBasic || got.NextStep != storage.NextStepStartBackup {
		t.Fatalf("status = %+v, want basic and start-backup", got)
	}
	const want = "Every drive has a copy on one backup drive. Back up onto your other backup drive."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
	if state := backupDrive(t, got, "usb-a").State; state != storage.BackupStateCurrent {
		t.Errorf("usb-a = %s, want current", state)
	}
	if state := backupDrive(t, got, "usb-b").State; state != storage.BackupStateBehind {
		t.Errorf("usb-b = %s, want behind: it lacks photos", state)
	}
}

// An unplugged backup drive is away, and its records still count.
func TestStatus_AwayAndReceiving(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now: testNow,
		Roles: []storage.Role{
			{Serial: "gone", Role: "snapshot-backup", Name: "Offsite"},
			backupRole("busy"),
		},
		Devices:   []storage.Device{builtIn, {Serial: "busy", Name: "Busy", DevicePath: "/dev/sdb1"}},
		Copies:    []storage.Copy{copyOf("gone", "", fresh)},
		Receiving: []string{"busy"},
	})
	gone := backupDrive(t, got, "gone")
	if gone.State != storage.BackupStateAway || gone.Name != "Offsite" {
		t.Errorf("gone = %+v, want away and named from its role", gone)
	}
	if got.Level != storage.LevelBasic {
		t.Errorf("level = %s, want basic from the away drive's record", got.Level)
	}
	if state := backupDrive(t, got, "busy").State; state != storage.BackupStateReceiving {
		t.Errorf("busy = %s, want receiving", state)
	}
	if b := backupDrive(t, got, "busy"); b.Holds == nil || len(b.Holds) != 0 || b.NewestCopy != nil {
		t.Errorf("busy = %+v, want no holds and no newest copy", b)
	}
}

// Two unplugged backup drives have no paths. Each stands alone, so both count.
func TestStatus_EmptyDevicePathStandsAlone(t *testing.T) {
	t.Parallel()
	fresh := testNow.Add(-time.Hour)
	got := storage.Status(storage.StatusParams{
		Now:     testNow,
		Roles:   []storage.Role{backupRole("usb-a"), backupRole("usb-b")},
		Devices: []storage.Device{{Serial: "", Name: "Built-in storage"}},
		Copies:  []storage.Copy{copyOf("usb-a", "", fresh), copyOf("usb-b", "", fresh)},
	})
	if got.Level != storage.LevelProtected {
		t.Errorf("level = %s, want protected (%+v)", got.Level, got.DataDrives)
	}
}

// A copy its backup drive's last check found damaged stops counting, with
// its own reason, and the drive is behind; a copy made after that check
// counts until it is checked. A drive that is away keeps its last result.
func TestStatus_FailedCheck(t *testing.T) {
	t.Parallel()
	copied := testNow.Add(-48 * time.Hour)
	checked := testNow.Add(-24 * time.Hour)
	params := storage.StatusParams{
		Now:   testNow,
		Roles: []storage.Role{{Serial: "", Role: "default-storage"}, backupRole("usb-a"), backupRole("usb-b")},
		Devices: []storage.Device{
			builtIn,
			{Serial: "usb-a", Name: "Backup A", DevicePath: "/dev/sdb1"},
		},
		Copies: []storage.Copy{copyOf("usb-a", "", copied), copyOf("usb-b", "", copied)},
		Checks: []storage.DriveCheck{
			{BackupSerial: "usb-a", CheckedAt: checked, Passed: false},
			{BackupSerial: "usb-b", CheckedAt: checked, Passed: true},
		},
	}
	got := storage.Status(params)
	if got.Level != storage.LevelBasic || got.Copies != 1 {
		t.Fatalf("status = %+v, want basic with one counting copy", got)
	}
	if got.LastCheckedAt == nil || !got.LastCheckedAt.Equal(checked) {
		t.Errorf("lastCheckedAt = %v, want %v", got.LastCheckedAt, checked)
	}
	for _, c := range dataDrive(t, got, "").Copies {
		if c.BackupSerial == "usb-a" && (c.Counts || c.Reason != storage.ReasonCheckFailed) {
			t.Errorf("copy on usb-a = %+v, want not counting because its check failed", c)
		}
	}
	a := backupDrive(t, got, "usb-a")
	if a.State != storage.BackupStateBehind || a.LastCheck == nil || a.LastCheck.Passed || !a.LastCheck.CheckedAt.Equal(checked) {
		t.Errorf("usb-a = %+v, want behind with its failed check", a)
	}
	if b := backupDrive(t, got, "usb-b"); b.State != storage.BackupStateAway || b.LastCheck == nil || !b.LastCheck.Passed {
		t.Errorf("usb-b = %+v, want away and keeping its passed check", b)
	}

	params.Copies = []storage.Copy{copyOf("usb-a", "", testNow.Add(-time.Hour)), copyOf("usb-b", "", copied)}
	got = storage.Status(params)
	if got.Level != storage.LevelProtected || got.Copies != 2 || got.LastCheckedAt != nil {
		t.Errorf("status after a newer copy = %+v, want protected, two copies, and no check time until it is checked", got)
	}
}

// With every copy dropped by a failed check, the sentence says so.
func TestStatus_FailedCheckSentence(t *testing.T) {
	t.Parallel()
	got := storage.Status(storage.StatusParams{
		Now:     testNow,
		Roles:   []storage.Role{{Serial: "", Role: "default-storage"}, backupRole("usb-a")},
		Devices: []storage.Device{builtIn, {Serial: "usb-a", Name: "Backup A", DevicePath: "/dev/sdb1"}},
		Copies:  []storage.Copy{copyOf("usb-a", "", testNow.Add(-48*time.Hour))},
		Checks:  []storage.DriveCheck{{BackupSerial: "usb-a", CheckedAt: testNow.Add(-time.Hour)}},
	})
	if got.Level != storage.LevelUnprotected || got.Copies != 0 || got.LastCheckedAt != nil {
		t.Fatalf("status = %+v, want unprotected with no copies", got)
	}
	const want = "The backup of Built-in storage failed its last check. Back up onto your backup drive."
	if got.Sentence != want {
		t.Errorf("sentence = %q, want %q", got.Sentence, want)
	}
}
