package backup

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// fakeSnap is one snapshot a scripted restic lists.
type fakeSnap struct {
	id        string
	at        time.Time
	drives    []string // serials
	dbHostDir string
}

func (s fakeSnap) json(t *testing.T) map[string]any {
	t.Helper()
	meta := snapshotMeta{Folder: s.id, CompletedAt: s.at}
	for _, serial := range s.drives {
		meta.Drives = append(meta.Drives, snapshotMetaItem{Folder: serial, Serial: serial, HostPath: "/media/" + serial})
	}
	if s.dbHostDir != "" {
		meta.DBFile, meta.DBHostDir = backupPostgresFilename, s.dbHostDir
	}
	tag, err := encodeSnapshotMetaTag(meta)
	if err != nil {
		t.Fatal(err)
	}
	return map[string]any{"id": s.id, "short_id": s.id, "time": s.at, "tags": []string{resticTagQuark, tag}}
}

// scriptedRestic answers restic subcommands from canned state and records
// every call.
type scriptedRestic struct {
	t     *testing.T
	mu    sync.Mutex
	snaps []fakeSnap
	// backupOut and backupErr, when backupErr is set, fail the backup.
	backupOut string
	backupErr error
	// forgetErr fails the final forget after removing its snapshots.
	forgetErr error
	calls     [][]string
	repoPath  string
}

func (s *scriptedRestic) runner(t *testing.T) *ExecResticRunner {
	return &ExecResticRunner{
		DataDir:  t.TempDir(),
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run:      s.run,
		// The backup drive's Backup Key, added after its first backup.
		runStdin: func(context.Context, string, []string, []string, io.Reader) ([]byte, error) { return nil, nil },
	}
}

func (s *scriptedRestic) subcommands() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []string
	for _, c := range s.calls {
		out = append(out, c[0])
	}
	return out
}

func (s *scriptedRestic) lastCall(name string) []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := len(s.calls) - 1; i >= 0; i-- {
		if s.calls[i][0] == name {
			return s.calls[i]
		}
	}
	return nil
}

func (s *scriptedRestic) run(_ context.Context, _ string, args []string, env []string, onLine func(string)) ([]byte, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.calls = append(s.calls, slices.Clone(args))
	for _, e := range env {
		if v, ok := strings.CutPrefix(e, "RESTIC_REPOSITORY="); ok {
			s.repoPath = v
		}
	}
	switch args[0] {
	case "init", "unlock":
		return nil, nil
	case "backup":
		if s.backupErr != nil {
			return []byte(strings.ReplaceAll(s.backupOut, "$REPO", s.repoPath)), s.backupErr
		}
		if onLine != nil {
			onLine(`{"message_type":"summary","snapshot_id":"new"}`)
		}
		return nil, nil
	case "snapshots":
		list := make([]map[string]any, 0, len(s.snaps))
		for _, sn := range s.snaps {
			list = append(list, sn.json(s.t))
		}
		return json.Marshal(list)
	case "forget":
		s.snaps = slices.DeleteFunc(s.snaps, func(sn fakeSnap) bool { return slices.Contains(args, sn.id) })
		return nil, s.forgetErr
	}
	s.t.Errorf("unexpected restic call %v", args)
	return nil, errors.New("unexpected")
}

func forgottenIDs(args []string) []string {
	var ids []string
	if len(args) == 0 {
		return nil
	}
	for _, a := range args[1:] {
		if !strings.HasPrefix(a, "-") && a != resticMaxUnused {
			ids = append(ids, a)
		}
	}
	slices.Sort(ids)
	return ids
}

var (
	// day0 is 09:00 UTC two days ago, so no run is stamped after now.
	day0      = time.Now().UTC().Truncate(24 * time.Hour).Add(-48*time.Hour + 9*time.Hour)
	fixedDump = "/data/quark-db-dump-BK"
)

