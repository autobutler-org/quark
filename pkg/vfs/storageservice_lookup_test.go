package vfs_test

import (
	"context"
	"sync/atomic"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

type countingDetector struct {
	*devicesDetector
	calls atomic.Int64
}

func (c *countingDetector) DetectDevices() ([]storageutil.Device, error) {
	c.calls.Add(1)
	return c.devicesDetector.DetectDevices()
}

// TestStorageServiceVFS_SingleDeviceLookup verifies that Stat, Walk, Link,
// MkdirAll, and Move each resolve the managed device once rather than looking
// it up twice (#4602).
func TestStorageServiceVFS_SingleDeviceLookup(t *testing.T) {
	t.Parallel()
	mount := newDeviceMount(t)
	writeOnDisk(t, mount.filesDir, "dir/hello.txt", "hello")
	detector := &countingDetector{devicesDetector: newDevicesDetector(mount.device("USB-1"))}
	ctx := context.Background()

	cases := []struct {
		name string
		run  func(fsys *vfs.StorageServiceVFS) error
	}{
		{
			name: "Stat",
			run: func(fsys *vfs.StorageServiceVFS) error {
				info, err := fsys.Stat(ctx, "dir/hello.txt")
				if err != nil {
					return err
				}
				if info.DeviceName != "USB USB-1" {
					t.Errorf("DeviceName = %q, want %q", info.DeviceName, "USB USB-1")
				}
				return nil
			},
		},
		{
			name: "Walk",
			run: func(fsys *vfs.StorageServiceVFS) error {
				return fsys.Walk(ctx, "", func(vfs.FileInfo) error { return nil })
			},
		},
		{
			name: "MkdirAll",
			run: func(fsys *vfs.StorageServiceVFS) error {
				return fsys.MkdirAll(ctx, "sub/nested")
			},
		},
		{
			name: "Link",
			run: func(fsys *vfs.StorageServiceVFS) error {
				return fsys.Link(ctx, "dir/hello.txt", "sub/linked.txt")
			},
		},
		{
			name: "Move",
			run: func(fsys *vfs.StorageServiceVFS) error {
				return fsys.Move(ctx, "sub/linked.txt", "sub/moved.txt")
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			detector.calls.Store(0)
			fsys := vfs.NewDeviceStorageServiceVFS(storageutil.NewStorageService(detector), "USB-1")
			if err := tc.run(fsys); err != nil {
				t.Fatalf("%s: %v", tc.name, err)
			}
			if got := detector.calls.Load(); got != 1 {
				t.Errorf("%s triggered %d device lookups, want 1", tc.name, got)
			}
		})
	}
}
