package backup

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const photosSerial = "USB-PHOTOS"

// driveRestoreFixture is an old Quark's backup drive and an empty replacement
// Quark to restore it on. The drive is a fixture repository: a real backup
// the old Quark took of its files and its database, with its Backup Key slot.
type driveRestoreFixture struct {
	// driveDir is the backup drive's files directory, builtInDir the
	// replacement's built-in storage.
	driveDir, builtInDir string
	drive                vfs.VFS
	old, replacement     *db.DatabaseSqlc
	deps                 DriveRestoreDeps
	// key is the old Quark's Backup Key as its 16 words.
	key string
}

func openRestoreDB(t *testing.T) (*db.DatabaseSqlc, db.Config) {
	t.Helper()
	url := dbtest.MigratedURL(t)
	database, err := db.ConnectToPostgres(url)
	if err != nil {
		t.Fatalf("ConnectToPostgres: %v", err)
	}
	t.Cleanup(func() { database.Db.Close() })
	return database, db.Config{PostgresURL: url}
}

// newDriveRestoreFixture backs an old Quark up onto a drive: built-in storage, a
// USB photos drive, two accounts, a schedule, and the backup job that was
// running while the dump was taken.
func newDriveRestoreFixture(t *testing.T) *driveRestoreFixture {
	t.Helper()
	ctx := context.Background()
	f := &driveRestoreFixture{driveDir: t.TempDir(), builtInDir: t.TempDir()}
	f.drive = localFS(t, f.driveDir)

	f.old, _ = openRestoreDB(t)
	addTestUsers(t, f.old.Db, "ada", "bob")
	for _, stmt := range []string{
		`UPDATE users SET is_admin = 1 WHERE username = 'ada'`,
		`INSERT INTO device_roles (device_serial, role) VALUES ('` + targetSerial(t) + `', 'snapshot-backup')`,
		`INSERT INTO settings (key, value) VALUES ('backupSchedule:` + targetSerial(t) + `', '{"cadence":"daily","sourceSerials":[]}')`,
		`INSERT INTO photo_albums (name, user_id) SELECT 'Summer', id FROM users WHERE username = 'ada'`,
		`INSERT INTO jobs (kind, name, params, status) VALUES ('snapshot-backup', 'Back up', '{"targetSerial":"` + targetSerial(t) + `"}', 'running')`,
		`INSERT INTO sessions (token, user_id, expires_at) SELECT 'old-session', id, now() + interval '1 day' FROM users WHERE username = 'ada'`,
	} {
		if _, err := f.old.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	if _, err := settingsutil.AuthSaltSecretIn(ctx, f.old.Queries); err != nil {
		t.Fatal(err)
	}

	f.backUp(t, map[string]string{"docs/will.txt": "the will", "notes.txt": "notes"},
		map[string]string{"2026/beach.jpg": "beach"})
	words, err := BackupKeyWords(testFakeRestic.dataDir())
	if err != nil {
		t.Fatal(err)
	}
	f.key = strings.Join(words, " ")

	var config db.Config
	f.replacement, config = openRestoreDB(t)
	f.deps = DriveRestoreDeps{
		Database: f.replacement, DBConfig: config, DataDir: t.TempDir(),
		Registry: localNamespaces(t, map[string]string{"": f.builtInDir, targetSerial(t): f.driveDir}),
	}
	return f
}

// backUp takes one backup of the old Quark onto the drive.
func (f *driveRestoreFixture) backUp(t *testing.T, builtIn, photos map[string]string) {
	t.Helper()
	sources := []SourceDevice{makeSource(t, "Built-in storage", "", builtIn)}
	if photos != nil {
		sources = append(sources, makeSource(t, "Photos", photosSerial, photos))
	}
	err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t), Job: newJob(targetSerial(t)), LiveDB: f.old.Db, Queries: f.old.Queries,
	}, sources, f.drive)
	if err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
}

func (f *driveRestoreFixture) request(t *testing.T) DriveRestoreRequest {
	return DriveRestoreRequest{Serial: targetSerial(t), BackupKey: f.key}
}

// driveDigest hashes every file on the drive with its path, so a test can
// show a restore wrote nothing to it.
func driveDigest(t *testing.T, dir string) string {
	t.Helper()
	var lines []string
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		raw, err := os.ReadFile(p)
		sum := sha256.Sum256(raw)
		lines = append(lines, p+" "+hex.EncodeToString(sum[:]))
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	sort.Strings(lines)
	sum := sha256.Sum256([]byte(strings.Join(lines, "\n")))
	return hex.EncodeToString(sum[:])
}

