//go:build !linux

package system

// hostnameUnavailableReason: only a Linux Quark has systemd, sudoers and the helper.
func hostnameUnavailableReason() Reason {
	return ReasonUnsupportedOS
}