// ForgetExpired lists the snapshots, lets expiredRuns decide, and removes what
// it returns in one forget that prunes with repacking limited. Snapshots
// staged in random dump folders group with the rest of their drive set.
func TestExecResticRunner_ForgetExpired(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	s := &scriptedRestic{t: t, snaps: []fakeSnap{
		{id: "n1", at: day0.Add(3 * time.Hour), drives: []string{"A"}, dbHostDir: fixedDump},
		{id: "n2", at: day0.Add(2 * time.Hour), drives: []string{"A"}, dbHostDir: fixedDump},
		{id: "l1", at: day0.Add(time.Hour), drives: []string{"A"}, dbHostDir: "/tmp/quark-db-dump-111"},
		{id: "l2", at: day0.Add(-24 * time.Hour), drives: []string{"A"}, dbHostDir: "/tmp/quark-db-dump-222"},
		// The only backup of drive B: kept.
		{id: "l3", at: day0.Add(-48 * time.Hour), drives: []string{"B"}, dbHostDir: "/tmp/quark-db-dump-333"},
	}}
	writeTestFile(t, target.FilesDir, ResticRepoDir+"/config", "x")
	removed, err := s.runner(t).ForgetExpired(t.Context(), target.VFS, "n1")
	if err != nil {
		t.Fatalf("ForgetExpired: %v", err)
	}
	var got []string
	for _, r := range removed {
		got = append(got, r.SnapshotID)
	}
	slices.Sort(got)
	if want := []string{"l1", "n2"}; !slices.Equal(got, want) {
		t.Errorf("removed = %v, want %v", got, want)
	}

	if want := []string{"snapshots", "forget"}; !slices.Equal(s.subcommands(), want) {
		t.Errorf("restic calls = %v, want %v", s.subcommands(), want)
	}
	forget := s.lastCall("forget")
	if !slices.Contains(forget, "--prune") || !slices.Contains(forget, "--max-unused") || !slices.Contains(forget, resticMaxUnused) {
		t.Errorf("forget %v, want --prune --max-unused %s", forget, resticMaxUnused)
	}
	if got := forgottenIDs(forget); !slices.Equal(got, []string{"l1", "n2"}) {
		t.Errorf("forgot %v, want [l1 n2]", got)
	}
}

// Nothing to remove runs no forget at all.
func TestExecResticRunner_ForgetExpiredNothingToRemove(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	writeTestFile(t, target.FilesDir, ResticRepoDir+"/config", "x")
	s := &scriptedRestic{t: t, snaps: []fakeSnap{
		{id: "n1", at: day0, drives: []string{"A"}, dbHostDir: fixedDump},
	}}
	removed, err := s.runner(t).ForgetExpired(t.Context(), target.VFS, "n1")
	if err != nil || len(removed) != 0 {
		t.Fatalf("ForgetExpired = %v, %v; want nothing removed", removed, err)
	}
	if want := []string{"snapshots"}; !slices.Equal(s.subcommands(), want) {
		t.Errorf("restic calls = %v, want %v", s.subcommands(), want)
	}
}

// forget removes snapshots before it prunes, so a failed prune still reports
// the runs that are gone.
func TestExecResticRunner_ForgetExpiredPruneFails(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	writeTestFile(t, target.FilesDir, ResticRepoDir+"/config", "x")
	s := &scriptedRestic{t: t, snaps: []fakeSnap{
		{id: "n1", at: day0.Add(time.Hour), drives: []string{"A"}, dbHostDir: fixedDump},
		{id: "n2", at: day0, drives: []string{"A"}, dbHostDir: fixedDump},
	}, forgetErr: errors.New("exit status 1")}
	removed, err := s.runner(t).ForgetExpired(t.Context(), target.VFS, "n1")
	if err == nil {
		t.Fatal("ForgetExpired succeeded, want the prune's error")
	}
	if len(removed) != 1 || removed[0].SnapshotID != "n2" {
		t.Errorf("removed = %+v, want n2", removed)
	}
}

// snapshotFixture runs SnapshotBackup against a scripted restic, with a
// database for the restore check and the run cache.
type snapshotFixture struct {
	queries db.Querier
	restic  *scriptedRestic
	bus     *eventbus.Bus
	job     *BackupJob
	saved   []BackupJobStatus
	src     SourceDevice
	target  localTarget
}

