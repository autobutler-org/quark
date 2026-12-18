//go:build !linux

package storageutil

import (
	"fmt"

	"golang.org/x/sys/unix"
)

// detector implements storage detection for non-Linux development hosts.
// It exposes only the built-in storage holding the configured local data
// directory without probing host USB or disk utilities.
type detector struct{}

func NewDetector() Detector {
	return &detector{}
}

// NewSingleRootDetector returns a Detector that exposes only the configured
// root filesystem without probing host USB hardware or mounts (#2969).
func NewSingleRootDetector() Detector {
	return &detector{}
}

func (d *detector) DetectDevices() ([]Device, error) {
	return detectLocalDataDevice(true)
}

func (d *detector) DetectRoots() ([]Device, error) {
	return detectLocalDataDevice(false)
}

func detectLocalDataDevice(categorize bool) ([]Device, error) {
	dataPath := DataFilesystemPath()
	var stat unix.Statfs_t
	if err := unix.Statfs(dataPath, &stat); err != nil {
		return nil, fmt.Errorf("failed to stat the filesystem holding %s: %w", dataPath, err)
	}

	totalBytes, usedBytes, availableBytes := bytesFromStatfs(
		stat.Blocks,
		stat.Bfree,
		stat.Bavail,
		uint64(stat.Bsize),
	)

	device := Device{
		Name:           rootDeviceName("/"),
		MountPoint:     "/",
		TotalBytes:     totalBytes,
		UsedBytes:      usedBytes,
		AvailableBytes: availableBytes,
		IsInternal:     true,
	}
	if categorize {
		device.ApplySimpleCategorization()
	}
	return []Device{device}, nil
}
