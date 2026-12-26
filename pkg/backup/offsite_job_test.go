package backup

// cspell:ignore backblazeb

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// offsiteFixture is a Quark with one internal drive and a fake bucket: a
// memory VFS the fake restic runner writes its repository to.
type offsiteFixture struct {
	jobFixture
	dataDir string
	bucket  *vfstest.MemVFS
	// opened is every repository the opener was asked for.
	opened []OffsiteRepository
	// backupErr, when set, is what every copy to the bucket fails with.
	backupErr error
	// initErr, when set, is what opening the bucket fails with.
	initErr error
	queue   *jobutil.Queue
	// now is what the clock reads: every off-site call and the job handler
	// take it from here, never from the machine, so a test's overnight
	// window does not depend on when it runs.
	now time.Time
}

// offsiteAfternoon is 14:00 in the fixtures' time zone, outside the overnight
// window; offsiteNight is 02:00 the next morning, inside it.
var (
	offsiteAfternoon = time.Date(2026, 11, 10, 20, 0, 0, 0, time.UTC)
	offsiteNight     = time.Date(2026, 11, 11, 8, 0, 0, 0, time.UTC)
)

func (f *offsiteFixture) clock() time.Time { return f.now }

// flakyBucket is the fake runner with the fixture's failures put in.
type flakyBucket struct {
	*FakeResticRunner
	f *offsiteFixture
}

func (b flakyBucket) Init(ctx context.Context, target vfs.VFS) error {
	if b.f.initErr != nil {
		return b.f.initErr
	}
	return b.FakeResticRunner.Init(ctx, target)
}

func (b flakyBucket) Backup(ctx context.Context, target vfs.VFS, req ResticBackupRequest) (ResticBackupResult, error) {
	if b.f.backupErr != nil {
		return ResticBackupResult{}, b.f.backupErr
	}
	return b.FakeResticRunner.Backup(ctx, target, req)
}

func newOffsiteFixture(t *testing.T) *offsiteFixture {
	t.Helper()
	f := &offsiteFixture{
		jobFixture: newJobFixture(t, dbtest.NewDB(t)),
		dataDir:    t.TempDir(),
		bucket:     vfstest.NewMemVFS(vfs.FilesNamespace("the-bucket")),
		now:        offsiteAfternoon,
	}
	f.queue = jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	f.queue.Register(jobutil.RegisterParams{Kind: Kind, Handler: NewHandler(NewHandlerParams{
		Database: f.database, Storage: f.storage, Registry: f.registry, Offsite: f.open, DataDir: f.dataDir, Now: f.clock,
	})})
	return f
}

func (f *offsiteFixture) open(repo OffsiteRepository) (OffsiteRunner, vfs.VFS) {
	f.opened = append(f.opened, repo)
	return flakyBucket{FakeResticRunner: testFakeRestic, f: f}, f.bucket
}

func (f *offsiteFixture) params() OffsiteParams {
	return OffsiteParams{
		Ctx: context.Background(), Queries: f.database.Queries, Queue: f.queue, DataDir: f.dataDir, Open: f.open, Now: f.clock,
	}
}

func (f *offsiteFixture) setUp(schedule string) SetOffsiteParams {
	return SetOffsiteParams{
		OffsiteParams: f.params(),
		Provider:      OffsiteProviderB2, Endpoint: "s3.us-west-004.backblazeb2.com", Bucket: "smith-family-quark",
		AccessKeyID: testAccessKeyID, SecretAccessKey: testSecretKey,
		Schedule: schedule, TimeZone: "America/Chicago", RecoveryKey: testRecoveryKey,
	}
}

// runJobs runs the queue until the test ends.
func (f *offsiteFixture) runJobs(t *testing.T) {
	t.Helper()
	instance{queue: f.queue}.run(t)
}

