//go:build !linux

package system

import "context"

// sshUnavailableReason: only a Linux Quark has sshd and systemd on D-Bus.
func sshUnavailableReason() Reason {
	return ReasonUnsupportedOS
}

func dbusSSHIsActive(context.Context) (bool, error) {
	return false, ErrSSHUnavailable
}

func dbusSSHSetEnabled(context.Context, bool) error {
	return ErrSSHUnavailable
}