func wantRefusal(t *testing.T, err error, code string, status int) *DriveRestoreRefusal {
	t.Helper()
	var refusal *DriveRestoreRefusal
	if !errors.As(err, &refusal) || refusal.Code != code || refusal.Status != status {
		t.Fatalf("got %v, want a %d refusal with code %s", err, status, code)
	}
	return refusal
}

func (f *driveRestoreFixture) accounts(t *testing.T) int64 {
	t.Helper()
	n, err := f.replacement.Queries.CountUsers(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func readRestored(t *testing.T, dir, rel string) string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatalf("restored file %s: %v", rel, err)
	}
	return string(raw)
}

func runRestoreJob(t *testing.T, f *driveRestoreFixture) error {
	t.Helper()
	ctx := context.Background()
	var params string
	if err := f.replacement.Db.QueryRow(`SELECT params FROM jobs WHERE kind = $1`, DriveRestoreKind).Scan(&params); err != nil {
		t.Fatalf("the restore queued no job: %v", err)
	}
	handler := NewDriveRestoreHandler(NewDriveRestoreHandlerParams{
		Database: f.replacement, Registry: f.deps.Registry, DataDir: f.deps.DataDir,
	})
	return handler.Run(ctx, []byte(params), func(float64) {})
}

func TestDriveRestore_GoodDriveRestoresAWholeQuark(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newDriveRestoreFixture(t)
	before := driveDigest(t, f.driveDir)

	drives, err := ListRestoreDrives(ctx, f.deps)
	if err != nil || len(drives) != 1 || drives[0].Kind != DriveRestorable || drives[0].Serial != targetSerial(t) || drives[0].LastBackupAt == nil {
		t.Fatalf("ListRestoreDrives = %+v, %v; want the one restorable drive with its last backup", drives, err)
	}

	summary, err := InspectDriveRestore(ctx, f.deps, f.request(t))
	if err != nil {
		t.Fatalf("InspectDriveRestore: %v", err)
	}
	if summary.Accounts != 2 || len(summary.Admins) != 1 || summary.Admins[0] != "ada" || len(summary.Runs) != 1 {
		t.Errorf("summary = %+v, want 2 accounts, admin ada and one backup", summary)
	}
	targets := map[string]string{}
	for _, folder := range summary.Folders {
		targets[folder.Name] = folder.Target
	}
	if targets["Built-in storage"] != FolderToSameDrive || targets["Photos"] != FolderLeftOut {
		t.Errorf("folder targets = %v, want built-in restored and the missing Photos drive left out", targets)
	}
	if f.accounts(t) != 0 {
		t.Fatal("inspecting created accounts")
	}

	started, err := StartDriveRestore(ctx, f.deps, f.request(t))
	if err != nil {
		t.Fatalf("StartDriveRestore: %v", err)
	}
	if started.JobID == "" || f.accounts(t) != 2 {
		t.Fatalf("restore = %+v with %d accounts, want a job and 2 accounts", started, f.accounts(t))
	}
	// The accounts and what hangs off them came back; what belonged to the
	// old Quark's last minutes did not.
	var albums, sessions, oldJobs int64
	row := f.replacement.Db.QueryRow(`SELECT (SELECT COUNT(*) FROM photo_albums), (SELECT COUNT(*) FROM sessions),
		(SELECT COUNT(*) FROM jobs WHERE kind = 'snapshot-backup')`)
	if err := row.Scan(&albums, &sessions, &oldJobs); err != nil || albums != 1 || sessions != 0 || oldJobs != 0 {
		t.Errorf("albums %d, sessions %d, old backup jobs %d (%v); want 1, 0, 0", albums, sessions, oldJobs, err)
	}
	// The household's own salt secret, so every password still matches.
	oldSecret, _ := f.old.Queries.GetSetting(ctx, "authSaltSecret")
	newSecret, _ := f.replacement.Queries.GetSetting(ctx, "authSaltSecret")
	if oldSecret == "" || oldSecret != newSecret {
		t.Error("the restored Quark does not have the old Quark's salt secret")
	}
	plan, err := readSchedule(ctx, f.replacement.Queries, targetSerial(t))
	if err != nil || !plan.PausedByRestore || plan.Cadence != "daily" {
		t.Errorf("schedule = %+v, %v; want it kept and paused", plan, err)
	}
	if words, err := BackupKeyWords(f.deps.DataDir); err != nil || strings.Join(words, " ") != f.key {
		t.Errorf("the replacement did not keep the Backup Key it was restored with: %v", err)
	}
	if left, _ := filepath.Glob(filepath.Join(f.deps.DataDir, "tmp", "*")); len(left) != 0 {
		t.Errorf("the restore left %v in the temp directory", left)
	}

	if err := runRestoreJob(t, f); err != nil {
		t.Fatalf("restore job: %v", err)
	}
	if got := readRestored(t, f.builtInDir, "docs/will.txt"); got != "the will" {
		t.Errorf("docs/will.txt = %q", got)
	}
	if _, err := os.Stat(filepath.Join(f.builtInDir, "Photos (USB "+photosSerial[:8]+")")); err == nil {
		t.Error("the missing drive's files were copied though they were left out")
	}
	state, err := ReadDriveRestoreState(ctx, f.replacement.Queries)
	if err != nil || state == nil || state.FinishedAt == nil || state.FilesCopied != 2 || len(state.LeftOut) != 1 {
		t.Errorf("state = %+v, %v; want finished with 2 files copied and Photos left out", state, err)
	}
	if after := driveDigest(t, f.driveDir); after != before {
		t.Error("the restore changed the backup drive")
	}

	// The Quark is set up now: every route into the restore is closed.
	_, err = ListRestoreDrives(ctx, f.deps)
	wantRefusal(t, err, RefusalAlreadySetUp, http.StatusConflict)
	_, err = StartDriveRestore(ctx, f.deps, f.request(t))
	wantRefusal(t, err, RefusalAlreadySetUp, http.StatusConflict)
}

