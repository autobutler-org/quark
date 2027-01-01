package backup

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// A Backup Key is the household's 16 words that open a backup drive on a
// replacement Quark (docs/design/backup-drive-restore.md, section 2). Its 16
// random bytes live in <DataDir>/backup-recovery.key, beside restic.key and
// like it never in a snapshot or a database dump; each byte names one of the
// 256 words. The words, joined by single spaces, are the password of a
// second restic key slot on every backup drive.

// backupKeyFile is the Backup Key's file in the data directory.
const backupKeyFile = "backup-recovery.key"

// backupKeyBytes is the Backup Key's length: 16 bytes, 16 words, 128 bits.
const backupKeyBytes = authutil.RecoveryPhraseWords

// driveDescriptorPath is the non-secret hint beside the repository, never
// inside it, so restic never sees a file it did not write.
const driveDescriptorPath = BackupsDir + "/quark-backup.json"

// resticConfigPath is the file every restic repository has.
const resticConfigPath = ResticRepoDir + "/config"

// ErrDriveRestoreBadKey reports a Backup Key that is not 16 words from the
// list.
var ErrDriveRestoreBadKey = errors.New("a Backup Key is 16 words from Quark's word list")

// driveDescriptor is backups/quark-backup.json: an unauthenticated hint for
// the welcome screen. It names nobody and holds no key material, and every
// decision is made again from inside the repository once it is unlocked.
type driveDescriptor struct {
	FormatVersion    int       `json:"formatVersion"`
	MinSchemaVersion int64     `json:"minSchemaVersion"`
	QuarkVersion     string    `json:"quarkVersion,omitempty"`
	LastBackupAt     time.Time `json:"lastBackupAt"`
	HasBackupKey     bool      `json:"hasBackupKey"`
}

// quarkVersion is this build's release, "" for a development build.
func quarkVersion() string {
	if versionutil.Semver == versionutil.NoSemver {
		return ""
	}
	return versionutil.Semver
}

// EnsureBackupKey returns this Quark's Backup Key, making it on first use.
func EnsureBackupKey(dataDir string) ([]byte, error) {
	keyPath := filepath.Join(dataDir, backupKeyFile)
	if raw, err := readBackupKey(dataDir); err == nil || !errors.Is(err, fs.ErrNotExist) {
		return raw, err
	}
	raw := make([]byte, backupKeyBytes)
	if _, err := rand.Read(raw); err != nil {
		return nil, fmt.Errorf("generate the Backup Key: %w", err)
	}
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, fmt.Errorf("create the data directory: %w", err)
	}
	f, err := os.OpenFile(keyPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if errors.Is(err, fs.ErrExist) {
		return readBackupKey(dataDir)
	}
	if err != nil {
		return nil, fmt.Errorf("create the Backup Key file: %w", err)
	}
	_, writeErr := f.Write(raw)
	if err := errors.Join(writeErr, f.Sync(), f.Close()); err != nil {
		_ = os.Remove(keyPath)
		return nil, fmt.Errorf("write the Backup Key file: %w", err)
	}
	return raw, nil
}

func readBackupKey(dataDir string) ([]byte, error) {
	f, err := os.Open(filepath.Join(dataDir, backupKeyFile))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	raw, err := io.ReadAll(io.LimitReader(f, backupKeyBytes+1))
	if err != nil {
		return nil, fmt.Errorf("read the Backup Key file: %w", err)
	}
	if len(raw) != backupKeyBytes {
		return nil, errors.New("the Backup Key file is not 16 bytes")
	}
	return raw, nil
}

// installBackupKey stores the Backup Key a replacement Quark was restored
// with, so the copy that follows, and a second backup drive later, open
// without asking again. It returns a function that removes the file, for a
// restore that fails after this.
func installBackupKey(dataDir string, raw []byte) (func(), error) {
	keyPath := filepath.Join(dataDir, backupKeyFile)
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, fmt.Errorf("create the data directory: %w", err)
	}
	tmp, err := os.CreateTemp(dataDir, backupKeyFile+".*")
	if err != nil {
		return nil, fmt.Errorf("store the Backup Key: %w", err)
	}
	_, err = tmp.Write(raw)
	if err = errors.Join(err, tmp.Sync(), tmp.Close()); err == nil {
		err = os.Rename(tmp.Name(), keyPath)
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
		return nil, fmt.Errorf("store the Backup Key: %w", err)
	}
	return func() { _ = os.Remove(keyPath) }, nil
}