func newSnapshotFixture(t *testing.T) *snapshotFixture {
	t.Helper()
	target := makeTarget(t)
	writeTestFile(t, target.FilesDir, ResticRepoDir+"/config", "x")
	return &snapshotFixture{
		queries: dbtest.NewDB(t).Queries,
		restic: &scriptedRestic{t: t, snaps: []fakeSnap{
			{id: "new", at: day0.Add(time.Hour), drives: []string{"A"}},
			{id: "old", at: day0, drives: []string{"A"}},
		}},
		bus:    eventbus.New(),
		job:    &BackupJob{ID: "1", TargetName: "Backup A"},
		src:    makeSource(t, "Drive A", "A", map[string]string{"a.txt": "a"}),
		target: target,
	}
}

func (f *snapshotFixture) backup(t *testing.T) error {
	t.Helper()
	return SnapshotBackup(t.Context(), SnapshotBackupParams{
		Save:               func(job *BackupJob) { f.saved = append(f.saved, job.Status) },
		TargetDeviceSerial: targetSerial(t),
		Job:                f.job,
		EventBus:           f.bus,
		Queries:            f.queries,
		Runner:             f.restic.runner(t),
	}, []SourceDevice{f.src}, f.target.VFS)
}

func deletedRuns(events <-chan eventbus.Event) []string {
	var runs []string
	for {
		select {
		case evt := <-events:
			if data, ok := evt.Data.(eventbus.BackupDeleted); ok && evt.Kind == eventbus.EventBackupDeleted {
				runs = append(runs, data.DeviceSerial+"/"+data.Run)
			}
		default:
			return runs
		}
	}
}

// A successful backup clears stale locks first, then expires old runs under
// the drive lock and publishes backup_deleted for each.
func TestSnapshotBackup_ExpiresOldRunsAfterSuccess(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	events, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()
	if err := f.backup(t); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	calls := f.restic.subcommands()
	if i, j := slices.Index(calls, "unlock"), slices.Index(calls, "backup"); i < 0 || i > j {
		t.Errorf("restic calls = %v, want unlock before backup", calls)
	}
	if got := forgottenIDs(f.restic.lastCall("forget")); !slices.Equal(got, []string{"old"}) {
		t.Errorf("forgot %v, want [old]; calls %v", got, calls)
	}
	if got := deletedRuns(events); !slices.Equal(got, []string{targetSerial(t) + "/old"}) {
		t.Errorf("backup_deleted for %v, want only the old run", got)
	}
	want := []BackupJobStatus{BackupStatusScanning, BackupStatusCopying, BackupStatusPruning, BackupStatusCompleted}
	if got := slices.Compact(f.saved); !slices.Equal(got, want) {
		t.Errorf("job statuses = %v, want %v", got, want)
	}
}

// A backup stamped before an existing run (the clock went back) removes
// nothing, and still succeeds.
func TestSnapshotBackup_NoExpiryWhenClockIsBehind(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	f.restic.snaps[1].at = day0.Add(2 * time.Hour) // "old" is newer than "new"
	if err := f.backup(t); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	if got := f.restic.lastCall("forget"); got != nil {
		t.Errorf("forget %v, want none while the clock is behind", got)
	}
	if f.job.Status != BackupStatusCompleted {
		t.Errorf("job status = %s, want completed", f.job.Status)
	}
}

// A failed backup expires nothing.
func TestSnapshotBackup_NoExpiryAfterFailure(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	f.restic.backupErr = errors.New("exit status 1")
	f.restic.backupOut = "Fatal: unable to open config file"
	if err := f.backup(t); err == nil {
		t.Fatal("SnapshotBackup succeeded, want the backup's error")
	}
	if f.restic.lastCall("forget") != nil {
		t.Errorf("restic calls = %v, want no forget", f.restic.subcommands())
	}
}

