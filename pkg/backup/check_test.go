package backup

import (
	"path"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func checkDue(t *testing.T, f jobFixture, registry vfs.Registry, bus *eventbus.Bus, now time.Time) []string {
	t.Helper()
	result, err := CheckDueBackups(CheckDueBackupsParams{
		Ctx: t.Context(), Queries: f.database.Queries, Registry: registry, EventBus: bus, Now: now,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result.Checked
}

func readCheck(t *testing.T, f jobFixture, serial string) Check {
	t.Helper()
	check, err := ReadCheck(t.Context(), f.database.Queries, serial)
	if err != nil {
		t.Fatal(err)
	}
	return check
}

// A scheduled backup is followed by a check of the run it made, recorded and
// announced. The drive is not checked again until a newer run lands or the
// check is CheckEvery old.
func TestCheckDueBackups_FollowsAScheduledBackup(t *testing.T) {
	t.Parallel()
	f := newJobFixture(t, dbtest.NewDB(t))
	writeTestFile(t, f.internal, "photos/a.jpg", "photo")
	inst := f.instance(nil)
	inst.run(t)
	setSchedule(t, f, targetSerial(t), "daily")
	jobs := startDue(t, f, inst)
	if len(jobs) != 1 {
		t.Fatalf("jobs = %v, want the scheduled backup", jobs)
	}
	f.waitStatus(t, jobs[0], BackupStatusCompleted)

	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	now := time.Now()
	if got := checkDue(t, f, f.registry, bus, now); !slices.Equal(got, []string{targetSerial(t)}) {
		t.Fatalf("checked = %v, want only the drive with a run", got)
	}
	check := readCheck(t, f, targetSerial(t))
	if !check.Passed || check.Run == "" || !check.CheckedAt.Equal(now) {
		t.Errorf("check = %+v, want a passed check of the new run at %v", check, now)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventBackupChecked || evt.Data != (eventbus.BackupChecked{DeviceSerial: targetSerial(t), Passed: true}) {
			t.Errorf("event = %+v, want backup_checked for the drive", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}

	if got := checkDue(t, f, f.registry, nil, now.Add(time.Hour)); len(got) != 0 {
		t.Errorf("an hour later checked %v, want nothing", got)
	}
	if got := checkDue(t, f, f.registry, nil, now.Add(CheckEvery)); !slices.Equal(got, []string{targetSerial(t)}) {
		t.Errorf("a week later checked %v, want the drive again", got)
	}
}

// A run whose data went missing fails its check, which FailedChecks lists
// until a later check passes.
func TestCheckDueBackups_RecordsAFailure(t *testing.T) {
	t.Parallel()
	f := newJobFixture(t, dbtest.NewDB(t))
	target := localFS(t, f.target)
	run := putRun(t, target, "2026-12-01 08.00", time.Now().Add(-time.Hour),
		[]ManifestDrive{{Folder: builtInFolder, Serial: "", Name: "Pi"}}, map[string]string{builtInFolder + "/a.txt": "a"})
	if err := target.Delete(t.Context(), path.Join(fakeDataDir, run.SnapshotID), vfs.DeleteOptions{Recursive: true}); err != nil {
		t.Fatal(err)
	}

	now := time.Now()
	checkDue(t, f, f.registry, nil, now)
	if check := readCheck(t, f, targetSerial(t)); check.Passed || check.Run != run.Folder {
		t.Fatalf("check = %+v, want a failed check of %s", check, run.Folder)
	}
	failed, err := FailedChecks(t.Context(), f.database.Queries)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := failed[targetSerial(t)]; !ok || len(failed) != 1 {
		t.Errorf("failed checks = %v, want the target only", failed)
	}

	putRun(t, target, "2026-12-02 08.00", now.Add(time.Minute),
		[]ManifestDrive{{Folder: builtInFolder, Serial: "", Name: "Pi"}}, map[string]string{builtInFolder + "/a.txt": "a"})
	checkDue(t, f, f.registry, nil, now.Add(2*time.Minute))
	if check := readCheck(t, f, targetSerial(t)); !check.Passed {
		t.Errorf("check after a new backup = %+v, want passed", check)
	}
}

// A drive that is unplugged is not checked, however old its last check, and
// keeps its last result.
func TestCheckDueBackups_SkipsAnUnpluggedDrive(t *testing.T) {
	t.Parallel()
	f := newJobFixture(t, dbtest.NewDB(t))
	putRun(t, localFS(t, f.target), "2026-12-01 08.00", time.Now().Add(-time.Hour),
		[]ManifestDrive{{Folder: builtInFolder, Serial: "", Name: "Pi"}}, map[string]string{builtInFolder + "/a.txt": "a"})
	old := `{"checkedAt":"2026-01-01T00:00:00Z","run":"2025-12-31 08.00","passed":false}`
	if err := f.database.Queries.SetSetting(t.Context(), db.SetSettingParams{Key: checkKeyPrefix + targetSerial(t), Value: old}); err != nil {
		t.Fatal(err)
	}
	unplugged := localNamespaces(t, map[string]string{"": f.internal})

	if got := checkDue(t, f, unplugged, nil, time.Now()); len(got) != 0 {
		t.Errorf("checked %v, want nothing with the drive unplugged", got)
	}
	want := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	if check := readCheck(t, f, targetSerial(t)); check.Passed || !check.CheckedAt.Equal(want) {
		t.Errorf("check = %+v, want the failed check from %v kept", check, want)
	}
}

// A drive whose lock a backup holds is left for the next pass.
func TestCheckDueBackups_SkipsABusyDrive(t *testing.T) {
	t.Parallel()
	f := newJobFixture(t, dbtest.NewDB(t))
	putRun(t, localFS(t, f.target), "2026-12-01 08.00", time.Now().Add(-time.Hour),
		[]ManifestDrive{{Folder: builtInFolder, Serial: "", Name: "Pi"}}, map[string]string{builtInFolder + "/a.txt": "a"})
	unlock := holdDrive(t, targetSerial(t))
	got := checkDue(t, f, f.registry, nil, time.Now())
	unlock()
	if len(got) != 0 {
		t.Errorf("checked %v while the drive was busy, want nothing", got)
	}
	if got := checkDue(t, f, f.registry, nil, time.Now()); !slices.Equal(got, []string{targetSerial(t)}) {
		t.Errorf("checked %v once free, want the drive", got)
	}
}
