//go:build !linux

package system

// defaultBluetoothBus: only a Linux Quark has BlueZ on D-Bus.
func defaultBluetoothBus() BluetoothBus {
	return UnavailableBluetoothBus(ReasonUnsupportedOS)
}