// While a restore reads the drive, nothing is expired and the backup still
// succeeds.
func TestSnapshotBackup_NoExpiryWhileRestoring(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	if _, err := f.queries.CreateJob(t.Context(), db.CreateJobParams{
		Kind: RestoreKind, Name: "restore", Params: `{"backupSerial":"` + targetSerial(t) + `","run":"old","folders":[]}`,
	}); err != nil {
		t.Fatal(err)
	}
	if err := f.backup(t); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	if f.restic.lastCall("forget") != nil {
		t.Errorf("restic calls = %v, want no forget while a restore reads", f.restic.subcommands())
	}
}

// A failed prune is logged; the backup it followed still succeeds, and the
// runs it did remove are still published.
func TestSnapshotBackup_PruneFailureDoesNotFailBackup(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	f.restic.forgetErr = errors.New("exit status 1")
	events, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()
	if err := f.backup(t); err != nil {
		t.Fatalf("SnapshotBackup = %v, want success despite the prune", err)
	}
	if f.job.Status != BackupStatusCompleted {
		t.Errorf("job status = %s, want completed", f.job.Status)
	}
	if got := deletedRuns(events); !slices.Equal(got, []string{targetSerial(t) + "/old"}) {
		t.Errorf("backup_deleted for %v, want only the old run", got)
	}
}

// Restic's out-of-space failure, as restic 0.20.0 reported it writing to a
// full volume, becomes the sentence the app renders.
func TestSnapshotBackup_OutOfSpace(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	f.restic.backupErr = errors.New("exit status 1")
	f.restic.backupOut = `Save(<data/fc0535c629>) failed: write $REPO/data/fc/fc0535c6-tmp-492117159: no space left on device
{"message_type":"exit_error","code":1,"message":"Fatal: unable to save snapshot: write $REPO/data/fc/fc0535c6-tmp-492117159: no space left on device"}`
	err := f.backup(t)
	want := "not enough space on Backup A for this backup: delete old backups or use a bigger drive"
	if err == nil || err.Error() != want || f.job.ErrorMsg != want {
		t.Errorf("error = %v, job error %q; want %q", err, f.job.ErrorMsg, want)
	}
	if !errors.Is(err, ErrNotEnoughSpace) {
		t.Errorf("error %v is not ErrNotEnoughSpace", err)
	}
}

// A full disk elsewhere (restic's cache, say) is not the backup drive's.
func TestSnapshotBackup_OutOfSpaceElsewhere(t *testing.T) {
	t.Parallel()
	f := newSnapshotFixture(t)
	f.restic.backupErr = errors.New("exit status 1")
	f.restic.backupOut = `Fatal: write /home/quark/.cache/restic/x: no space left on device`
	if err := f.backup(t); err == nil || errors.Is(err, ErrNotEnoughSpace) {
		t.Errorf("error = %v, want restic's own error", err)
	}
}

// The database dump is staged in one fixed folder per target in the Quark's
// data directory, not the shared temp directory, created 0700, emptied of
// what a crashed run left, and removed afterwards.
func TestSnapshotBackup_FixedDumpFolder(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	f := newSnapshotFixture(t)
	run := f.restic.runner(t)
	dir := dbDumpStagingDir(run.DataDir, targetSerial(t))
	if filepath.Dir(dir) != run.DataDir {
		t.Fatalf("staging dir %s is not in the data dir %s", dir, run.DataDir)
	}
	if other := dbDumpStagingDir(run.DataDir, ""); other == dir {
		t.Errorf("built-in storage and the backup drive share the staging dir %s", dir)
	}
	writeTestFile(t, dir, "stale.dump", "left by a crash")

	var paths []string
	inner := run.run
	run.run = func(ctx context.Context, bin string, args []string, env []string, onLine func(string)) ([]byte, error) {
		if args[0] == "backup" {
			paths = slices.Clone(args)
			if info, err := os.Stat(dir); err != nil || info.Mode().Perm() != 0o700 {
				t.Errorf("staging dir during the backup: %v, %v; want mode 0700", info, err)
			}
			if _, err := os.Stat(filepath.Join(dir, "stale.dump")); err == nil {
				t.Error("the stale dump is still in the staging dir during the backup")
			}
			if _, err := os.Stat(filepath.Join(dir, backupPostgresFilename)); err != nil {
				t.Errorf("no dump staged in %s: %v", dir, err)
			}
		}
		return inner(ctx, bin, args, env, onLine)
	}
	err := SnapshotBackup(t.Context(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                f.job,
		LiveDB:             database.Db,
		Queries:            database.Queries,
		Runner:             run,
	}, []SourceDevice{f.src}, f.target.VFS)
	if err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	if !slices.Contains(paths, dir) {
		t.Errorf("backup args %v do not name %s", paths, dir)
	}
	if _, err := os.Stat(dir); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("staging dir after the backup: %v, want it removed", err)
	}
}

