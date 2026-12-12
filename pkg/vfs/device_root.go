package vfs

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs/internal/hostfs"
)

// deviceRootNamespacePrefix is the prefix of every [DeviceRootNamespace].
const deviceRootNamespacePrefix = "device-root:"

// DeviceRootNamespace is the ID of the read-only namespace over the top of a
// USB device, "device-root:<serial>": the whole volume, where a camera keeps
// its DCIM folder (#4186), rather than the Quark files folder inside it that
// [FilesNamespace] holds. The internal drive has none.
func DeviceRootNamespace(serial string) string {
	return deviceRootNamespacePrefix + serial
}

// deviceRootNamespaceSerial reports the serial a device-root namespace ID
// names, and false for any other ID.
func deviceRootNamespaceSerial(namespaceID string) (string, bool) {
	serial, ok := strings.CutPrefix(namespaceID, deviceRootNamespacePrefix)
	return serial, ok && serial != ""
}

// DeviceRootFS returns the [DeviceRootNamespace] of serial: [ErrNotFound] for a
// device that is not attached, the internal drive's empty serial included.
func DeviceRootFS(reg Registry, serial string) (VFS, error) {
	if reg == nil || serial == "" {
		return nil, ErrNotFound
	}
	if fsys, ok := reg.Get(DeviceRootNamespace(serial)); ok {
		return fsys, nil
	}
	return nil, ErrNotFound
}

// DeviceRootVFS reads the whole volume of one USB device, from its mount
// point. It never writes: every change is [ErrPermissionDenied], so a camera
// card read through it is left exactly as it was. Build it with
// [NewDeviceRootVFS]; [SyncDeviceNamespaces] registers one for every attached
// USB device beside its files namespace.
type DeviceRootVFS struct {
	svc    *storageutil.StorageService
	serial string
}

// NewDeviceRootVFS returns the read-only namespace over the volume of the USB
// device with serial.
func NewDeviceRootVFS(svc *storageutil.StorageService, serial string) *DeviceRootVFS {
	return &DeviceRootVFS{svc: svc, serial: serial}
}

// root is the device's mount point and the device itself. A device that is
// gone, or has no mount, is [ErrNotFound].
func (v *DeviceRootVFS) root() (string, *storageutil.ManagedDevice, error) {
	device, err := v.svc.FindManagedDeviceBySerial(v.serial)
	if err != nil {
		return "", nil, err
	}
	if device == nil || device.MountPoint == "" || v.serial == "" {
		return "", nil, ErrNotFound
	}
	return device.MountPoint, device, nil
}

// resolve turns a namespace path into the host path under the mount point. A
// path escaping it is [ErrPermissionDenied].
func (v *DeviceRootVFS) resolve(path string) (string, *storageutil.ManagedDevice, error) {
	root, device, err := v.root()
	if err != nil {
		return "", nil, err
	}
	abs, err := resolveIn(root, path, false)
	if err != nil {
		return "", nil, err
	}
	return abs, device, nil
}

// List lists one folder of the volume, or its whole subtree with
// filter.Recursive. Folders carry their own size, not their contents'.
func (v *DeviceRootVFS) List(ctx context.Context, path string, filter *ListFilter) ([]FileInfo, error) {
	var out []FileInfo
	recursive := filter != nil && filter.Recursive
	err := v.walk(ctx, path, func(fi FileInfo) error {
		if matchesFilter(fi, filter) {
			out = append(out, fi)
		}
		if fi.IsDir && !recursive {
			return fs.SkipDir
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if out == nil {
		out = []FileInfo{}
	}
	return out, nil
}

// Walk streams the subtree at path one entry at a time. See [Walk].
func (v *DeviceRootVFS) Walk(ctx context.Context, path string, visit WalkFunc) error {
	return v.walk(ctx, path, visit)
}

// walk is [DeviceRootVFS.Walk], shared with List.
func (v *DeviceRootVFS) walk(ctx context.Context, path string, visit WalkFunc) error {
	dir, device, err := v.resolve(path)
	if err != nil {
		return err
	}
	nsID := DeviceRootNamespace(v.serial)
	err = hostWalkDir(ctx, dir, device.Name, device.MountPoint, v.serial, func(f walkedFile) error {
		return visit(deviceFileInfoToVFS(f.Info, nsID, path, f.RelPath))
	})
	if errors.Is(err, storageutil.ErrPathNotFound) {
		return ErrNotFound
	}
	return err
}

// Stat returns metadata for one path on the volume.
func (v *DeviceRootVFS) Stat(_ context.Context, path string) (FileInfo, error) {
	abs, device, err := v.resolve(path)
	if err != nil {
		return FileInfo{}, err
	}
	fi, err := os.Stat(abs)
	if err != nil {
		return FileInfo{}, hostfs.MapErr(err)
	}
	return FileInfo{
		Name:         fi.Name(),
		Path:         hostfs.CleanPath(path),
		IsDir:        fi.IsDir(),
		Size:         fi.Size(),
		ModTime:      fi.ModTime(),
		MimeType:     MimeTypeForName(fi.Name()),
		Namespace:    DeviceRootNamespace(v.serial),
		DeviceSerial: v.serial,
		DeviceName:   device.Name,
		DevicePath:   device.MountPoint,
	}, nil
}

// Open opens a file on the volume for reading.
func (v *DeviceRootVFS) Open(_ context.Context, path string) (File, error) {
	abs, _, err := v.resolve(path)
	if err != nil {
		return nil, err
	}
	return hostfs.Open(abs)
}

// Write is refused: the namespace is read-only.
func (v *DeviceRootVFS) Write(context.Context, string, io.Reader, WriteOptions) error {
	return ErrPermissionDenied
}

// Delete is refused: the namespace is read-only.
func (v *DeviceRootVFS) Delete(context.Context, string, DeleteOptions) error {
	return ErrPermissionDenied
}

// MkdirAll is refused: the namespace is read-only.
func (v *DeviceRootVFS) MkdirAll(context.Context, string) error {
	return ErrPermissionDenied
}

// Move is refused: the namespace is read-only.
func (v *DeviceRootVFS) Move(context.Context, string, string) error {
	return ErrPermissionDenied
}

// Copy is refused: the namespace is read-only.
func (v *DeviceRootVFS) Copy(context.Context, string, string, CopyOptions) error {
	return ErrPermissionDenied
}

// Watch is not supported.
func (v *DeviceRootVFS) Watch(context.Context, string) (<-chan WatchEvent, error) {
	return nil, ErrWatchNotSupported
}

// DeviceRootSerials is the serial of every device with a [DeviceRootNamespace]
// in reg, sorted.
func DeviceRootSerials(reg Registry) []string {
	var serials []string
	if reg == nil {
		return serials
	}
	for _, ns := range reg.List("") {
		if serial, ok := deviceRootNamespaceSerial(ns.ID); ok {
			serials = append(serials, serial)
		}
	}
	slices.Sort(serials)
	return serials
}