// BackupKeyWords is this Quark's Backup Key as its 16 words, made on first
// use, for an admin to write down.
func BackupKeyWords(dataDir string) ([]string, error) {
	raw, err := EnsureBackupKey(dataDir)
	if err != nil {
		return nil, err
	}
	return authutil.WordsFromBytes(raw), nil
}

// ParseBackupKey reads a typed Backup Key: 16 words from the list, in any
// case, with any white space between them.
func ParseBackupKey(typed string) ([]byte, error) {
	words := strings.Fields(typed)
	raw, ok := authutil.BytesFromWords(words)
	if len(words) != backupKeyBytes || !ok {
		return nil, ErrDriveRestoreBadKey
	}
	return raw, nil
}

// backupKeyPasswordFile writes the key's words, the restic slot password, to
// a 0600 file under <DataDir>/tmp, which a start of the server empties, and
// returns its path and a function that removes it.
func backupKeyPasswordFile(dataDir string, raw []byte) (string, func(), error) {
	dir := filepath.Join(dataDir, "tmp")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", nil, fmt.Errorf("create the temp directory: %w", err)
	}
	f, err := os.CreateTemp(dir, "drive-restore-*.key")
	if err != nil {
		return "", nil, fmt.Errorf("stage the Backup Key: %w", err)
	}
	remove := func() { _ = os.Remove(f.Name()) }
	_, writeErr := f.WriteString(strings.Join(authutil.WordsFromBytes(raw), " "))
	if err := errors.Join(writeErr, f.Close()); err != nil {
		remove()
		return "", nil, fmt.Errorf("stage the Backup Key: %w", err)
	}
	return f.Name(), remove, nil
}

// readDriveDescriptor reads a drive's descriptor, nil when it has none or it
// does not parse.
func readDriveDescriptor(ctx context.Context, fsys vfs.VFS) *driveDescriptor {
	f, err := fsys.Open(ctx, driveDescriptorPath)
	if err != nil {
		return nil
	}
	defer f.Close()
	var desc driveDescriptor
	if err := json.NewDecoder(io.LimitReader(f, 64<<10)).Decode(&desc); err != nil {
		return nil
	}
	return &desc
}

// enrollBackupKey gives the backup drive its Backup Key slot when it has
// none, and rewrites its descriptor, after a backup onto it. A drive whose
// descriptor names a slot that is still there is left as it is.
func enrollBackupKey(ctx context.Context, runner ResticRunner, target vfs.VFS, completedAt time.Time) error {
	desc := readDriveDescriptor(ctx, target)
	if desc == nil {
		desc = &driveDescriptor{}
	}
	if !desc.HasBackupKey {
		raw, err := EnsureBackupKey(runner.dataDir())
		if err != nil {
			return err
		}
		// The words reach restic on its standard input, never in a file.
		if err := runner.AddKey(ctx, target, strings.Join(authutil.WordsFromBytes(raw), " ")); err != nil {
			return fmt.Errorf("add the Backup Key to the drive: %w", err)
		}
		desc.HasBackupKey = true
	}
	schemaVersion, err := db.LatestSchemaVersion()
	if err != nil {
		return err
	}
	desc.FormatVersion, desc.MinSchemaVersion = 1, schemaVersion
	desc.QuarkVersion, desc.LastBackupAt = quarkVersion(), completedAt.UTC()
	encoded, err := json.Marshal(desc)
	if err != nil {
		return err
	}
	if err := target.Write(ctx, driveDescriptorPath, strings.NewReader(string(encoded)), vfs.WriteOptions{ContentType: "application/json"}); err != nil {
		return fmt.Errorf("write the drive's descriptor: %w", err)
	}
	return nil
}

// enrollBackupKeyLogged is [enrollBackupKey] for a backup that already
// succeeded: the snapshot is safe either way, so a failure is logged and the
// next backup tries again.
func enrollBackupKeyLogged(ctx context.Context, runner ResticRunner, target vfs.VFS, serial string, completedAt time.Time) {
	if err := enrollBackupKey(ctx, runner, target, completedAt); err != nil {
		log.Printf("backup drive %q: %v", serial, err)
	}
}

// privateTempDir makes a 0700 folder under <DataDir>/tmp for the database
// dump a restore checks, and returns a function that removes it.
func privateTempDir(dataDir string) (string, func(), error) {
	parent := filepath.Join(dataDir, "tmp")
	if err := os.MkdirAll(parent, 0o700); err != nil {
		return "", nil, fmt.Errorf("create the temp directory: %w", err)
	}
	dir, err := os.MkdirTemp(parent, "drive-restore-")
	if err != nil {
		return "", nil, fmt.Errorf("create the temp directory: %w", err)
	}
	return dir, func() { _ = os.RemoveAll(dir) }, nil
}