// Against the real restic binary: drive A's snapshots keep the newest of each
// of their last 7 days, weeks and months, a second backup on one day goes,
// snapshots taken with random dump folders group with A's newer ones, drives B
// and C keep their only backup, and the backup just made stays. The database
// dump restores from both kinds of snapshot.
func TestExecResticRunner_ForgetExpiredWithRestic(t *testing.T) {
	bin := testkit.LookTool(t, "restic", "make setup/test-tools")
	if bin == "" {
		t.Skip("restic not on PATH; skipping the real-binary retention test")
	}
	t.Setenv("RESTIC_CACHE_DIR", t.TempDir())
	ctx := t.Context()
	target := makeTarget(t)
	r := &ExecResticRunner{DataDir: t.TempDir()}
	if err := r.Init(ctx, target.VFS); err != nil {
		t.Fatal(err)
	}
	pw, err := r.EnsurePasswordFile()
	if err != nil {
		t.Fatal(err)
	}
	repo := filepath.Join(target.FilesDir, ResticRepoDir)
	srcA, srcB, srcC := t.TempDir(), t.TempDir(), t.TempDir()
	writeTestFile(t, srcA, "a.txt", "a")
	writeTestFile(t, srcB, "b.txt", "b")
	writeTestFile(t, srcC, "c.txt", "c")
	serials := map[string]string{srcA: "A", srcB: "B", srcC: "C"}
	dumpDir := func(content string) string {
		dir := t.TempDir()
		writeTestFile(t, dir, backupPostgresFilename, content)
		return dir
	}
	fixed := dumpDir("fixed dump")

	snap := func(label string, at time.Time, dump string, srcs ...string) {
		t.Helper()
		meta := snapshotMeta{Folder: label, CompletedAt: at, DBFile: backupPostgresFilename, DBHostDir: dump}
		for _, s := range srcs {
			meta.Drives = append(meta.Drives, snapshotMetaItem{Folder: filepath.Base(s), Serial: serials[s], HostPath: s})
		}
		tag, err := encodeSnapshotMetaTag(meta)
		if err != nil {
			t.Fatal(err)
		}
		args := append([]string{"backup", "-q", "--time", at.Local().Format(time.DateTime), "--tag", resticTagQuark, "--tag", tag}, srcs...)
		cmd := exec.CommandContext(ctx, bin, append(args, dump)...)
		cmd.Env = append(os.Environ(), "RESTIC_REPOSITORY="+repo, "RESTIC_PASSWORD_FILE="+pw)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("restic backup %s: %v: %s", label, err, out)
		}
	}
	at := func(month time.Month, day, hour int) time.Time {
		return time.Date(2026, month, day, hour, 0, 0, 0, time.UTC)
	}
	snap("C-10-01", at(10, 1, 10), fixed, srcC)
	snap("legacy-B-11-01-08", at(11, 1, 8), dumpDir("legacy B"), srcB)
	snap("legacy-A-11-01-09", at(11, 1, 9), dumpDir("legacy A 09"), srcA)
	snap("legacy-A-11-01-10", at(11, 1, 10), dumpDir("legacy A 10"), srcA)
	for day := 1; day <= 10; day++ {
		snap(fmt.Sprintf("A-12-%02d", day), at(12, day, 10), fixed, srcA)
	}
	snap("A-12-10-11", at(12, 10, 11), fixed, srcA)
	all, err := r.Snapshots(ctx, target.VFS)
	if err != nil {
		t.Fatal(err)
	}
	newID := all[0].SnapshotID
	if all[0].Folder != "A-12-10-11" {
		t.Fatalf("newest snapshot is %s, want A-12-10-11", all[0].Folder)
	}

	// The clock went back: the newest snapshot was not the one just made.
	if removed, err := r.ForgetExpired(ctx, target.VFS, all[1].SnapshotID); !errors.Is(err, errRetentionSkipped) || len(removed) != 0 {
		t.Fatalf("ForgetExpired with the clock behind = %v, %v; want nothing removed", removed, err)
	}

	removed, err := r.ForgetExpired(ctx, target.VFS, newID)
	if err != nil {
		t.Fatalf("ForgetExpired: %v", err)
	}
	folders := func(runs []Run) []string {
		var out []string
		for _, run := range runs {
			out = append(out, run.Folder)
		}
		slices.Sort(out)
		return out
	}
	// Daily keeps 12-04..12-10 (A-12-10-11 for the 10th), weekly 12-06 too,
	// monthly legacy-A-11-01-10 too.
	if got, want := folders(removed), []string{"A-12-01", "A-12-02", "A-12-03", "A-12-10", "legacy-A-11-01-09"}; !slices.Equal(got, want) {
		t.Errorf("removed %v, want %v", got, want)
	}
	left, err := r.Snapshots(ctx, target.VFS)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"A-12-04", "A-12-05", "A-12-06", "A-12-07", "A-12-08", "A-12-09", "A-12-10-11", "C-10-01", "legacy-A-11-01-10", "legacy-B-11-01-08"}
	if got := folders(left); !slices.Equal(got, want) {
		t.Errorf("kept %v, want %v", got, want)
	}

	// Run again: the policy is stable, nothing more goes.
	if again, err := r.ForgetExpired(ctx, target.VFS, newID); err != nil || len(again) != 0 {
		t.Errorf("second ForgetExpired = %v, %v; want nothing removed", folders(again), err)
	}

	for _, run := range left {
		wantDump := map[string]string{"A-12-10-11": "fixed dump", "legacy-A-11-01-10": "legacy A 10"}[run.Folder]
		if wantDump == "" {
			continue
		}
		dest := t.TempDir()
		name, err := r.RestoreDB(ctx, target.VFS, run, dest)
		if err != nil {
			t.Fatalf("RestoreDB %s: %v", run.Folder, err)
		}
		got, err := os.ReadFile(filepath.Join(dest, name))
		if err != nil || string(got) != wantDump {
			t.Errorf("dump restored from %s = %q, %v; want %q", run.Folder, got, err, wantDump)
		}
	}
}

