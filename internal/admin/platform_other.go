//go:build !linux

package admin

// serviceReason: only a Linux Quark runs under the systemd unit that repairs.
func serviceReason() Reason {
	return ReasonUnsupportedOS
}
