package storageutil

// Detector interface for cross-platform storage detection
type Detector interface {
	DetectDevices() ([]Device, error)
}

// rootDetector is a Detector with a cheap path for file requests: the same
// devices as DetectDevices, but only DevicePath, MountPoint, IsInternal and
// UsbInfo are guaranteed. A Detector without it (a test fake) falls back to
// DetectDevices.
type rootDetector interface {
	DetectRoots() ([]Device, error)
}

// bytesFromStatfs reports total, used, and available bytes for one filesystem.
//
// Used is (blocks - free) * blockSize, matching health and gopsutil, not df's
// available column. Available stays Bavail * blockSize, the space a write can
// actually use. Root-reserved blocks sit in neither figure, so they are not
// shown as used twice, and used + available is not total.
func bytesFromStatfs(blocks, free, available, blockSize uint64) (total, used, avail uint64) {
	total = blocks * blockSize
	used = (blocks - free) * blockSize
	avail = available * blockSize
	return total, used, avail
}