func TestDriveRestore_WrongKeyChangesNothing(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newDriveRestoreFixture(t)
	before := driveDigest(t, f.driveDir)

	wrong := f.request(t)
	words := strings.Fields(f.key)
	wrongWords := append([]string(nil), words...)
	alt := authutil.WordsFromBytes([]byte{0, 1})
	if wrongWords[0] == alt[0] {
		wrongWords[0] = alt[1]
	} else {
		wrongWords[0] = alt[0]
	}
	wrong.BackupKey = strings.Join(wrongWords, " ")
	_, err := StartDriveRestore(ctx, f.deps, wrong)
	wantRefusal(t, err, RefusalWrongKey, http.StatusUnauthorized)

	for _, typed := range []string{"", "apple banana", strings.Replace(f.key, words[0], "zzzz", 1)} {
		bad := f.request(t)
		bad.BackupKey = typed
		_, err := InspectDriveRestore(ctx, f.deps, bad)
		wantRefusal(t, err, RefusalInvalidKey, http.StatusBadRequest)
	}

	if f.accounts(t) != 0 {
		t.Error("a wrong key created accounts")
	}
	if _, err := os.Stat(filepath.Join(f.deps.DataDir, backupKeyFile)); err == nil {
		t.Error("a wrong key was stored as this Quark's Backup Key")
	}
	if after := driveDigest(t, f.driveDir); after != before {
		t.Error("a wrong key changed the backup drive")
	}
	// The right key still works, typed the way a person types it.
	messy := f.request(t)
	messy.BackupKey = "  " + strings.ToUpper(strings.ReplaceAll(f.key, " ", "\n ")) + " "
	if _, err := InspectDriveRestore(ctx, f.deps, messy); err != nil {
		t.Errorf("the right key in capitals over many lines = %v", err)
	}
}

func TestDriveRestore_NewerVersionIsRefused(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newDriveRestoreFixture(t)
	if _, err := f.old.Db.Exec(`INSERT INTO quark_migrations (version) VALUES (99999)`); err != nil {
		t.Fatal(err)
	}
	// The old Quark updated, then took its newest backup.
	f.seedRun(t, time.Now().Add(time.Hour), "9.9.9")
	before := driveDigest(t, f.driveDir)

	_, err := StartDriveRestore(ctx, f.deps, f.request(t))
	refusal := wantRefusal(t, err, RefusalNewerVersion, http.StatusConflict)
	if refusal.RequiredQuarkVersion != "9.9.9" || !strings.Contains(refusal.Message, "9.9.9") {
		t.Errorf("refusal = %+v, want it to name version 9.9.9", refusal)
	}
	if f.accounts(t) != 0 || driveDigest(t, f.driveDir) != before {
		t.Error("a backup from a newer Quark changed this Quark or the drive")
	}

	// The backup from before the update still restores.
	older := f.request(t)
	runs, _ := testFakeRestic.Snapshots(ctx, f.drive)
	older.Run = runs[len(runs)-1].Folder
	if _, err := InspectDriveRestore(ctx, f.deps, older); err != nil {
		t.Errorf("the earlier backup = %v, want it to restore", err)
	}
}

