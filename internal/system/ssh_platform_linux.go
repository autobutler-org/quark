//go:build linux

package system

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/godbus/dbus/v5"
)

const (
	sshUnitName = "sshd.service"
	passwdPath  = "/etc/passwd"
)

// sshUnavailableReason checks that this Quark is running under systemd and the
// quark account has a login shell.
func sshUnavailableReason() Reason {
	if os.Getenv("INVOCATION_ID") == "" {
		return ReasonNotService
	}
	if !hasLoginShell(passwdPath, LoginUser) {
		return ReasonNoLoginShell
	}
	return ReasonNone
}

func dbusSSHIsActive(ctx context.Context) (bool, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return false, fmt.Errorf("connect system bus: %w", err)
	}
	defer conn.Close()
	mgr := conn.Object("org.freedesktop.systemd1", dbus.ObjectPath("/org/freedesktop/systemd1"))
	var unitPath dbus.ObjectPath
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.GetUnit", 0, sshUnitName).Store(&unitPath); err != nil {
		var dbusErr dbus.Error
		if errors.As(err, &dbusErr) && dbusErr.Name == "org.freedesktop.systemd1.NoSuchUnit" {
			return false, nil
		}
		return false, fmt.Errorf("systemd1 GetUnit %s: %w", sshUnitName, err)
	}
	unit := conn.Object("org.freedesktop.systemd1", unitPath)
	var prop dbus.Variant
	if err := unit.CallWithContext(ctx, "org.freedesktop.DBus.Properties.Get", 0, "org.freedesktop.systemd1.Unit", "ActiveState").Store(&prop); err != nil {
		return false, fmt.Errorf("systemd1 ActiveState %s: %w", sshUnitName, err)
	}
	state, _ := prop.Value().(string)
	return state == "active", nil
}

func dbusSSHSetEnabled(ctx context.Context, enabled bool) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer conn.Close()
	mgr := conn.Object("org.freedesktop.systemd1", dbus.ObjectPath("/org/freedesktop/systemd1"))
	if enabled {
		if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.EnableUnitFiles", 0, []string{sshUnitName}, false, true).Err; err != nil {
			return fmt.Errorf("systemd1 EnableUnitFiles %s: %w", sshUnitName, err)
		}
		if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.StartUnit", 0, sshUnitName, "replace").Err; err != nil {
			return fmt.Errorf("systemd1 StartUnit %s: %w", sshUnitName, err)
		}
		return nil
	}
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.StopUnit", 0, sshUnitName, "replace").Err; err != nil {
		return fmt.Errorf("systemd1 StopUnit %s: %w", sshUnitName, err)
	}
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.DisableUnitFiles", 0, []string{sshUnitName}, false).Err; err != nil {
		return fmt.Errorf("systemd1 DisableUnitFiles %s: %w", sshUnitName, err)
	}
	return nil
}

// hasLoginShell reports whether username's shell in the passwd file at path
// lets a login through. nologin and false do not; an empty field means
// /bin/sh.
func hasLoginShell(path, username string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for line := range strings.SplitSeq(string(data), "\n") {
		fields := strings.Split(line, ":")
		if len(fields) != 7 || fields[0] != username {
			continue
		}
		switch filepath.Base(fields[6]) {
		case "nologin", "false":
			return false
		default:
			return true
		}
	}
	return false
}
