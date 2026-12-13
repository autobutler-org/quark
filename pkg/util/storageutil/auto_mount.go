package storageutil

import (
	"context"
	"errors"
	"fmt"
)

// AutoMountResult holds the outcome of a successful auto-mount operation.
type AutoMountResult struct {
	Serial          string
	MountTargetPath string
}

// AutoMountDevice mounts the [PickPartition] choice of the given USB storage device
// via udisks2, then initializes the files data directory structure on it.
//
// It is a no-op (returns nil, nil) if the device is already mounted.
// Returns an error if any step fails.
func AutoMountDevice(device UsbDevice) (*AutoMountResult, error) {
	if device.GetMountPath() != "" {
		return nil, nil // already mounted
	}

	serial := device.GetSerial()
	if serial == "" {
		return nil, errors.New("device has no serial number")
	}

	partitions, err := device.Partitions()
	if err != nil {
		return nil, fmt.Errorf("failed to list partitions: %w", err)
	}
	partition, err := PickPartition(partitions)
	if err != nil {
		return nil, err
	}

	mountTargetPath, err := partition.Mount(context.Background())
	if err != nil {
		return nil, fmt.Errorf("failed to mount device: %w", err)
	}

	if err := InitializeDeviceDataDir(mountTargetPath); err != nil {
		// Non-fatal: mount succeeded, data dir init failed. Log at call site.
		return &AutoMountResult{Serial: serial, MountTargetPath: mountTargetPath},
			fmt.Errorf("mounted but failed to initialize data dir: %w", err)
	}

	return &AutoMountResult{Serial: serial, MountTargetPath: mountTargetPath}, nil
}