// seedRun puts another backup of the old Quark's database on the drive,
// stamped at completedAt and saying version made it.
func (f *driveRestoreFixture) seedRun(t *testing.T, completedAt time.Time, version string) Run {
	t.Helper()
	ctx := context.Background()
	dumpDir := t.TempDir()
	key, err := bindingKey(ctx, f.old.Queries)
	if err != nil {
		t.Fatal(err)
	}
	dbFile, err := exportDatabaseDump(ctx, f.old.Db, dumpDir, key)
	if err != nil {
		t.Fatal(err)
	}
	run, err := testFakeRestic.SeedRun(ctx, f.drive, SeedRunParams{
		CompletedAt: completedAt, DBDumpDir: dumpDir, DBFile: dbFile, QuarkVersion: version,
		Drives: []ManifestDrive{{Folder: builtInFolder, Name: builtInFolder}},
		Files:  map[string]string{builtInFolder + "/later.txt": "later"},
	})
	if err != nil {
		t.Fatal(err)
	}
	return run
}

func TestDriveRestore_PartialDrives(t *testing.T) {
	t.Parallel()
	ctx := context.Background()

	t.Run("no backup ever finished", func(t *testing.T) {
		f := newDriveRestoreFixture(t)
		runs, _ := testFakeRestic.Snapshots(ctx, f.drive)
		for _, run := range runs {
			if err := testFakeRestic.Forget(ctx, f.drive, run.SnapshotID, true); err != nil {
				t.Fatal(err)
			}
		}
		_, err := StartDriveRestore(ctx, f.deps, f.request(t))
		wantRefusal(t, err, RefusalNoCompleteBackup, http.StatusConflict)
	})

	t.Run("the newest backup is damaged and an earlier one is offered", func(t *testing.T) {
		f := newDriveRestoreFixture(t)
		run := f.seedRun(t, time.Now().Add(time.Hour), "")
		dump := filepath.Join(f.driveDir, filepath.FromSlash(path.Join(fakeDBDir, run.SnapshotID, backupPostgresFilename)))
		raw, err := os.ReadFile(dump)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dump, raw[:len(raw)/2], 0o600); err != nil {
			t.Fatal(err)
		}
		_, err = StartDriveRestore(ctx, f.deps, f.request(t))
		refusal := wantRefusal(t, err, RefusalUnreadable, http.StatusUnprocessableEntity)
		if len(refusal.EarlierRuns) != 1 || f.accounts(t) != 0 {
			t.Fatalf("refusal = %+v with %d accounts, want one earlier backup offered and nothing restored", refusal, f.accounts(t))
		}
		earlier := f.request(t)
		earlier.Run = refusal.EarlierRuns[0].Run
		if _, err := StartDriveRestore(ctx, f.deps, earlier); err != nil {
			t.Fatalf("the earlier backup: %v", err)
		}
	})

	t.Run("a drive from the backup is missing and its files go to built-in storage", func(t *testing.T) {
		f := newDriveRestoreFixture(t)
		req := f.request(t)
		req.MissingToBuiltIn = true
		if _, err := StartDriveRestore(ctx, f.deps, req); err != nil {
			t.Fatalf("StartDriveRestore: %v", err)
		}
		if err := runRestoreJob(t, f); err != nil {
			t.Fatalf("restore job: %v", err)
		}
		folder := driveDirName("Photos", photosSerial)
		if got := readRestored(t, f.builtInDir, folder+"/2026/beach.jpg"); got != "beach" {
			t.Errorf("the missing drive's photo = %q", got)
		}
	})

	t.Run("a drive made before Backup Keys", func(t *testing.T) {
		f := newDriveRestoreFixture(t)
		// Only the old Quark's own slot, and no descriptor.
		keys, _ := filepath.Glob(filepath.Join(f.driveDir, filepath.FromSlash(fakeKeysDir), "*"))
		for _, key := range keys {
			if filepath.Base(key) != path.Base(fakeKeyPath(fakeResticPassword)) {
				os.Remove(key)
			}
		}
		os.Remove(filepath.Join(f.driveDir, filepath.FromSlash(driveDescriptorPath)))
		drives, err := ListRestoreDrives(ctx, f.deps)
		if err != nil || len(drives) != 1 || drives[0].Kind != DriveNoBackupKey {
			t.Fatalf("ListRestoreDrives = %+v, %v; want one drive without a Backup Key", drives, err)
		}
		_, err = InspectDriveRestore(ctx, f.deps, f.request(t))
		wantRefusal(t, err, RefusalNoBackupKey, http.StatusConflict)
	})

	t.Run("an ordinary drive and a legacy folder backup", func(t *testing.T) {
		f := newDriveRestoreFixture(t)
		plain, legacy := t.TempDir(), t.TempDir()
		writeTestFile(t, plain, "holiday.jpg", "x")
		writeTestFile(t, legacy, "backups/2026-01-02 03.04/backup_manifest.json", "{}")
		f.deps.Registry = localNamespaces(t, map[string]string{"": f.builtInDir, "USB-PLAIN": plain, "USB-LEGACY": legacy})
		drives, err := ListRestoreDrives(ctx, f.deps)
		if err != nil || len(drives) != 1 || drives[0].Serial != "USB-LEGACY" || drives[0].Kind != DriveLegacyBackup {
			t.Fatalf("ListRestoreDrives = %+v, %v; want only the legacy drive", drives, err)
		}
		req := f.request(t)
		req.Serial = "USB-LEGACY"
		_, err = InspectDriveRestore(ctx, f.deps, req)
		wantRefusal(t, err, RefusalLegacyBackup, http.StatusConflict)
		req.Serial = "USB-PLAIN"
		_, err = InspectDriveRestore(ctx, f.deps, req)
		wantRefusal(t, err, RefusalDriveNotFound, http.StatusNotFound)
	})
}

