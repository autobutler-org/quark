package backup

import (
	"context"
	"errors"
	"path"
	"reflect"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// runsFixture is a backup drive holding two complete runs and a partial
// one, the snapshot-backup role, and a database to check the run cache in.
type runsFixture struct {
	queries db.Querier
	drive   *vfstest.MemVFS
	reg     vfs.Registry
	older   time.Time
	newer   time.Time
}

func newRunsFixture(t *testing.T) runsFixture {
	t.Helper()
	queries := dbtest.NewDB(t).Queries
	if err := queries.UpsertDeviceRole(t.Context(), db.UpsertDeviceRoleParams{DeviceSerial: targetSerial(t), Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	older := time.Date(2026, 11, 1, 9, 0, 0, 0, time.UTC)
	newer := older.Add(24 * time.Hour)
	putRun(t, drive, "2026-11-01 09.00", older, []ManifestDrive{
		{Folder: builtInFolder, Serial: "", Name: "Pi"},
		{Folder: "Photos (USB PHOTOS)", Serial: "PHOTOS", Name: "Photos"},
	}, map[string]string{builtInFolder + "/a.txt": "aaa", "Photos (USB PHOTOS)/p.jpg": "pp"})
	putRun(t, drive, "2026-11-02 09.00", newer, []ManifestDrive{
		{Folder: builtInFolder, Serial: "", Name: "Pi"},
	}, map[string]string{builtInFolder + "/a.txt": "aaaa"})
	putRun(t, drive, ".2026-11-03 09.00.partial", newer.Add(time.Hour), nil, map[string]string{"x": "x"})
	return runsFixture{queries: queries, drive: drive, reg: backupRegistry(t, targetSerial(t), slashVFS{drive}), older: older, newer: newer}
}

// A backup drive's runs are listed newest first with their sizes; a partial
// run is not one, and a drive with none lists none.
func TestListDriveRuns(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	list := func(serial string) (ListDriveRunsResult, error) {
		return ListDriveRuns(ListDriveRunsParams{Ctx: t.Context(), Queries: f.queries, Registry: f.reg, DeviceSerial: serial})
	}
	result, err := list(targetSerial(t))
	if err != nil {
		t.Fatal(err)
	}
	var folders []string
	for _, run := range result.Runs {
		folders = append(folders, run.Folder)
	}
	if want := []string{"2026-11-02 09.00", "2026-11-01 09.00"}; !reflect.DeepEqual(folders, want) {
		t.Errorf("runs = %v, want %v", folders, want)
	}
	if result.Runs[0].SizeBytes != 4 || result.Runs[1].SizeBytes != 5 {
		t.Errorf("sizes = %d and %d, want 4 and 5", result.Runs[0].SizeBytes, result.Runs[1].SizeBytes)
	}

	if err := f.queries.UpsertDeviceRole(t.Context(), db.UpsertDeviceRoleParams{DeviceSerial: "", Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	if result, err := list(""); err != nil || result.Runs == nil || len(result.Runs) != 0 {
		t.Errorf("built-in storage with no backups = %+v, %v; want an empty list", result, err)
	}
}

// Only a snapshot-backup drive holds runs, and only an attached one is read.
func TestListDriveRuns_RoleAndAttachment(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	if _, err := ListDriveRuns(ListDriveRunsParams{Ctx: t.Context(), Queries: f.queries, Registry: f.reg, DeviceSerial: ""}); !errors.Is(err, ErrBackupRoleRequired) {
		t.Errorf("a drive without the role = %v, want ErrBackupRoleRequired", err)
	}
	if err := f.queries.UpsertDeviceRole(t.Context(), db.UpsertDeviceRoleParams{DeviceSerial: "GONE", Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	var notFound *files.NotFoundError
	if _, err := ListDriveRuns(ListDriveRunsParams{Ctx: t.Context(), Queries: f.queries, Registry: f.reg, DeviceSerial: "GONE"}); !errors.As(err, &notFound) {
		t.Errorf("a drive that is not attached = %v, want a fileutil.NotFoundError", err)
	}
}

func deleteRun(t *testing.T, f runsFixture, bus *eventbus.Bus, run string) (DeleteRunResult, error) {
	t.Helper()
	return DeleteRun(DeleteRunParams{Ctx: t.Context(), Queries: f.queries, Registry: f.reg, EventBus: bus, DeviceSerial: targetSerial(t), Run: run})
}

// Deleting a run removes its folder, rewrites the drive's run cache so the
// protection status reads without it, and publishes backup_deleted.
func TestDeleteRun(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()

	result, err := deleteRun(t, f, bus, "2026-11-01 09.00")
	if err != nil || result.Run.Folder != "2026-11-01 09.00" {
		t.Fatalf("DeleteRun = %+v, %v", result, err)
	}
	runs, err := ListRuns(t.Context(), f.drive)
	if err != nil || len(runs) != 1 || runs[0].Folder != "2026-11-02 09.00" {
		t.Errorf("runs after delete = %+v, %v; want only 2026-11-02 09.00", runs, err)
	}

	// The drive is away now: its copies come from the cache the delete rewrote.
	away := backupRegistry(t, "OTHER", vfstest.NewMemVFS(vfs.FilesNamespace("OTHER")))
	want := []RunCopy{{Serial: "", Name: "Pi", CompletedAt: f.newer}}
	if got := driveCopies(t, f.queries, away, targetSerial(t)); !reflect.DeepEqual(got, want) {
		t.Errorf("copies after the delete = %+v, want %+v (Photos was only in the deleted run)", got, want)
	}

	select {
	case evt := <-events:
		data, _ := evt.Data.(eventbus.BackupDeleted)
		if evt.Kind != eventbus.EventBackupDeleted || data != (eventbus.BackupDeleted{DeviceSerial: targetSerial(t), Run: "2026-11-01 09.00"}) {
			t.Errorf("event = %+v, want backup_deleted for the run", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}
}

// Only a run ListRuns lists can be deleted: not a partial one, not a path out
// of backups/, not backups/ itself.
func TestDeleteRun_OnlyAListedRun(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	for _, run := range []string{"", "nope", ".2026-11-03 09.00.partial", "../backups/2026-11-01 09.00", "..", "2026-11-01 09.00/" + builtInFolder} {
		if _, err := deleteRun(t, f, nil, run); !errors.Is(err, ErrRunNotFound) {
			t.Errorf("delete of %q = %v, want ErrRunNotFound", run, err)
		}
	}
	if _, err := f.drive.Stat(t.Context(), path.Join(BackupsDir, ".2026-11-03 09.00.partial")); err != nil {
		t.Errorf("the partial run was touched: %v", err)
	}
	if runs, err := ListRuns(t.Context(), f.drive); err != nil || len(runs) != 2 {
		t.Errorf("runs after refused deletes = %+v, %v; want both", runs, err)
	}
}

// A run is not deleted while a backup onto the drive is pending or running,
// which may be linking from it, nor while a restore reads it.
func TestDeleteRun_RefusedWhileTheDriveIsBusy(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	restore, err := f.queries.CreateJob(t.Context(), db.CreateJobParams{
		Kind: RestoreKind, Name: "restore", Params: `{"backupSerial":"` + targetSerial(t) + `","run":"2026-11-01 09.00","folders":[]}`,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := deleteRun(t, f, nil, "2026-11-01 09.00"); !errors.Is(err, ErrDriveBusy) {
		t.Errorf("delete of the run a restore reads = %v, want ErrDriveBusy", err)
	}
	if _, err := deleteRun(t, f, nil, "2026-11-02 09.00"); err != nil {
		t.Errorf("delete of a run no restore reads = %v", err)
	}
	if _, err := f.queries.CancelJob(t.Context(), restore.ID); err != nil {
		t.Fatal(err)
	}

	if _, err := f.queries.CreateJob(t.Context(), db.CreateJobParams{
		Kind: Kind, Name: "backup", Params: `{"targetDeviceSerial":"` + targetSerial(t) + `"}`,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := deleteRun(t, f, nil, "2026-11-01 09.00"); !errors.Is(err, ErrDriveBusy) {
		t.Errorf("delete during a backup = %v, want ErrDriveBusy", err)
	}
	if runs, err := ListRuns(t.Context(), f.drive); err != nil || len(runs) != 1 || runs[0].Folder != "2026-11-01 09.00" {
		t.Errorf("a refused delete removed the run: %+v (%v)", runs, err)
	}
}

// A verify and a delete are refused while anything holds the drive's lock,
// and work once it is free (#5183).
func TestVerifyAndDelete_RefusedWhileTheDriveIsLocked(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	verify := func() error {
		_, err := VerifyBackup(VerifyBackupParams{Ctx: t.Context(), Registry: f.reg, DeviceSerial: targetSerial(t)})
		return err
	}
	remove := func() error { _, err := deleteRun(t, f, nil, "2026-11-01 09.00"); return err }
	unlock := holdDrive(t, targetSerial(t))
	for name, call := range map[string]func() error{"verify": verify, "delete": remove} {
		if err := call(); !errors.Is(err, ErrDriveBusy) {
			t.Errorf("%s while the drive is locked = %v, want ErrDriveBusy", name, err)
		}
	}
	unlock()
	if err := verify(); err != nil {
		t.Errorf("verify once the drive is free: %v", err)
	}
	if err := remove(); err != nil {
		t.Errorf("delete once the drive is free: %v", err)
	}
}

// lockProbe is a runner that records whether drive's lock was held while
// each command that takes a restic lock ran.
type lockProbe struct {
	ResticRunner
	drive string
	held  map[string]bool
}

func (p *lockProbe) record(name string) {
	unlock, free := tryLockDrive(p.drive)
	if free {
		unlock()
	}
	p.held[name] = !free
}

func (p *lockProbe) Check(ctx context.Context, target vfs.VFS, req ResticCheckRequest) (*VerifyResult, error) {
	p.record("check")
	return p.ResticRunner.Check(ctx, target, req)
}

func (p *lockProbe) Forget(ctx context.Context, target vfs.VFS, id string, prune bool) error {
	p.record("forget")
	return p.ResticRunner.Forget(ctx, target, id, prune)
}

func (p *lockProbe) RestoreFiles(ctx context.Context, target vfs.VFS, req ResticRestoreFilesRequest) (RestoreFilesResult, error) {
	p.record("restore")
	return p.ResticRunner.RestoreFiles(ctx, target, req)
}

// Verify, delete and a file restore hold the drive's lock while restic runs,
// so a backup that starts meanwhile waits rather than clearing their restic
// lock (#5183).
func TestDriveLockIsHeldWhileResticRuns(t *testing.T) {
	f := newRunsFixture(t)
	probe := &lockProbe{ResticRunner: testFakeRestic, drive: targetSerial(t), held: map[string]bool{}}
	defer SetResticRunner(probe)()
	if _, err := VerifyBackup(VerifyBackupParams{Ctx: t.Context(), Registry: f.reg, DeviceSerial: targetSerial(t)}); err != nil {
		t.Fatal(err)
	}
	if _, err := RestoreFiles(RestoreFilesParams{Ctx: t.Context(), Registry: f.reg, BackupSerial: targetSerial(t)}); err != nil {
		t.Fatal(err)
	}
	if _, err := deleteRun(t, f, nil, "2026-11-01 09.00"); err != nil {
		t.Fatal(err)
	}
	if want := map[string]bool{"check": true, "forget": true, "restore": true}; !reflect.DeepEqual(probe.held, want) {
		t.Errorf("lock held = %v, want %v", probe.held, want)
	}
}

// A file restore waits for the drive's lock, and stops waiting when its job
// is canceled.
func TestRestoreFiles_WaitsForTheDriveAndCancels(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	unlock := holdDrive(t, targetSerial(t))
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	restore := func(ctx context.Context) {
		_, err := RestoreFiles(RestoreFilesParams{Ctx: ctx, Registry: f.reg, BackupSerial: targetSerial(t)})
		done <- err
	}
	go restore(ctx)
	select {
	case err := <-done:
		t.Fatalf("restore returned %v while the drive was locked", err)
	case <-time.After(50 * time.Millisecond):
	}
	cancel()
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Errorf("canceled restore = %v, want context.Canceled", err)
	}
	go restore(t.Context())
	unlock()
	if err := <-done; err != nil {
		t.Errorf("restore once the drive is free: %v", err)
	}
}

// A run stamped after now stops old backups being removed, so the listing
// says which one it is (#5183).
func TestListDriveRuns_MarksAFutureDatedRun(t *testing.T) {
	t.Parallel()
	f := newRunsFixture(t)
	putRun(t, f.drive, "future", time.Now().Add(24*time.Hour), nil, map[string]string{"x": "x"})
	putRun(t, f.drive, "just now", time.Now().Add(clockTolerance/2), nil, map[string]string{"x": "x"})
	result, err := ListDriveRuns(ListDriveRunsParams{Ctx: t.Context(), Queries: f.queries, Registry: f.reg, DeviceSerial: targetSerial(t)})
	if err != nil {
		t.Fatal(err)
	}
	for _, run := range result.Runs {
		if run.FutureDated != (run.Folder == "future") {
			t.Errorf("run %q futureDated = %v", run.Folder, run.FutureDated)
		}
	}
}