// backupKeyConfirmedSettingKey is the settings row recording that an admin
// confirmed writing down this Quark's Backup Key (#6086). It never stores
// the words themselves, only when it was confirmed and a one-way fingerprint
// of the key bytes so generating or rotating the Backup Key clears it.
const backupKeyConfirmedSettingKey = "backupKeyConfirmed"

// BackupKeyConfirmation records when an admin confirmed writing down the
// household's Backup Key. It never holds the key's words.
type BackupKeyConfirmation struct {
	ConfirmedAt    time.Time `json:"confirmedAt"`
	KeyFingerprint string    `json:"keyFingerprint,omitempty"`
}

func backupKeyFingerprint(raw []byte) string {
	h := sha256.New()
	_, _ = h.Write([]byte("quark-backup-key-v1:"))
	_, _ = h.Write(raw)
	return hex.EncodeToString(h.Sum(nil))
}

// ReadBackupKeyConfirmation returns the active Backup Key confirmation, or
// nil when none was recorded or when the Backup Key on disk under dataDir
// differs from the one that was confirmed (for example after rotation or
// regeneration).
func ReadBackupKeyConfirmation(ctx context.Context, queries db.Querier, dataDir string) (*BackupKeyConfirmation, error) {
	if queries == nil {
		return nil, nil
	}
	value, err := queries.GetSetting(ctx, backupKeyConfirmedSettingKey)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read backup key confirmation: %w", err)
	}
	var c BackupKeyConfirmation
	if err := json.Unmarshal([]byte(value), &c); err != nil || c.ConfirmedAt.IsZero() {
		return nil, nil
	}
	if dataDir != "" && c.KeyFingerprint != "" {
		raw, err := readBackupKey(dataDir)
		if errors.Is(err, fs.ErrNotExist) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		if backupKeyFingerprint(raw) != c.KeyFingerprint {
			return nil, nil
		}
	}
	return &c, nil
}

// IsBackupKeyConfirmed reports whether an admin has confirmed writing down
// the current Backup Key.
func IsBackupKeyConfirmed(ctx context.Context, queries db.Querier, dataDir string) (bool, error) {
	c, err := ReadBackupKeyConfirmation(ctx, queries, dataDir)
	return c != nil, err
}

// NeedsBackupKeyConfirmation reports whether at least one backup drive holds
// a complete snapshot run and the current Backup Key has not been confirmed.
func NeedsBackupKeyConfirmation(ctx context.Context, queries db.Querier, dataDir string) (bool, error) {
	last, err := LastSnapshot(ctx, queries)
	if err != nil || last.IsZero() {
		return false, err
	}
	confirmed, err := IsBackupKeyConfirmed(ctx, queries, dataDir)
	if err != nil {
		return false, err
	}
	return !confirmed, nil
}

// ConfirmBackupKey records that an admin confirmed writing down the current
// Backup Key. When dataDir is non-empty, it ensures the Backup Key exists and
// binds the confirmation to its one-way fingerprint so rotating the key
// clears confirmation automatically.
func ConfirmBackupKey(ctx context.Context, queries db.Querier, dataDir string) (BackupKeyConfirmation, error) {
	c := BackupKeyConfirmation{ConfirmedAt: time.Now().UTC()}
	if dataDir != "" {
		raw, err := EnsureBackupKey(dataDir)
		if err != nil {
			return BackupKeyConfirmation{}, err
		}
		c.KeyFingerprint = backupKeyFingerprint(raw)
	}
	encoded, err := json.Marshal(c)
	if err != nil {
		return BackupKeyConfirmation{}, err
	}
	if err := queries.SetSetting(ctx, db.SetSettingParams{Key: backupKeyConfirmedSettingKey, Value: string(encoded)}); err != nil {
		return BackupKeyConfirmation{}, fmt.Errorf("record backup key confirmation: %w", err)
	}
	return c, nil
}

// ClearBackupKeyConfirmation clears any recorded Backup Key confirmation, for
// example when a Backup Key is rotated or regenerated.
func ClearBackupKeyConfirmation(ctx context.Context, queries db.Querier) error {
	if err := queries.SetSetting(ctx, db.SetSettingParams{Key: backupKeyConfirmedSettingKey, Value: "{}"}); err != nil {
		return fmt.Errorf("clear backup key confirmation: %w", err)
	}
	return nil
}