func TestDriveRestore_CopyResumesAndNeverOverwrites(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newDriveRestoreFixture(t)
	if _, err := StartDriveRestore(ctx, f.deps, f.request(t)); err != nil {
		t.Fatalf("StartDriveRestore: %v", err)
	}

	// The drive is pulled before the copy starts.
	plugged := f.deps.Registry
	f.deps.Registry = localNamespaces(t, map[string]string{"": f.builtInDir})
	if err := runRestoreJob(t, f); !errors.Is(err, ErrDriveRestoreUnplugged) {
		t.Fatalf("copy without the drive = %v, want ErrDriveRestoreUnplugged", err)
	}
	if state, _ := ReadDriveRestoreState(ctx, f.replacement.Queries); state == nil || state.FinishedAt != nil {
		t.Fatalf("state = %+v, want the restore still unfinished", state)
	}

	// Someone signed in and saved a file where the backup has one.
	writeTestFile(t, f.builtInDir, "notes.txt", "written after the restore")
	f.deps.Registry = plugged
	if err := runRestoreJob(t, f); err != nil {
		t.Fatalf("copy with the drive back: %v", err)
	}
	if got := readRestored(t, f.builtInDir, "notes.txt"); got != "written after the restore" {
		t.Errorf("notes.txt = %q: the restore overwrote a file", got)
	}
	state, _ := ReadDriveRestoreState(ctx, f.replacement.Queries)
	if state == nil || state.FinishedAt == nil || state.FilesCopied != 1 || state.FilesKept != 1 {
		t.Errorf("state = %+v, want 1 file copied and 1 kept", state)
	}
	// Running it again copies nothing more.
	if err := runRestoreJob(t, f); err != nil {
		t.Fatal(err)
	}
	if state, _ := ReadDriveRestoreState(ctx, f.replacement.Queries); state.FilesCopied != 0 || state.FilesKept != 2 {
		t.Errorf("a second run = %+v, want nothing copied", state)
	}
}

