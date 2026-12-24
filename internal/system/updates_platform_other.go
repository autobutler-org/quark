//go:build !linux

// cspell:ignore dbus

package system

import "context"

// otaUnavailableReason: only a Linux NixOS Quark has quark-ota-update.service on D-Bus.
func otaUnavailableReason(context.Context) Reason {
	return ReasonUnsupportedOS
}

func dbusOTAUnitStatus(context.Context) (OTAUnitStatus, error) {
	return OTAUnitStatus{}, ErrUpdatesUnavailable
}

func dbusOTAStartUnit(context.Context) error {
	return ErrUpdatesUnavailable
}

func dbusOTAStopUnit(context.Context) error {
	return ErrUpdatesUnavailable
}

func dbusRebootDevice(context.Context) error {
	return ErrUpdatesUnavailable
}
