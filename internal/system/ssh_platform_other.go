//go:build !linux

package system

// sshUnavailableReason: only a Linux Quark has sshd, systemd and the helper.
func sshUnavailableReason() Reason {
	return ReasonUnsupportedOS
}