// A vault, chat or library restore reads the repository under the drive's
// lock, so one that meets a backup or its prune is refused as busy (409)
// rather than failing on restic's own lock.
func TestRestoreFromDrive_BusyWhileDriveLocked(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	src := dbtest.NewDB(t)
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	if err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t), Job: newJob(targetSerial(t)), LiveDB: src.Db, Queries: src.Queries,
	}, nil, drive); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	setRole(t, src, targetSerial(t), "snapshot-backup")
	reg := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), targetSerial(t): drive})
	params := RestoreVaultParams{Ctx: ctx, LiveDB: src.Db, Queries: src.Queries, Registry: reg, DeviceSerial: targetSerial(t)}

	unlock := holdDrive(t, targetSerial(t))
	restores := map[string]func() error{
		"vault":   func() error { _, err := RestoreVault(params); return err },
		"chat":    func() error { _, err := RestoreChat(params); return err },
		"library": func() error { _, err := RestoreLibrary(RestoreLibraryParams{RestoreVaultParams: params}); return err },
	}
	for name, restore := range restores {
		err := restore()
		if !errors.Is(err, ErrDriveBusy) || serverutil.HTTPStatusOf(err) != http.StatusConflict {
			t.Errorf("%s restore while the drive is locked = %v, want ErrDriveBusy (409)", name, err)
		}
	}
	unlock()
	if _, _, cleanup, err := extractBoundDBFromDrive(params, ErrVaultRestoreRoleRequired); err != nil {
		t.Errorf("extract once the drive is free: %v", err)
	} else {
		cleanup()
	}
}
