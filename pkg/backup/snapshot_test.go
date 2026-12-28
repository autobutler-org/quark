package backup

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func makeSource(t *testing.T, name, serial string, files map[string]string) SourceDevice {
	t.Helper()
	dir := t.TempDir()
	for p, content := range files {
		full := filepath.Join(dir, p)
		os.MkdirAll(filepath.Dir(full), 0o755)
		os.WriteFile(full, []byte(content), 0o644)
	}
	return SourceDevice{Name: name, Serial: serial, Files: localFS(t, dir)}
}

type localTarget struct {
	vfs.VFS
	FilesDir string
}

func makeTarget(t *testing.T) localTarget {
	t.Helper()
	dir := t.TempDir()
	return localTarget{VFS: localFS(t, dir), FilesDir: dir}
}

func newJob(targetSerial string) *BackupJob {
	return &BackupJob{
		ID:                 "test-job-1",
		Status:             BackupStatusPending,
		TargetDeviceSerial: targetSerial,
		CreatedAt:          time.Now(),
		UpdatedAt:          time.Now(),
	}
}

func TestSnapshotBackup_MultiSource(t *testing.T) {
	t.Parallel()
	src1 := makeSource(t, "Drive A", "SERIAL-A", map[string]string{
		"photos/a.jpg": "photo-a",
		"docs/a.txt":   "doc-a",
	})
	src2 := makeSource(t, "Drive B", "SERIAL-B", map[string]string{
		"photos/b.jpg": "photo-b",
	})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{src1, src2}, target.VFS)
	if err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	run := onlyRun(t, target)
	assertSnapshotFile(t, target.VFS, run, "Drive A (USB SERIAL-A)/photos/a.jpg", "photo-a")
	assertSnapshotFile(t, target.VFS, run, "Drive A (USB SERIAL-A)/docs/a.txt", "doc-a")
	assertSnapshotFile(t, target.VFS, run, "Drive B (USB SERIAL-B)/photos/b.jpg", "photo-b")

	if job.Status != BackupStatusCompleted {
		t.Errorf("expected COMPLETED, got %s", job.Status)
	}
	if job.FilesCopied != 3 {
		t.Errorf("expected 3 files copied, got %d", job.FilesCopied)
	}
	if job.TotalFiles != 3 {
		t.Errorf("expected 3 total files, got %d", job.TotalFiles)
	}
}

func TestSnapshotBackup_InternalDevice(t *testing.T) {
	t.Parallel()
	src := makeSource(t, "Pi Storage", "", map[string]string{
		"data.txt": "internal-data",
	})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{src}, target.VFS)
	if err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	run := onlyRun(t, target)
	assertSnapshotFile(t, target.VFS, run, "Built-in storage/data.txt", "internal-data")
}

func TestSnapshotBackup_IncludesSavedEditOriginals(t *testing.T) {
	t.Parallel()
	src := makeSource(t, "Pi Storage", "", map[string]string{
		"beach.jpg": "edited at the root",
		storageutil.OriginalsDirName + "/beach.jpg":                 "original at the root",
		"trip/day1/sunset.jpg":                                      "edited",
		"trip/day1/" + storageutil.OriginalsDirName + "/sunset.jpg": "original",
		"trip/plain.jpg":                                            "never edited",
		"trip/" + storageutil.VersionsDirName + "/plain.jpg/1.snap": "old version",
	})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	if err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{src}, target.VFS); err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	run := onlyRun(t, target)
	assertSnapshotFile(t, target.VFS, run, "Built-in storage/"+storageutil.OriginalsDirName+"/beach.jpg", "original at the root")
	assertSnapshotFile(t, target.VFS, run, "Built-in storage/trip/day1/"+storageutil.OriginalsDirName+"/sunset.jpg", "original")
	if job.FilesCopied != 5 {
		t.Errorf("FilesCopied = %d, want 3 photos + 2 originals", job.FilesCopied)
	}
}

func TestSnapshotBackup_EmptySource(t *testing.T) {
	t.Parallel()
	src := makeSource(t, "Empty", "SER1", map[string]string{})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{src}, target.VFS)
	if err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	if job.Status != BackupStatusCompleted {
		t.Errorf("expected COMPLETED, got %s", job.Status)
	}
	if job.TotalFiles != 0 {
		t.Errorf("expected 0 total files, got %d", job.TotalFiles)
	}
}

func TestSnapshotBackup_Cancellation(t *testing.T) {
	t.Parallel()
	src := makeSource(t, "Drive", "SER1", map[string]string{
		"a.txt": "a",
		"b.txt": "b",
		"c.txt": "c",
	})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{src}, target.VFS)

	if err == nil {
		t.Error("expected error from canceled context")
	}
	if job.Status != BackupStatusFailed {
		t.Errorf("expected FAILED status, got %s", job.Status)
	}
}

func TestSnapshotBackup_EventBusPublish(t *testing.T) {
	t.Parallel()
	src := makeSource(t, "Drive", "SER1", map[string]string{
		"file.txt": "data",
	})
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	bus := eventbus.New()
	ch, unsub := bus.Subscribe("test")
	defer unsub()

	err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
		EventBus:           bus,
	}, []SourceDevice{src}, target.VFS)
	if err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	gotStarted := false
	gotCompleted := false
	for {
		select {
		case evt := <-ch:
			if evt.Kind == eventbus.EventBackupStarted {
				gotStarted = true
			}
			if evt.Kind == eventbus.EventBackupCompleted {
				gotCompleted = true
			}
		default:
			goto done
		}
	}
done:
	if !gotStarted {
		t.Error("expected backup_started event")
	}
	if !gotCompleted {
		t.Error("expected backup_completed event")
	}
}

func TestDriveDirName(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name, serial, want string
	}{
		{"My Drive", "ABCDEF123456", "My Drive (USB ABCDEF12)"},
		{"Drive", "SHORT", "Drive (USB SHORT)"},
		{"", "SER", "Drive (USB SER)"},
		{"Pi Storage", "", "Built-in storage"},
		{"Bad/Name:Here", "SER1", "Bad_Name_Here (USB SER1)"},
		{"Quark", "SER/../X", "Quark (USB SER_.._X)"},
	}
	for _, tt := range tests {
		got := driveDirName(tt.name, tt.serial)
		if got != tt.want {
			t.Errorf("driveDirName(%q, %q) = %q, want %q", tt.name, tt.serial, got, tt.want)
		}
	}
}

func TestSanitizeName(t *testing.T) {
	t.Parallel()
	tests := []struct {
		input, want string
	}{
		{"normal", "normal"},
		{"has/slash", "has_slash"},
		{"has:colon", "has_colon"},
		{"a*b?c", "a_b_c"},
		{"  spaces  ", "spaces"},
	}
	for _, tt := range tests {
		got := sanitizeName(tt.input)
		if got != tt.want {
			t.Errorf("sanitizeName(%q) = %q, want %q", tt.input, got, tt.want)
		}
	}
}

func assertFileContent(t *testing.T, p, expected string) {
	t.Helper()
	data, err := os.ReadFile(p)
	if err != nil {
		t.Fatalf("failed to read %s: %v", p, err)
	}
	if string(data) != expected {
		t.Errorf("file %s: expected %q, got %q", p, expected, string(data))
	}
}
