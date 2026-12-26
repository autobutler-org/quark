// cspell:ignore Atim Nsec

package vfs_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestSetModTimeKeepsAccessTime checks every host-backed namespace dates a
// file, on the internal drive and on a USB device, and leaves its access time
// alone (#3973).
func TestSetModTimeKeepsAccessTime(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	localRoot := t.TempDir()
	local, err := vfstest.NewLocalVFS(localRoot, "files")
	if err != nil {
		t.Fatal(err)
	}
	internal, usb := newDeviceMount(t), newDeviceMount(t)
	svc := storageutil.NewStorageService(newDevicesDetector(internal.device(""), usb.device("A")))

	for name, tc := range map[string]struct {
		fsys vfs.VFS
		dir  string
	}{
		"local":    {local, localRoot},
		"internal": {vfs.NewDeviceStorageServiceVFS(svc, ""), internal.filesDir},
		"usb":      {vfs.NewDeviceStorageServiceVFS(svc, "A"), usb.filesDir},
	} {
		t.Run(name, func(t *testing.T) {
			host := filepath.Join(tc.dir, "a.jpg")
			if err := os.MkdirAll(tc.dir, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(host, []byte("x"), 0o644); err != nil {
				t.Fatal(err)
			}
			atime := time.Date(2020, 1, 2, 3, 4, 5, 0, time.UTC)
			if err := os.Chtimes(host, atime, time.Now()); err != nil {
				t.Fatal(err)
			}
			want := time.Date(2014, 7, 4, 12, 0, 0, 0, time.UTC)

			setter, ok := tc.fsys.(vfs.TimeSetter)
			if !ok {
				t.Fatal("namespace does not implement vfs.TimeSetter")
			}
			if err := setter.SetModTime(ctx, "a.jpg", want); err != nil {
				t.Fatalf("SetModTime: %v", err)
			}
			// Read before Stat, which hashes a local file and so reads it.
			if got := accessTime(t, host); !got.Equal(atime) {
				t.Errorf("access time = %v, want it kept at %v", got, atime)
			}
			info, err := tc.fsys.Stat(ctx, "a.jpg")
			if err != nil {
				t.Fatal(err)
			}
			if !info.ModTime.Equal(want) {
				t.Errorf("ModTime = %v, want %v", info.ModTime, want)
			}

			if err := setter.SetModTime(ctx, "missing.jpg", want); !errors.Is(err, vfs.ErrNotFound) {
				t.Errorf("missing file: err = %v, want vfs.ErrNotFound", err)
			}
		})
	}
}

// TestSetModTimeRefusesTheTrash checks a storage-service namespace changes
// nothing in the trash, as for every other change.
func TestSetModTimeRefusesTheTrash(t *testing.T) {
	t.Parallel()
	internal := newDeviceMount(t)
	svc := storageutil.NewStorageService(newDevicesDetector(internal.device("")))
	fsys := vfs.NewDeviceStorageServiceVFS(svc, "")
	err := fsys.SetModTime(context.Background(), ".trash/x/a.jpg", time.Now())
	if !errors.Is(err, vfs.ErrPermissionDenied) {
		t.Errorf("err = %v, want vfs.ErrPermissionDenied", err)
	}
}

// accessTime reads the host file's access time, which os.FileInfo does not
// carry.
func accessTime(t *testing.T, host string) time.Time {
	t.Helper()
	fi, err := os.Stat(host)
	if err != nil {
		t.Fatal(err)
	}
	st := fi.Sys().(*syscall.Stat_t)
	return time.Unix(st.Atim.Sec, st.Atim.Nsec).UTC()
}
