package backup

import (
	"context"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func memNamespaces(t *testing.T, namespaces map[string]vfs.VFS) vfs.Registry {
	t.Helper()
	reg := vfs.NewRegistry()
	for serial, fsys := range namespaces {
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	return reg
}

func memWith(t *testing.T, serial string, filesMap map[string]string) *vfstest.MemVFS {
	t.Helper()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
	for p, content := range filesMap {
		if err := fsys.Write(t.Context(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	return fsys
}

func assertMemContent(t *testing.T, fsys vfs.VFS, p, want string) {
	t.Helper()
	f, err := fsys.Open(t.Context(), p)
	if err != nil {
		t.Errorf("%s: %v", p, err)
		return
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != want {
		t.Errorf("%s = %q, want %q", p, got, want)
	}
}

type brokenVFS struct {
	*vfstest.MemVFS
}

func (b brokenVFS) Open(ctx context.Context, p string) (vfs.File, error) {
	f, err := b.MemVFS.Open(ctx, p)
	if err != nil {
		return nil, err
	}
	return &brokenFile{File: f}, nil
}

type brokenFile struct {
	vfs.File
	read bool
}

func (f *brokenFile) Read(p []byte) (int, error) {
	if f.read {
		return 0, errors.New("device went away")
	}
	f.read = true
	return f.File.Read(p[:1])
}

func TestSnapshotBackup_BetweenMemNamespaces(t *testing.T) {
	t.Parallel()
	internal := memWith(t, "", map[string]string{"photos/a.jpg": "photo-a"})
	usb := memWith(t, "USB-1", map[string]string{"docs/b.txt": "doc-b"})
	target := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	job := newJob(targetSerial(t))

	err := SnapshotBackup(t.Context(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{
		{Name: "Internal", Files: internal},
		{Name: "Stick", Serial: "USB-1", Files: usb},
	}, target)
	if err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}

	run := onlyRun(t, target)
	assertSnapshotFile(t, target, run, "Built-in storage/photos/a.jpg", "photo-a")
	assertSnapshotFile(t, target, run, "Stick (USB USB-1)/docs/b.txt", "doc-b")
	if job.FilesCopied != 2 || job.BytesCopied != int64(len("photo-a")+len("doc-b")) {
		t.Errorf("copied %d files, %d bytes", job.FilesCopied, job.BytesCopied)
	}

	result, err := VerifyBackup(VerifyBackupParams{
		Ctx:          t.Context(),
		Registry:     memNamespaces(t, map[string]vfs.VFS{"": internal, targetSerial(t): target}),
		DeviceSerial: targetSerial(t),
		Full:         true,
	})
	if err != nil {
		t.Fatalf("VerifyBackup: %v", err)
	}
	if result.OK != 2 || len(result.Missing)+len(result.Corrupted)+len(result.Added) != 0 {
		t.Errorf("verify = %+v, want 2 OK and nothing else", result)
	}
}

func TestSnapshotBackup_InterruptedCopyLeavesNoSnapshot(t *testing.T) {
	t.Parallel()
	src := brokenVFS{memWith(t, "USB-1", map[string]string{"big.bin": "0123456789"})}
	target := makeTarget(t)
	job := newJob(targetSerial(t))

	err := SnapshotBackup(t.Context(), SnapshotBackupParams{
		TargetDeviceSerial: targetSerial(t),
		Job:                job,
	}, []SourceDevice{{Name: "Stick", Serial: "USB-1", Files: src}}, target.VFS)
	if err == nil {
		t.Fatal("SnapshotBackup succeeded copying from a failing drive")
	}
	if job.Status != BackupStatusFailed {
		t.Errorf("status = %s, want FAILED", job.Status)
	}
	runs, err := ListRuns(t.Context(), target.VFS)
	if err != nil || len(runs) != 0 {
		t.Errorf("runs after failed backup = %+v, %v; want none", runs, err)
	}
}

func TestVerifyBackup_UnattachedDeviceIsNotFound(t *testing.T) {
	t.Parallel()
	_, err := VerifyBackup(VerifyBackupParams{
		Ctx:          t.Context(),
		Registry:     memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace(""))}),
		DeviceSerial: "unplugged",
	})
	var notFound *files.NotFoundError
	if !errors.As(err, &notFound) || !errors.Is(err, files.ErrNoDevice) {
		t.Fatalf("VerifyBackup on an unplugged drive = %v, want a NotFoundError for ErrNoDevice", err)
	}
}

func TestStartSnapshotBackup_UnattachedTargetIsNotManaged(t *testing.T) {
	t.Parallel()
	const serial = "USB-001"
	ctx := t.Context()
	queries := newRolesQueries(t)
	if err := queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{
		DeviceSerial: serial,
		Role:         "snapshot-backup",
	}); err != nil {
		t.Fatalf("seed role: %v", err)
	}

	_, err := StartSnapshotBackup(StartSnapshotBackupParams{
		Ctx:                ctx,
		Queries:            queries,
		Registry:           memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace(""))}),
		TargetDeviceSerial: serial,
	})
	if !errors.Is(err, ErrTargetNotManaged) {
		t.Fatalf("StartSnapshotBackup onto an unplugged drive = %v, want ErrTargetNotManaged", err)
	}
}
