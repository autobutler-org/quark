package backup

import (
	"context"
	"errors"
	"path"
	"reflect"
	"regexp"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// slashVFS ends every folder's name in a listing with "/", as the files
// namespace of a real drive does (#4043).
type slashVFS struct{ vfs.VFS }

func (s slashVFS) List(ctx context.Context, p string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	entries, err := s.VFS.List(ctx, p, filter)
	for i := range entries {
		if entries[i].IsDir {
			entries[i].Name += "/"
		}
	}
	return entries, err
}

func onlyRun(t *testing.T, fsys vfs.VFS) Run {
	t.Helper()
	runs, err := ListRuns(context.Background(), fsys)
	if err != nil {
		t.Fatal(err)
	}
	if len(runs) != 1 {
		t.Fatalf("runs = %+v, want one", runs)
	}
	return runs[0]
}

func snapshot(t *testing.T, target vfs.VFS, sources ...SourceDevice) *BackupJob {
	t.Helper()
	job := newJob(targetSerial(t))
	if err := SnapshotBackup(context.Background(), SnapshotBackupParams{TargetDeviceSerial: targetSerial(t), Job: job}, sources, target); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	return job
}

func TestSnapshotBackup_WritesADatedRun(t *testing.T) {
	t.Parallel()
	builtIn := makeSource(t, "Pi", "", map[string]string{"data.txt": "internal"})
	usb := makeSource(t, "Quark", "90C82C65ABCD", map[string]string{"photos/a.jpg": "photo"})
	target := makeTarget(t)
	job := snapshot(t, target.VFS, builtIn, usb)

	run := onlyRun(t, target)
	if !regexp.MustCompile(`^\d{4}-\d{2}-\d{2} \d{2}\.\d{2}$`).MatchString(run.Folder) {
		t.Errorf("run folder %q is not YYYY-MM-DD HH.MM", run.Folder)
	}
	assertSnapshotFile(t, target.VFS, run, "Built-in storage/data.txt", "internal")
	assertSnapshotFile(t, target.VFS, run, "Quark (USB 90C82C65)/photos/a.jpg", "photo")
	want := []ManifestDrive{
		{Folder: "Built-in storage", Serial: "", Name: "Pi"},
		{Folder: "Quark (USB 90C82C65)", Serial: "90C82C65ABCD", Name: "Quark"},
	}
	if !reflect.DeepEqual(run.Drives, want) {
		t.Errorf("drives = %+v, want %+v", run.Drives, want)
	}
	if !run.CompletedAt.Equal(*job.CompletedAt) {
		t.Errorf("run completed at %v, the job at %v", run.CompletedAt, job.CompletedAt)
	}
}

func TestNewRunFolder_SuffixesASharedMinute(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace("B"))
	at := time.Date(2026, 11, 7, 21, 57, 30, 0, time.Local)
	if got, err := newRunFolder(ctx, testFakeRestic, fsys, at); err != nil || got != "2026-11-07 21.57" {
		t.Errorf("first run = %q, %v", got, err)
	}
	putRun(t, fsys, "2026-11-07 21.57", at, nil, nil)
	putRun(t, fsys, "2026-11-07 21.57 (2)", at.Add(time.Second), nil, nil)
	if got, err := newRunFolder(ctx, testFakeRestic, fsys, at); err != nil || got != "2026-11-07 21.57 (3)" {
		t.Errorf("third run in the minute = %q, %v; want the (3) suffix", got, err)
	}
}

func TestSnapshotBackup_LeavesOutEverySourcesBackups(t *testing.T) {
	t.Parallel()
	builtIn := memWith(t, "", map[string]string{
		"docs/a.txt": "a",
		"backups/2026-01-01 00.00/Built-in storage/x.txt": "old run",
		"photos/backups/keep.txt":                         "keep",
	})
	target := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	job := snapshot(t, target, SourceDevice{Name: "Pi", Files: builtIn})
	if job.TotalFiles != 2 || job.FilesCopied != 2 {
		t.Errorf("counted %d and copied %d files, want 2 and 2", job.TotalFiles, job.FilesCopied)
	}
	run := onlyRun(t, target)
	assertSnapshotFile(t, target, run, "Built-in storage/docs/a.txt", "a")
	assertSnapshotFile(t, target, run, "Built-in storage/photos/backups/keep.txt", "keep")
	if _, err := target.Stat(context.Background(), path.Join(fakeDataDir, run.SnapshotID, "Built-in storage", BackupsDir)); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("the source's backups/ was copied: %v", err)
	}
}

