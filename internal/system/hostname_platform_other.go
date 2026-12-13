//go:build !linux

package system

import "context"

// hostnameUnavailableReason: only a Linux Quark has systemd-hostnamed and Avahi on D-Bus.
func hostnameUnavailableReason() Reason {
	return ReasonUnsupportedOS
}

func dbusSetStaticHostname(context.Context, string) error {
	return ErrHostnameUnavailable
}

func dbusAdvertisedHostname(context.Context) (string, error) {
	return "", nil
}