// The files people sent in chat come back with the chat's rows: the same
// ciphertext, under the same channel and id, readable only by the Quark, and
// never over a file that is already there.
func TestDriveRestore_ChatAttachmentsComeBack(t *testing.T) {
	ctx := context.Background()
	oldChat := chatAttachmentsDir(testFakeRestic.dataDir())
	t.Cleanup(func() { _ = os.RemoveAll(oldChat) })
	writeTestFile(t, oldChat, "7/aaaa", "ciphertext a")
	writeTestFile(t, oldChat, "9/bbbb", "ciphertext b")
	f := newDriveRestoreFixture(t)
	before := driveDigest(t, f.driveDir)

	summary, err := InspectDriveRestore(ctx, f.deps, f.request(t))
	if err != nil {
		t.Fatalf("InspectDriveRestore: %v", err)
	}
	// Built-in storage's two files, and the two attachments.
	if want := int64(len("the will") + len("notes") + len("ciphertext a") + len("ciphertext b")); summary.RestoreBytes != want {
		t.Errorf("RestoreBytes = %d, want %d with the attachments counted", summary.RestoreBytes, want)
	}
	if _, err := StartDriveRestore(ctx, f.deps, f.request(t)); err != nil {
		t.Fatalf("StartDriveRestore: %v", err)
	}
	newChat := chatAttachmentsDir(f.deps.DataDir)
	writeTestFile(t, newChat, "9/bbbb", "sent after the restore")
	if err := runRestoreJob(t, f); err != nil {
		t.Fatalf("restore job: %v", err)
	}
	if got := readRestored(t, newChat, "7/aaaa"); got != "ciphertext a" {
		t.Errorf("attachment 7/aaaa = %q", got)
	}
	if info, err := os.Stat(filepath.Join(newChat, "7", "aaaa")); err != nil || info.Mode().Perm() != 0o600 {
		t.Errorf("attachment 7/aaaa: %v, %v; want mode 0600", info, err)
	}
	if got := readRestored(t, newChat, "9/bbbb"); got != "sent after the restore" {
		t.Errorf("attachment 9/bbbb = %q: the restore overwrote a file", got)
	}
	// Attachments are not the household's files: the count stays theirs.
	state, _ := ReadDriveRestoreState(ctx, f.replacement.Queries)
	if state == nil || state.FinishedAt == nil || state.FilesCopied != 2 {
		t.Errorf("state = %+v, want finished with 2 files copied", state)
	}
	if after := driveDigest(t, f.driveDir); after != before {
		t.Error("the restore changed the backup drive")
	}
}

// A path that leaves the attachments folder is refused, not written.
func TestWriteRestoredChatAttachment_RefusesAPathOutside(t *testing.T) {
	t.Parallel()
	dataDir := t.TempDir()
	err := writeRestoredChatAttachment(dataDir, DriveRestoreEntry{Path: "../restic.key", Content: strings.NewReader("x")})
	if err == nil {
		t.Fatal("a path outside the attachments folder was written")
	}
	if _, statErr := os.Stat(filepath.Join(dataDir, "restic.key")); statErr == nil {
		t.Error("the file was written outside the attachments folder")
	}
}

// A restored Quark's own key does not open the old Quark's repository, so a
// backup onto that drive is refused and the drive stays as it was.
func TestDriveRestore_PausedScheduleStartsNoBackup(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newDriveRestoreFixture(t)
	if _, err := StartDriveRestore(ctx, f.deps, f.request(t)); err != nil {
		t.Fatalf("StartDriveRestore: %v", err)
	}
	result, err := StartDueBackups(StartDueBackupsParams{Ctx: ctx, Queries: f.replacement.Queries, Registry: f.deps.Registry})
	if err != nil || len(result.JobIDs) != 0 {
		t.Errorf("StartDueBackups = %+v, %v; want no backup onto the restore drive", result, err)
	}
	checked, err := CheckDueBackups(CheckDueBackupsParams{Ctx: ctx, Queries: f.replacement.Queries, Registry: f.deps.Registry})
	if err != nil || len(checked.Checked) != 0 {
		t.Errorf("CheckDueBackups = %+v, %v; want no check of the restore drive", checked, err)
	}
}

// An off-site copy gets no Backup Key and no descriptor: the bucket has a
// recovery key of its own, and in production no files directory at all.
func TestDriveRestore_OffsiteCopyEnrollsNoBackupKey(t *testing.T) {
	ctx := context.Background()
	old, _ := openRestoreDB(t)
	bucketDir := t.TempDir()
	bucket := localFS(t, bucketDir)
	err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: OffsiteSerial, Job: newJob(OffsiteSerial), LiveDB: old.Db, Queries: old.Queries,
	}, []SourceDevice{makeSource(t, "Built-in storage", "", map[string]string{"a.txt": "a"})}, bucket)
	if err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	if _, err := bucket.Stat(ctx, driveDescriptorPath); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("descriptor in the bucket: %v, want none", err)
	}
	keys, err := os.ReadDir(filepath.Join(bucketDir, filepath.FromSlash(fakeKeysDir)))
	if err != nil || len(keys) != 1 {
		t.Errorf("the bucket holds %d keys (%v), want only the device key", len(keys), err)
	}
}
