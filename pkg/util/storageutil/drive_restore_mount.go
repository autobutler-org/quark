package storageutil

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// readOnlyMounter is a partition that can be mounted so that nothing can
// write to it. udisks2 partitions are; a partition that is not falls back to
// the ordinary mount.
type readOnlyMounter interface {
	MountReadOnly(ctx context.Context) (string, error)
}

// MountReadOnly asks udisks2 to mount the partition with the "ro" option and
// returns the mount point.
func (p *udisksPartition) MountReadOnly(ctx context.Context) (string, error) {
	if p.objectPath == "" {
		return "", errors.New("partition has no udisks2 object path")
	}
	if p.client == nil || p.client.transport == nil {
		return "", ErrUDisksUnavailable
	}
	options := noInteractionOptions()
	options["options"] = "ro"
	mountPath, err := p.client.transport.MountFilesystem(ctx, p.objectPath, options)
	if err != nil {
		return "", err
	}
	p.mountPath = mountPath
	return mountPath, nil
}

// HoldsQuarkBackup reports whether the drive mounted at mountPoint holds a
// Quark's backups: a restic repository under quark/data/files/backups, or a
// folder backup from before restic. It only reads.
func HoldsQuarkBackup(mountPoint string) bool {
	filesDir := ConstructFilesDir(GetDataDirForDevice(mountPoint))
	candidates := []string{
		filepath.Join(filesDir, BackupsDir, "restic", "config"),
		filepath.Join(filesDir, "backup_manifest.json"),
	}
	legacy, _ := filepath.Glob(filepath.Join(filesDir, BackupsDir, "*", "backup_manifest.json"))
	for _, candidate := range append(candidates, legacy...) {
		if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
			return true
		}
	}
	return false
}

// AutoMountDeviceForRestore is [AutoMountDevice] for a Quark with no account
// yet, where a drive just plugged in may be the household's only backup
// (docs/design/backup-drive-restore.md, "Safety rules"). The drive is mounted
// read-only first. One that holds a Quark's backups stays read-only and gets
// no data directory: nothing writes to it until a person says what to do
// with it. Any other drive is unmounted and mounted the ordinary way.
func AutoMountDeviceForRestore(device UsbDevice) (*AutoMountResult, error) {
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
	readOnly, ok := partition.(readOnlyMounter)
	if !ok {
		return AutoMountDevice(device)
	}
	ctx := context.Background()
	mountPath, err := readOnly.MountReadOnly(ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to mount device read-only: %w", err)
	}
	if HoldsQuarkBackup(mountPath) {
		return &AutoMountResult{Serial: serial, MountTargetPath: mountPath}, nil
	}
	if err := partition.Unmount(ctx); err != nil {
		// Still read-only, so still safe; it only cannot take files yet.
		return &AutoMountResult{Serial: serial, MountTargetPath: mountPath},
			fmt.Errorf("mounted read-only and could not remount for writing: %w", err)
	}
	return AutoMountDevice(device)
}
