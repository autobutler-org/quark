//go:build linux

package storageutil

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"syscall"
)

// detector implements storage detection for Linux.
type detector struct{}

func NewDetector() Detector {
	return &detector{}
}

// singleRootDetector exposes only the filesystem holding the configured data
// directory without probing host USB devices or udisks2 (#2969).
type singleRootDetector struct{}

// NewSingleRootDetector returns a Detector that exposes only the configured
// root filesystem without probing host USB hardware or mounts.
func NewSingleRootDetector() Detector {
	return &singleRootDetector{}
}

func (d *singleRootDetector) DetectDevices() ([]Device, error) {
	return detectRootOnly(true)
}

func (d *singleRootDetector) DetectRoots() ([]Device, error) {
	return detectRootOnly(false)
}

func detectRootOnly(categorize bool) ([]Device, error) {
	rootDevice, err := detectRootDevice(DataFilesystemPath(), categorize)
	if err != nil {
		return nil, err
	}
	if rootDevice == nil {
		return []Device{}, nil
	}
	return []Device{*rootDevice}, nil
}

// DetectDevices finds all storage devices on Linux.
//
// External USB storage devices are discovered through udisks2 over D-Bus and
// enriched with mount-point capacity via statfs.
func (d *detector) DetectDevices() ([]Device, error) {
	return detectDevices(true)
}

// DetectRoots returns the same devices as DetectDevices without walking each
// one's files to categorize its usage, the only expensive step on Linux (#2195).
func (d *detector) DetectRoots() ([]Device, error) {
	return detectDevices(false)
}

func usbDeviceDisplayName(usb UsbDevice) string {
	manufacturer := strings.TrimSpace(usb.GetManufacturer())
	product := strings.TrimSpace(usb.GetProduct())
	switch {
	case manufacturer != "" && product != "":
		return fmt.Sprintf("%s - %s", manufacturer, product)
	case product != "":
		return product
	case manufacturer != "":
		return manufacturer
	case usb.GetSerial() != "":
		return usb.GetSerial()
	default:
		return "USB Drive"
	}
}

func mountedPartitionFsType(usb UsbDevice, mountPath string) string {
	partitions, err := usb.Partitions()
	if err != nil {
		return ""
	}
	for _, p := range partitions {
		if mp, err := p.MountPath(); err == nil && mp == mountPath {
			return p.FsType()
		}
	}
	return ""
}

func detectDevices(categorize bool) ([]Device, error) {
	devices := []Device{}

	rootDevice, err := detectRootDevice(DataFilesystemPath(), categorize)
	if err != nil {
		return devices, err
	}
	if rootDevice != nil {
		devices = append(devices, *rootDevice)
	}

	usbDevices, err := ListUsbDevices(true)
	if err == nil {
		for _, usb := range usbDevices {
			name := usbDeviceDisplayName(usb)
			mountPath := usb.GetMountPath()
			devicePath, hasBlock := usb.BlockDevicePath()
			if mountPath == "" {
				dev := Device{
					Name:           name,
					DevicePath:     devicePath,
					MountPoint:     "",
					TotalBytes:     0,
					UsedBytes:      0,
					AvailableBytes: 0,
					IsInternal:     false,
					Model:          usb.GetProduct(),
					UsbInfo:        usb,
				}
				devices = append(devices, dev)
				continue
			}

			// Measure what is mounted, not the first partition: on a drive
			// formatted by Windows that is a 16 MiB reserved one (#4017).
			var stat syscall.Statfs_t
			if err := syscall.Statfs(mountPath, &stat); err != nil {
				continue
			}
			if !hasBlock {
				continue
			}
			sizeBytes, usedBytes, availableBytes := bytesFromStatfs(
				stat.Blocks,
				stat.Bfree,
				stat.Bavail,
				uint64(stat.Bsize),
			)

			device := Device{
				Name:           name,
				DevicePath:     devicePath,
				MountPoint:     mountPath,
				FileSystem:     mountedPartitionFsType(usb, mountPath),
				TotalBytes:     sizeBytes,
				UsedBytes:      usedBytes,
				AvailableBytes: availableBytes,
				IsInternal:     false,
				Model:          usb.GetProduct(),
				UsbInfo:        usb,
			}
			if categorize {
				device.ApplySimpleCategorization()
			}
			devices = append(devices, device)
		}
	}

	return devices, nil
}

// parseProcMountsFor scans /proc/mounts-formatted content from r and returns
// the device path and filesystem type of the mount holding path: the longest
// mount point that is path or one of its parents. Of several mounts stacked on
// one mount point the last wins, being the one statfs measures. Both are empty
// when no mount holds path.
func parseProcMountsFor(r io.Reader, path string) (devicePath, fsType string, err error) {
	longest := -1
	scanner := bufio.NewScanner(r)
	for scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if len(fields) < 3 {
			continue
		}
		// /proc/mounts fields: device mountPoint fsType options dump pass
		// ponytail: a mount point with a space in it is written "\040" here and
		// never matches, so the next mount up is reported; unescape if that bites.
		mountPoint := fields[1]
		if len(mountPoint) >= longest && (mountPoint == "/" || within(mountPoint, path)) {
			devicePath, fsType, longest = fields[0], fields[2], len(mountPoint)
		}
	}
	return devicePath, fsType, scanner.Err()
}

// detectRootDevice describes the internal device: the filesystem holding
// dataPath, an existing path that DataFilesystemPath resolves from the data
// directory. That is the root filesystem on the appliance and a mount of its
// own when a volume is mounted over the data directory, as in a container
// (#2467). The device, filesystem type and sizes all come from that one
// filesystem. MountPoint stays "/" whichever it is, because that is how
// GetDataDirForDevice and the managed-device lookups recognize the internal
// device.
func detectRootDevice(dataPath string, categorize bool) (*Device, error) {
	f, err := os.Open("/proc/mounts")
	if err != nil {
		return nil, fmt.Errorf("failed to open /proc/mounts: %w", err)
	}
	defer f.Close()

	rootSource, rootFsType, err := parseProcMountsFor(f, dataPath)
	if err != nil {
		return nil, fmt.Errorf("failed to read /proc/mounts: %w", err)
	}
	if rootSource == "" {
		return nil, nil // coverage: ignore - root mount always present on Linux
	}

	var stat syscall.Statfs_t
	if err := syscall.Statfs(dataPath, &stat); err != nil {
		return nil, fmt.Errorf("failed to stat the filesystem holding %s: %w", dataPath, err)
	}

	totalBytes, usedBytes, availableBytes := bytesFromStatfs(
		stat.Blocks,
		stat.Bfree,
		stat.Bavail,
		uint64(stat.Bsize),
	)

	// Not stored on Device. This ratio is used/total. df's Use% divides by
	// used plus available instead, which is a different number.
	var pct string
	if totalBytes > 0 {
		pct = strconv.Itoa(int(usedBytes*100/totalBytes)) + "%"
	} else {
		pct = "0%"
	}
	_ = pct // available for future use in Device

	device := &Device{
		DevicePath:     rootSource,
		MountPoint:     "/",
		FileSystem:     rootFsType,
		TotalBytes:     totalBytes,
		UsedBytes:      usedBytes,
		AvailableBytes: availableBytes,
		IsInternal:     true,
	}

	device.Name = rootDeviceName(device.MountPoint)

	if categorize {
		device.ApplySimpleCategorization()
	}
	return device, nil
}
