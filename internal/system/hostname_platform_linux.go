//go:build linux

package system

import (
	"context"
	"fmt"
	"os"

	"github.com/godbus/dbus/v5"
)

// hostnameUnavailableReason checks that this Quark is running under systemd.
func hostnameUnavailableReason() Reason {
	if os.Getenv("INVOCATION_ID") == "" {
		return ReasonNotService
	}
	return ReasonNone
}

func dbusSetStaticHostname(ctx context.Context, name string) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer conn.Close()
	obj := conn.Object("org.freedesktop.hostname1", dbus.ObjectPath("/org/freedesktop/hostname1"))
	if err := obj.CallWithContext(ctx, "org.freedesktop.hostname1.SetStaticHostname", 0, name, false).Err; err != nil {
		return fmt.Errorf("hostname1 SetStaticHostname: %w", err)
	}
	return nil
}

func dbusAdvertisedHostname(ctx context.Context) (string, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return "", fmt.Errorf("connect system bus: %w", err)
	}
	defer conn.Close()
	obj := conn.Object("org.freedesktop.Avahi", dbus.ObjectPath("/"))
	var advertised string
	if err := obj.CallWithContext(ctx, "org.freedesktop.Avahi.Server.GetHostName", dbus.FlagNoAutoStart).Store(&advertised); err != nil {
		return "", err
	}
	return advertised, nil
}