// waitFor polls the off-site status until done says so.
func (f *offsiteFixture) waitFor(t *testing.T, what string, done func(OffsiteStatus) bool) OffsiteStatus {
	t.Helper()
	deadline := time.Now().Add(jobTestTimeout)
	for {
		status, err := GetOffsite(f.params())
		if err != nil {
			t.Fatal(err)
		}
		if done(status) {
			return status
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s; status %+v", what, status)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (f *offsiteFixture) setting(t *testing.T, key string) string {
	t.Helper()
	value, err := f.database.Queries.GetSetting(context.Background(), key)
	if err != nil {
		t.Fatalf("read %s: %v", key, err)
	}
	return value
}

// Setting up the off-site copy opens the bucket, adds the Backup Recovery Key,
// stores the access keys sealed, and (on the daily schedule) starts the first
// copy at once. The copy is the snapshot a backup drive gets, written through
// the same job; afterwards the status is current and the bell has nothing.
func TestOffsite_SetUpCopyAndRead(t *testing.T) {
	f := newOffsiteFixture(t)
	writeTestFile(t, f.internal, "Photos/beach.jpg", "beach")
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()

	before, err := GetOffsite(f.params())
	if err != nil || before.Configured || before.State != OffsiteNotSetUp {
		t.Fatalf("before setup = %+v, %v; want not set up", before, err)
	}

	f.runJobs(t)
	setUp := f.setUp(OffsiteScheduleDaily)
	setUp.EventBus = bus
	status, err := SetOffsite(setUp)
	if err != nil {
		t.Fatalf("SetOffsite: %v", err)
	}
	if !status.Configured || !status.HasRecoveryKey || status.Endpoint != "https://s3.us-west-004.backblazeb2.com" ||
		status.Speed != OffsiteSpeedGentle || status.State != OffsiteCopying || status.JobID == "" {
		t.Fatalf("status after setup = %+v; want configured, with a key, copying", status)
	}
	select {
	case evt := <-events:
		if data, _ := evt.Data.(eventbus.BackupScheduleChanged); evt.Kind != eventbus.EventBackupScheduleChanged || data.DeviceSerial != OffsiteSerial {
			t.Errorf("event = %+v, want backup_schedule_changed for the off-site copy", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}

	// The opener got the keys and the daily schedule's gentle limit.
	if got := f.opened[0]; got.AccessKeyID != testAccessKeyID || got.SecretAccessKey != testSecretKey ||
		got.Bucket != "smith-family-quark" || got.UploadLimitKiB != 500 {
		t.Errorf("opened %+v", got)
	}
	// The recovery key opens the repository; the Quark kept no copy of it,
	// and the access keys are in the settings row only as ciphertext.
	if has, err := testFakeRestic.HasKey(context.Background(), f.bucket, testRecoveryKey); err != nil || !has {
		t.Errorf("recovery key in the repository = %v, %v; want it added", has, err)
	}
	row := f.setting(t, offsiteTargetKey)
	for _, secret := range []string{testAccessKeyID, testSecretKey, "abandon", "accident"} {
		if strings.Contains(row, secret) {
			t.Errorf("the settings row holds %q in the clear: %s", secret, row)
		}
	}

	done := f.waitFor(t, "the first copy", func(s OffsiteStatus) bool { return s.State == OffsiteCurrent })
	if done.LastCopyAt == nil || done.JobID != "" || done.NextCopyAt == nil || !done.NextCopyAt.After(*done.LastCopyAt) {
		t.Errorf("status after the copy = %+v; want a last copy and a next one", done)
	}
	runs, err := testFakeRestic.Snapshots(context.Background(), f.bucket)
	if err != nil || len(runs) != 1 {
		t.Fatalf("runs in the bucket = %+v, %v; want one", runs, err)
	}
	assertSnapshotFile(t, f.bucket, runs[0], "Built-in storage/Photos/beach.jpg", "beach")
	if copies := f.setting(t, runCacheKeyPrefix+OffsiteSerial); !strings.Contains(copies, `"completedAt"`) {
		t.Errorf("run cache = %s, want the copy", copies)
	}
	job := f.status(t, status.JobID)
	if job.Status != BackupStatusCompleted || job.TargetName != offsiteTargetName || job.TargetDeviceSerial != OffsiteSerial {
		t.Errorf("job = %+v, want completed onto the off-site copy", job)
	}
	if alert, err := OffsiteAlertFor(context.Background(), f.database.Queries, f.now); err != nil || alert != nil {
		t.Errorf("alert = %+v, %v; want none", alert, err)
	}
	// Two weeks without a copy and the admins are told.
	if alert, _ := OffsiteAlertFor(context.Background(), f.database.Queries, f.now.Add(15*24*time.Hour)); alert == nil || alert.State != OffsiteBehind {
		t.Errorf("alert after 15 days = %+v, want behind", alert)
	}

	// Changing the schedule keeps the keys and needs no recovery key again.
	change := f.setUp(OffsiteScheduleWeekly)
	change.AccessKeyID, change.SecretAccessKey, change.RecoveryKey = "", "", ""
	changed, err := SetOffsite(change)
	if err != nil || changed.Schedule != OffsiteScheduleWeekly || !changed.HasRecoveryKey || changed.LastCopyAt == nil {
		t.Fatalf("change = %+v, %v; want weekly, key and history kept", changed, err)
	}
	if got := f.opened[len(f.opened)-1]; got.SecretAccessKey != testSecretKey {
		t.Errorf("the change opened the bucket with %q, want the stored key", got.SecretAccessKey)
	}

	// Turning it off forgets the bucket and leaves what is in it.
	if err := RemoveOffsite(f.params()); err != nil {
		t.Fatalf("RemoveOffsite: %v", err)
	}
	if after, _ := GetOffsite(f.params()); after.Configured || after.State != OffsiteNotSetUp {
		t.Errorf("after turning off = %+v, want not set up", after)
	}
	if runs, _ := testFakeRestic.Snapshots(context.Background(), f.bucket); len(runs) != 1 {
		t.Errorf("turning off removed the copy from the bucket")
	}
	if err := RemoveOffsite(f.params()); !errors.Is(err, ErrOffsiteNotSetUp) {
		t.Errorf("turning off twice = %v, want ErrOffsiteNotSetUp", err)
	}
	if _, err := StartOffsiteBackup(f.params()); !errors.Is(err, ErrOffsiteNotSetUp) {
		t.Errorf("copy with nothing set up = %v, want ErrOffsiteNotSetUp", err)
	}
}

// A bucket that cannot be opened saves nothing and answers with a sentence
// for the person; restic's words and the keys stay out of it.
func TestOffsite_SetUpRefusals(t *testing.T) {
	f := newOffsiteFixture(t)
	f.initErr = errors.New("restic init failed: Fatal: create repository failed: The AWS Access Key Id you provided does not exist in our records: " + testAccessKeyID)
	_, err := SetOffsite(f.setUp(OffsiteScheduleOvernight))
	if serverutil.HTTPStatusOf(err) != 422 || err.Error() != offsiteSetupMessages[OffsiteFailureSignIn] {
		t.Fatalf("refused keys = %v (%d), want the sign-in sentence as a 422", err, serverutil.HTTPStatusOf(err))
	}
	if status, _ := GetOffsite(f.params()); status.Configured {
		t.Error("a refused setup was saved")
	}
	f.initErr = nil

	for name, tc := range map[string]struct {
		change func(*SetOffsiteParams)
		want   error
	}{
		"no recovery key the first time": {func(p *SetOffsiteParams) { p.RecoveryKey = "" }, ErrOffsiteRecoveryKey},
		"a recovery key of other words":  {func(p *SetOffsiteParams) { p.RecoveryKey = "correct horse battery staple" }, ErrOffsiteRecoveryKey},
		"no access keys the first time":  {func(p *SetOffsiteParams) { p.AccessKeyID, p.SecretAccessKey = "", "" }, ErrOffsiteAccessKey},
		"a key with a space":             {func(p *SetOffsiteParams) { p.SecretAccessKey = "two words" }, ErrOffsiteAccessKey},
		"plain http":                     {func(p *SetOffsiteParams) { p.Endpoint = "http://s3.example.com" }, ErrOffsiteEndpoint},
	} {
		params := f.setUp(OffsiteScheduleOvernight)
		tc.change(&params)
		if _, err := SetOffsite(params); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
	}
	if len(f.opened) != 1 {
		t.Errorf("the bucket was opened %d times, want only for the request that passed validation", len(f.opened))
	}
	if status, _ := GetOffsite(f.params()); status.Configured {
		t.Error("a refused setup was saved")
	}

	// Moving to another bucket is a new repository: it needs the key again.
	if _, err := SetOffsite(f.setUp(OffsiteScheduleOvernight)); err != nil {
		t.Fatal(err)
	}
	move := f.setUp(OffsiteScheduleOvernight)
	move.Bucket, move.RecoveryKey = "another-bucket", ""
	if _, err := SetOffsite(move); !errors.Is(err, ErrOffsiteRecoveryKey) {
		t.Errorf("another bucket without the key = %v, want ErrOffsiteRecoveryKey", err)
	}
	move.RecoveryKey, move.AccessKeyID, move.SecretAccessKey = testRecoveryKey, "", ""
	if _, err := SetOffsite(move); !errors.Is(err, ErrOffsiteAccessKey) {
		t.Errorf("another bucket without access keys = %v, want ErrOffsiteAccessKey", err)
	}
}

// A copy the provider refuses fails its job, is counted and classified, and
// reaches the bell at once when trying again cannot fix it; an unreachable
// provider is retried once before anyone is told. A later success clears it.
func TestOffsite_FailedCopies(t *testing.T) {
	f := newOffsiteFixture(t)
	if _, err := SetOffsite(f.setUp(OffsiteScheduleOvernight)); err != nil {
		t.Fatal(err)
	}
	f.runJobs(t)
	ctx := context.Background()
	copyOnce := func(want OffsiteCopyState) (OffsiteStatus, BackupJob) {
		t.Helper()
		jobID, err := StartOffsiteBackup(f.params())
		if err != nil {
			t.Fatalf("StartOffsiteBackup: %v", err)
		}
		status := f.waitFor(t, string(want), func(s OffsiteStatus) bool { return s.JobID == "" && s.State == want })
		return status, f.status(t, jobID)
	}

	f.backupErr = errors.New(`restic backup failed: Fatal: unable to open config file: Stat: Get "https://s3.us-west-004.backblazeb2.com/": dial tcp: lookup s3.us-west-004.backblazeb2.com: no such host`)
	status, job := copyOnce(OffsiteRetrying)
	if status.Failure != OffsiteFailureUnreachable || status.FailedAt == nil || job.Status != BackupStatusFailed {
		t.Fatalf("first unreachable copy: status %+v, job %+v", status, job)
	}
	if alert, _ := OffsiteAlertFor(ctx, f.database.Queries, f.now); alert != nil {
		t.Errorf("alert after one unreachable copy = %+v, want none yet", alert)
	}
	copyOnce(OffsiteFailed)
	if alert, _ := OffsiteAlertFor(ctx, f.database.Queries, f.now); alert == nil || alert.State != OffsiteFailed || alert.Failure != OffsiteFailureUnreachable {
		t.Errorf("alert after two = %+v, want failed, unreachable", alert)
	}

	f.backupErr = nil
	if status, _ := copyOnce(OffsiteCurrent); status.Failure != "" || status.FailedAt != nil {
		t.Errorf("status after a good copy = %+v, want the failure cleared", status)
	}
	if alert, _ := OffsiteAlertFor(ctx, f.database.Queries, f.now); alert != nil {
		t.Errorf("alert after a good copy = %+v, want none", alert)
	}

	// Refused keys need someone: one failure is enough, and the job's error
	// names no key.
	f.backupErr = errors.New("restic backup failed: Fatal: InvalidAccessKeyId: " + testAccessKeyID + " signed with " + testSecretKey)
	status, job = copyOnce(OffsiteFailed)
	if status.Failure != OffsiteFailureSignIn {
		t.Errorf("failure = %s, want sign-in", status.Failure)
	}
	if strings.Contains(job.ErrorMsg, testAccessKeyID) || strings.Contains(job.ErrorMsg, testSecretKey) || !strings.Contains(job.ErrorMsg, "[redacted]") {
		t.Errorf("job error = %q, want the keys scrubbed", job.ErrorMsg)
	}

	// Access keys sealed by another Quark's machine key open nothing here.
	f.dataDir = t.TempDir()
	if status, _ := GetOffsite(f.params()); !status.NeedsAccessKeys {
		t.Errorf("status on a replacement Quark = %+v, want needsAccessKeys", status)
	}
}

// A second copy cannot start while one is pending, and the off-site copy
// cannot be turned off under it.
func TestOffsite_OneCopyAtATime(t *testing.T) {
	f := newOffsiteFixture(t)
	if _, err := SetOffsite(f.setUp(OffsiteScheduleOvernight)); err != nil {
		t.Fatal(err)
	}
	// No dispatcher is running, so the job stays pending.
	jobID, err := StartOffsiteBackup(f.params())
	if err != nil {
		t.Fatal(err)
	}
	var inProgress *BackupInProgressError
	if _, err := StartOffsiteBackup(f.params()); !errors.As(err, &inProgress) || inProgress.JobID != jobID {
		t.Errorf("second copy = %v, want in progress as job %s", err, jobID)
	}
	if err := RemoveOffsite(f.params()); !errors.Is(err, ErrOffsiteBusy) {
		t.Errorf("turning off under a copy = %v, want ErrOffsiteBusy", err)
	}
	if status, _ := GetOffsite(f.params()); status.State != OffsiteCopying || status.JobID != jobID {
		t.Errorf("status = %+v, want copying as job %s", status, jobID)
	}
	row, err := f.database.Queries.GetActiveBackupJob(context.Background(), OffsiteSerial)
	if err != nil || row.Lane != offsiteLane || row.Name != offsiteJobName {
		t.Errorf("job row = %+v, %v; want the off-site lane", row, err)
	}
}

// Setting up inside the overnight window starts the first copy at once, so a
// copy asked for by hand finds it in the way. The clock is the fixture's:
// read from the machine, this made every test that sets up the overnight
// schedule fail between 01:00 and 06:00 in Chicago.
func TestOffsite_SetUpInsideTheWindowStartsTheCopy(t *testing.T) {
	f := newOffsiteFixture(t)
	f.now = offsiteNight
	status, err := SetOffsite(f.setUp(OffsiteScheduleOvernight))
	if err != nil || status.State != OffsiteCopying || status.JobID == "" {
		t.Fatalf("setup at 02:00 = %+v, %v; want the first copy started", status, err)
	}
	var inProgress *BackupInProgressError
	if _, err := StartOffsiteBackup(f.params()); !errors.As(err, &inProgress) || inProgress.JobID != status.JobID {
		t.Errorf("copy now = %v, want in progress as job %s", err, status.JobID)
	}

	// By day the same setup starts nothing, and a copy by hand goes ahead.
	day := newOffsiteFixture(t)
	status, err = SetOffsite(day.setUp(OffsiteScheduleOvernight))
	if err != nil || status.JobID != "" || status.NextCopyAt == nil || !status.NextCopyAt.After(day.now) {
		t.Fatalf("setup at 14:00 = %+v, %v; want nothing started and a next copy tonight", status, err)
	}
	if _, err := StartOffsiteBackup(day.params()); err != nil {
		t.Errorf("copy now at 14:00: %v", err)
	}
}

// The schedule starts the copy inside the overnight window and not by day,
// through the same pass that starts the backup drives'.
func TestOffsite_ScheduleStartsInTheWindow(t *testing.T) {
	f := newOffsiteFixture(t)
	if _, err := SetOffsite(f.setUp(OffsiteScheduleOvernight)); err != nil {
		t.Fatal(err)
	}
	chicago, _ := time.LoadLocation("America/Chicago")
	params := f.params()
	f.now = time.Date(2026, 11, 10, 14, 0, 0, 0, chicago)
	if jobID, err := startOffsiteIfDue(params); err != nil || jobID != "" {
		t.Fatalf("at 14:00 = %q, %v; want nothing started", jobID, err)
	}
	f.now = time.Date(2026, 11, 11, 1, 5, 0, 0, chicago)
	jobID, err := startOffsiteIfDue(params)
	if err != nil || jobID == "" {
		t.Fatalf("at 01:05 = %q, %v; want a copy started", jobID, err)
	}
	if again, err := startOffsiteIfDue(params); err != nil || again != "" {
		t.Errorf("a second pass = %q, %v; want nothing while one is pending", again, err)
	}

	// The window closing on a copy pauses it: no error, no failure counted.
	f.now = time.Date(2026, 11, 11, 5, 59, 0, 0, chicago)
	run, err := beginOffsiteRun(context.Background(), params)
	if err != nil {
		t.Fatal(err)
	}
	<-run.ctx.Done() // 06:00 on that date is long past
	if err := run.finish(run.ctx.Err()); err != nil {
		t.Errorf("a copy stopped by the window ended with %v, want nil", err)
	}
	state, _ := readOffsiteState(context.Background(), f.database.Queries)
	if state.PausedAt.IsZero() || state.Failures != 0 {
		t.Errorf("state = %+v, want paused and no failure", state)
	}
	if status := offsiteStatus(offsiteTarget{Endpoint: "e", Bucket: "b", Schedule: OffsiteScheduleOvernight}, state, "", f.now); status.State != OffsitePaused {
		t.Errorf("state = %s, want paused", status.State)
	}

	// StartDueBackups is the pass the server runs.
	if _, err := f.database.Db.Exec(`UPDATE jobs SET status = 'canceled' WHERE status = 'pending'`); err != nil {
		t.Fatal(err)
	}
	if err := writeOffsiteRow(context.Background(), f.database.Queries, offsiteStateKey, offsiteState{}); err != nil {
		t.Fatal(err)
	}
	daily := f.setUp(OffsiteScheduleDaily)
	daily.Queue, daily.RecoveryKey = nil, ""
	if _, err := SetOffsite(daily); err != nil {
		t.Fatal(err)
	}
	started, err := StartDueBackups(StartDueBackupsParams{Ctx: context.Background(), Queries: f.database.Queries, Registry: f.registry, Queue: f.queue, Now: f.clock})
	if err != nil || len(started.JobIDs) != 1 {
		t.Fatalf("StartDueBackups = %+v, %v; want the off-site copy started", started, err)
	}
}