func TestListRuns(t *testing.T) {
	t.Parallel()
	mem := vfstest.NewMemVFS(vfs.FilesNamespace("B"))
	older := time.Date(2026, 11, 1, 8, 0, 0, 0, time.UTC)
	newer := older.Add(24 * time.Hour)
	drives := []ManifestDrive{{Folder: "Built-in storage"}, {Folder: "../escape", Serial: "X"}, {Folder: ".hidden", Serial: "Y"}}
	r1 := putRun(t, mem, "2026-11-01 08.00", older, drives, map[string]string{"Built-in storage/a.txt": "a"})
	r2 := putRun(t, mem, "2026-11-02 08.00", newer, drives, map[string]string{"Built-in storage/a.txt": "a"})
	putRun(t, mem, ".2026-11-03 08.00.partial", newer.Add(time.Hour), drives, nil)

	runs, err := ListRuns(context.Background(), slashVFS{mem})
	if err != nil {
		t.Fatal(err)
	}
	want := []Run{
		{Folder: "2026-11-02 08.00", CompletedAt: newer, Drives: []ManifestDrive{{Folder: "Built-in storage"}}, SizeBytes: 1, SnapshotID: r2.SnapshotID},
		{Folder: "2026-11-01 08.00", CompletedAt: older, Drives: []ManifestDrive{{Folder: "Built-in storage"}}, SizeBytes: 1, SnapshotID: r1.SnapshotID},
	}
	if !reflect.DeepEqual(runs, want) {
		t.Errorf("runs = %+v\nwant %+v", runs, want)
	}

	if runs, err := ListRuns(context.Background(), vfstest.NewMemVFS(vfs.FilesNamespace("E"))); err != nil || len(runs) != 0 {
		t.Errorf("a drive with no backups/ = %+v, %v; want none", runs, err)
	}
}

func TestVerifyBackup_ChoosesARun(t *testing.T) {
	t.Parallel()
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	at := time.Date(2026, 11, 1, 8, 0, 0, 0, time.UTC)
	olderRun := putRun(t, mem, "2026-11-01 08.00", at, nil, map[string]string{"Built-in storage/a.txt": "aaa"})
	putRun(t, mem, "2026-11-02 08.00", at.Add(24*time.Hour), nil, map[string]string{"Built-in storage/a.txt": "bbb"})
	putRun(t, mem, ".2026-11-03 08.00.partial", at.Add(48*time.Hour), nil, map[string]string{"Built-in storage/a.txt": "ccc"})
	// Corrupt the older run's archived file.
	putFile(t, mem, path.Join(fakeDataDir, olderRun.SnapshotID, "Built-in storage/a.txt"), "xyz")
	reg := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), targetSerial(t): slashVFS{mem}})
	verify := func(run string) (*VerifyResult, error) {
		return VerifyBackup(VerifyBackupParams{Ctx: context.Background(), Registry: reg, DeviceSerial: targetSerial(t), Full: true, Run: run})
	}

	result, err := verify("")
	if err != nil || result.Run != "2026-11-02 08.00" || result.OK != 1 {
		t.Errorf("verify of the newest run = %+v, %v", result, err)
	}
	result, err = verify("2026-11-01 08.00")
	if err != nil || result.Run != "2026-11-01 08.00" || len(result.Corrupted) != 1 {
		t.Errorf("verify of the older run = %+v, %v; want its file corrupted", result, err)
	}
	for _, run := range []string{".2026-11-03 08.00.partial", "../backups/2026-11-01 08.00", "nope"} {
		if _, err := verify(run); !errors.Is(err, ErrRunNotFound) {
			t.Errorf("verify of %q = %v, want ErrRunNotFound", run, err)
		}
	}

	empty := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), targetSerial(t): vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))})
	if _, err := VerifyBackup(VerifyBackupParams{Ctx: context.Background(), Registry: empty, DeviceSerial: targetSerial(t)}); !errors.Is(err, ErrNoManifest) {
		t.Errorf("verify of a drive with no run = %v, want ErrNoManifest", err)
	}
}

func TestRestoreVault_ReadsTheChosenRun(t *testing.T) {
	t.Parallel()
	sourceDB := dbtest.NewDB(t)
	source := sourceDB.Db
	addTestUsers(t, source, "alice", "bob")
	seedTestVault(t, source, testVaultOwner{"alice", randomBytes(t, 32), []string{"a", "b"}})
	target := makeTarget(t)
	snap := func() {
		if err := SnapshotBackup(context.Background(), SnapshotBackupParams{
			TargetDeviceSerial: targetSerial(t), Job: newJob(targetSerial(t)), LiveDB: source, Queries: sourceDB.Queries,
		}, nil, target.VFS); err != nil {
			t.Fatal(err)
		}
	}
	snap()
	first := onlyRun(t, target).Folder
	seedTestVault(t, source, testVaultOwner{"bob", randomBytes(t, 32), []string{"c"}})
	snap()

	reg := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), targetSerial(t): target.VFS})
	restore := func(run string) (VaultImportResult, error) {
		live := dbtest.NewDB(t)
		addTestUsers(t, live.Db, "alice", "bob")
		shareSaltSecret(t, sourceDB.Queries, live.Queries)
		setRole(t, live, targetSerial(t), "snapshot-backup")
		return RestoreVault(RestoreVaultParams{
			Ctx: context.Background(), LiveDB: live.Db, Queries: live.Queries, Registry: reg, DeviceSerial: targetSerial(t), Run: run,
		})
	}

	if result, err := restore(first); err != nil || result.Items != 2 || result.Run != first {
		t.Errorf("restore of the first run = %+v, %v; want alice's 2 items", result, err)
	}
	if result, err := restore(""); err != nil || result.Items != 3 || result.Run == first {
		t.Errorf("restore of the newest run = %+v, %v; want 3 items", result, err)
	}
	if _, err := restore("nope"); !errors.Is(err, ErrRunNotFound) {
		t.Errorf("restore of an unknown run = %v, want ErrRunNotFound", err)
	}
}
