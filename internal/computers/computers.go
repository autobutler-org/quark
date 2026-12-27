// Package computers owns what an account's computers last said about
// their folder backup, and its HTTP routes (#5579).
//
// It holds counts, never the name of a file or folder: the lists of what
// failed, was skipped or was deleted stay on the computer.
package computers

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// MaxComputers is how many computers one account may have in its list.
	MaxComputers = 50
	// MaxReportBytes caps a report's JSON body.
	MaxReportBytes int64 = 16 << 10
	// MaxNameLen caps a computer's name, in characters.
	MaxNameLen = 120
	// MaxTargetSerialLen caps a storage device's serial, in bytes.
	MaxTargetSerialLen = 128
	// MaxSkipReasons is how many reasons for skipping one report may count.
	MaxSkipReasons = 32
	// MaxCount is the largest count a report may hold.
	MaxCount int64 = 1_000_000_000

	// OfflineAfter is how long without a report makes a computer offline. A
	// running app scans, and so reports, every 6 hours.
	OfflineAfter = 24 * time.Hour
	// StalledAfter is how long without a finished run makes a backup stalled,
	// as for a phone.
	StalledAfter = 7 * 24 * time.Hour
)

var (
	// ErrInvalidReport is returned for a report that cannot be stored.
	ErrInvalidReport = errors.New("invalid computer backup report")
	// ErrTooManyComputers is returned for a new computer on an account that
	// already has [MaxComputers].
	ErrTooManyComputers = errors.New("this account has too many computers; remove one first")
	// ErrNotFound is returned when the account has no such computer.
	ErrNotFound = errors.New("no such computer")

	clientIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{8,64}$`)
	// skipReasonPattern takes a word and nothing that could be a path. Any
	// word is stored, so a newer app's reason is counted by an older Quark.
	skipReasonPattern = regexp.MustCompile(`^[A-Za-z]{1,40}$`)
)

// State is the one thing most worth saying about a computer's backup.
type State string

// The states, the first that applies winning. Every count is in the answer
// beside it, so a reader can say more.
const (
	// StateOff is a backup that is turned off or has no folder to back up.
	StateOff State = "off"
	// StateDriveOffline is a backup whose storage device is not attached.
	StateDriveOffline State = "driveOffline"
	// StateFolderMissing is a folder that was missing or unreadable, so what
	// is in it was not checked.
	StateFolderMissing State = "folderMissing"
	// StateFailed is files that could not be backed up.
	StateFailed State = "failed"
	// StateStalled is no finished run for [StalledAfter].
	StateStalled State = "stalled"
	// StateOffline is no report for [OfflineAfter].
	StateOffline State = "offline"
	// StateFilesLeft is files still to send, or a first run not finished.
	StateFilesLeft State = "filesLeft"
	// StateUpToDate is none of the above. Files skipped or deleted on the
	// Quark do not change it and are to be shown beside it.
	StateUpToDate State = "upToDate"
)

// Report is what a computer says about its backup. The four file counts do
// not overlap, and none of them counts a skipped file.
type Report struct {
	// Name is what the person calls the computer.
	Name string
	// BackupEnabled is whether folder backup is turned on.
	BackupEnabled bool
	// TargetSerial is the storage device it backs up to, empty for built-in
	// storage.
	TargetSerial string
	// FilesBackedUp is how many files are on the Quark as they are now.
	FilesBackedUp int64
	// FilesLeft is how many are still to be sent.
	FilesLeft int64
	// FilesFailed is how many could not be sent.
	FilesFailed int64
	// FilesDeletedOnQuark is how many were backed up and then deleted there.
	FilesDeletedOnQuark int64
	// Skipped is how many files or folders were left out, by reason.
	Skipped map[string]int64
	// Folders is how many folders were added, and FoldersMissing and
	// FoldersUnreadable how many of them could not be checked.
	Folders, FoldersMissing, FoldersUnreadable int64
	// LastFinishedAt is when a whole run last finished. Nil until one has.
	LastFinishedAt *time.Time
}

// validate trims and checks the report in place.
func (r *Report) validate() error {
	r.Name = strings.TrimSpace(r.Name)
	if r.Name == "" || utf8.RuneCountInString(r.Name) > MaxNameLen || strings.ContainsFunc(r.Name, unicode.IsControl) {
		return fmt.Errorf("%w: the name must be 1 to %d characters", ErrInvalidReport, MaxNameLen)
	}
	if len(r.TargetSerial) > MaxTargetSerialLen || strings.ContainsFunc(r.TargetSerial, unicode.IsControl) {
		return fmt.Errorf("%w: the storage device serial is not valid", ErrInvalidReport)
	}
	for _, count := range []int64{
		r.FilesBackedUp, r.FilesLeft, r.FilesFailed, r.FilesDeletedOnQuark,
		r.Folders, r.FoldersMissing, r.FoldersUnreadable,
	} {
		if count < 0 || count > MaxCount {
			return fmt.Errorf("%w: a count must be 0 to %d", ErrInvalidReport, MaxCount)
		}
	}
	if r.FoldersMissing+r.FoldersUnreadable > r.Folders {
		return fmt.Errorf("%w: more folders are missing or unreadable than there are", ErrInvalidReport)
	}
	if len(r.Skipped) > MaxSkipReasons {
		return fmt.Errorf("%w: at most %d reasons for skipping", ErrInvalidReport, MaxSkipReasons)
	}
	for reason, count := range r.Skipped {
		if !skipReasonPattern.MatchString(reason) || count < 0 || count > MaxCount {
			return fmt.Errorf("%w: a reason for skipping must be 1 to 40 letters with a count of 0 to %d", ErrInvalidReport, MaxCount)
		}
	}
	return nil
}

// Save stores what an account's computer says about its backup at now, the
// Quark's clock, replacing what it said before and adding the computer if it
// is new. A finish later than now, from a computer whose clock runs ahead, is
// stored as now.
func Save(ctx context.Context, queries db.Querier, userID int64, clientID string, report Report, now time.Time) error {
	if !clientIDPattern.MatchString(clientID) {
		return fmt.Errorf("%w: the computer id must be 8 to 64 letters, digits, hyphens or underscores", ErrInvalidReport)
	}
	if err := report.validate(); err != nil {
		return err
	}
	counted := make(map[string]int64, len(report.Skipped))
	for reason, count := range report.Skipped {
		if count > 0 {
			counted[reason] = count
		}
	}
	skipped, err := json.Marshal(counted)
	if err != nil {
		return fmt.Errorf("encode the skipped counts: %w", err)
	}
	params := db.ReportComputerBackupParams{
		UserID:              userID,
		ClientID:            clientID,
		Name:                report.Name,
		BackupEnabled:       report.BackupEnabled,
		TargetSerial:        report.TargetSerial,
		FilesBackedUp:       report.FilesBackedUp,
		FilesLeft:           report.FilesLeft,
		FilesFailed:         report.FilesFailed,
		FilesDeletedOnQuark: report.FilesDeletedOnQuark,
		Skipped:             string(skipped),
		Folders:             report.Folders,
		FoldersMissing:      report.FoldersMissing,
		FoldersUnreadable:   report.FoldersUnreadable,
		ReportedAt:          now.UTC(),
		MaxComputers:        MaxComputers,
	}
	if finished := report.LastFinishedAt; finished != nil {
		params.LastFinishedAt.Valid = true
		params.LastFinishedAt.Time = finished.UTC()
		if finished.After(now) {
			params.LastFinishedAt.Time = now.UTC()
		}
	}
	written, err := queries.ReportComputerBackup(ctx, params)
	if err != nil {
		return fmt.Errorf("store the computer backup report: %w", err)
	}
	if written == 0 {
		return ErrTooManyComputers
	}
	return nil
}

// Computer is one of an account's computers as it last reported.
type Computer struct {
	// ID is the id the app made up and keeps on the computer.
	ID string `json:"id"`
	// Name is what the person calls the computer.
	Name string `json:"name"`
	// State is off, driveOffline, folderMissing, failed, stalled, offline,
	// filesLeft or upToDate: the first of them that applies.
	State State `json:"state"`
	// BackupEnabled is whether folder backup is turned on.
	BackupEnabled bool `json:"backupEnabled"`
	// TargetSerial is the storage device it backs up to, empty for built-in
	// storage.
	TargetSerial string `json:"targetSerial"`
	// TargetDriveOnline is whether that device is attached now.
	TargetDriveOnline bool `json:"targetDriveOnline"`
	// FilesTotal is the sum of the four file counts below, which do not
	// overlap. Skipped files are not in it.
	FilesTotal int64 `json:"filesTotal"`
	// FilesBackedUp is how many files were on the Quark.
	FilesBackedUp int64 `json:"filesBackedUp"`
	// FilesLeft is how many were still to be sent.
	FilesLeft int64 `json:"filesLeft"`
	// FilesFailed is how many could not be sent.
	FilesFailed int64 `json:"filesFailed"`
	// FilesDeletedOnQuark is how many were backed up and then deleted on the
	// Quark.
	FilesDeletedOnQuark int64 `json:"filesDeletedOnQuark"`
	// Skipped is how many files or folders were left out, by reason. A reason
	// that skipped nothing is absent.
	Skipped map[string]int64 `json:"skipped"`
	// Folders is how many folders the person added.
	Folders int64 `json:"folders"`
	// FoldersMissing is how many of them were not there.
	FoldersMissing int64 `json:"foldersMissing"`
	// FoldersUnreadable is how many of them could not be read.
	FoldersUnreadable int64 `json:"foldersUnreadable"`
	// LastFinishedAt is when a whole run last finished; absent until one has.
	LastFinishedAt *time.Time `json:"lastFinishedAt,omitempty"`
	// ReportedAt is when the computer said all this, by the Quark's clock.
	ReportedAt time.Time `json:"reportedAt"`
}

// List returns an account's computers, the first to report first, with each
// one's state as of now.
func List(ctx context.Context, queries db.Querier, registry vfs.Registry, userID int64, now time.Time) ([]Computer, error) {
	rows, err := queries.ListComputerBackups(ctx, userID)
	if err != nil {
		return nil, fmt.Errorf("list computer backups: %w", err)
	}
	computers := make([]Computer, 0, len(rows))
	for _, row := range rows {
		computer := Computer{
			ID:                  row.ClientID,
			Name:                row.Name,
			BackupEnabled:       row.BackupEnabled,
			TargetSerial:        row.TargetSerial,
			TargetDriveOnline:   driveOnline(registry, row.TargetSerial),
			FilesTotal:          row.FilesBackedUp + row.FilesLeft + row.FilesFailed + row.FilesDeletedOnQuark,
			FilesBackedUp:       row.FilesBackedUp,
			FilesLeft:           row.FilesLeft,
			FilesFailed:         row.FilesFailed,
			FilesDeletedOnQuark: row.FilesDeletedOnQuark,
			Folders:             row.Folders,
			FoldersMissing:      row.FoldersMissing,
			FoldersUnreadable:   row.FoldersUnreadable,
			ReportedAt:          row.ReportedAt,
		}
		if row.LastFinishedAt.Valid {
			computer.LastFinishedAt = &row.LastFinishedAt.Time
		}
		if err := json.Unmarshal([]byte(row.Skipped), &computer.Skipped); err != nil {
			return nil, fmt.Errorf("read the skipped counts: %w", err)
		}
		computer.State = computer.stateAt(now, row.CreatedAt)
		computers = append(computers, computer)
	}
	return computers, nil
}

// stateAt picks the computer's state. A computer that never finished a run is
// stalled counting from its first report.
func (c Computer) stateAt(now, firstReportedAt time.Time) State {
	finished := firstReportedAt
	if c.LastFinishedAt != nil {
		finished = *c.LastFinishedAt
	}
	switch {
	case !c.BackupEnabled || c.Folders == 0:
		return StateOff
	case !c.TargetDriveOnline:
		return StateDriveOffline
	case c.FoldersMissing > 0 || c.FoldersUnreadable > 0:
		return StateFolderMissing
	case c.FilesFailed > 0:
		return StateFailed
	case now.Sub(finished) > StalledAfter:
		return StateStalled
	case now.Sub(c.ReportedAt) > OfflineAfter:
		return StateOffline
	case c.FilesLeft > 0 || c.LastFinishedAt == nil:
		return StateFilesLeft
	default:
		return StateUpToDate
	}
}

// driveOnline reports whether the storage device is attached. Built-in
// storage always is.
func driveOnline(registry vfs.Registry, serial string) bool {
	if serial == "" {
		return true
	}
	_, err := vfs.FilesFS(registry, serial)
	return err == nil
}

// Remove drops a computer from an account's list. The files it backed up stay
// where they are, and it is listed again if it reports again.
func Remove(ctx context.Context, queries db.Querier, userID int64, clientID string) error {
	removed, err := queries.DeleteComputerBackup(ctx, db.DeleteComputerBackupParams{UserID: userID, ClientID: clientID})
	if err != nil {
		return fmt.Errorf("remove the computer: %w", err)
	}
	if removed == 0 {
		return ErrNotFound
	}
	return nil
}
