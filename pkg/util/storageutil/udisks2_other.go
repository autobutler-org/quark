//go:build !linux

// cspell:words udisks

package storageutil

// newDefaultUDisksTransport returns nil on non-Linux hosts so USB probing,
// hotplug watching, and SMART health reads degrade cleanly without touching
// host hardware.
func newDefaultUDisksTransport() udisksTransport {
	return nil
}
