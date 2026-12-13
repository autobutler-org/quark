package deviceutil

import (
	"context"
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// EnableParams mounts the [storageutil.PickPartition] choice of a USB storage
// device via udisks2 and prepares the Quark data directory on it.
type EnableParams struct {
	// Ctx bounds the udisks2 D-Bus mount call. Nil defaults to context.Background.
	Ctx context.Context
	// Storage finds the device and holds the status cache to invalidate.
	Storage *storageutil.StorageService
	// Serial identifies the USB device to mount.
	Serial string
}

// EnableResult reports where the device ended up.
type EnableResult struct {
	MountPath string
	FilesDir  string
}

// Enable mounts a USB storage device via udisks2.
func Enable(params EnableParams) (EnableResult, error) {
	targetDevice, err := params.Storage.FindUsbDeviceBySerial(params.Serial)
	if err != nil {
		return EnableResult{}, &NotFoundError{Err: fmt.Errorf("USB device not found: %w", err)}
	}

	if !targetDevice.IsStorageDevice() {
		return EnableResult{}, invalid(errors.New("specified USB device is not a storage device"))
	}

	if mountPath := targetDevice.GetMountPath(); mountPath != "" {
		return EnableResult{}, invalid(errors.New("USB storage device is already mounted"))
	}

	partitions, err := targetDevice.Partitions()
	if err != nil {
		return EnableResult{}, fmt.Errorf("failed to retrieve partitions: %w", err)
	}
	partition, err := storageutil.PickPartition(partitions)
	if err != nil {
		return EnableResult{}, invalid(err)
	}
	mountPath, _ := partition.MountPath()
	if mountPath != "" {
		return EnableResult{}, invalid(errors.New("partition is already mounted"))
	}

	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	mountTargetPath, err := partition.Mount(ctx)
	if err != nil {
		return EnableResult{}, fmt.Errorf("failed to mount device: %w", err)
	}

	// Invalidate the device status cache so the next poll reflects the new
	// mount state immediately rather than returning stale data for up to 10s.
	params.Storage.InvalidateDeviceCache()

	filesDir, err := storageutil.GetFilesDirForDevice(mountTargetPath)
	if err != nil {
		return EnableResult{}, fmt.Errorf("failed to initialize data directory on mounted device: %w", err)
	}

	return EnableResult{MountPath: mountTargetPath, FilesDir: filesDir}, nil
}

// DisableParams unmounts a USB storage device via udisks2.
type DisableParams struct {
	// Ctx bounds the udisks2 D-Bus unmount call. Nil defaults to context.Background.
	Ctx context.Context
	// Storage finds the device and holds the status cache to invalidate.
	Storage *storageutil.StorageService
	// Serial identifies the USB device to unmount.
	Serial string
}

// DisableResult reports a completed unmount.
type DisableResult struct{}

// Disable unmounts a USB storage device via udisks2.
func Disable(params DisableParams) (DisableResult, error) {
	targetDevice, err := params.Storage.FindUsbDeviceBySerial(params.Serial)
	if err != nil {
		return DisableResult{}, &NotFoundError{Err: fmt.Errorf("USB device not found: %w", err)}
	}

	if !targetDevice.IsStorageDevice() {
		return DisableResult{}, invalid(errors.New("specified USB device is not a storage device"))
	}

	if targetDevice.GetMountPath() == "" {
		return DisableResult{}, invalid(errors.New("USB storage device is not mounted"))
	}

	partitions, err := targetDevice.Partitions()
	if err != nil {
		return DisableResult{}, fmt.Errorf("failed to retrieve partitions: %w", err)
	}
	var mounted storageutil.Partition
	for _, p := range partitions {
		if mp, err := p.MountPath(); err == nil && mp != "" {
			mounted = p
			break
		}
	}
	if mounted == nil {
		return DisableResult{}, invalid(errors.New("USB storage device is not mounted"))
	}

	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if err := mounted.Unmount(ctx); err != nil {
		return DisableResult{}, fmt.Errorf("failed to unmount device: %w", err)
	}

	// Invalidate the device status cache so the UI reflects the unmount immediately.
	params.Storage.InvalidateDeviceCache()

	return DisableResult{}, nil
}
