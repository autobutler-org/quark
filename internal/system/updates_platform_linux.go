//go:build linux

// cspell:ignore dbus

package system

import (
	"context"
	"fmt"
	"os"

	"github.com/godbus/dbus/v5"
)

// otaUnavailableReason checks that Quark is running under systemd and that
// quark-ota-update.service is installed on this host.
func otaUnavailableReason(ctx context.Context) Reason {
	if os.Getenv("INVOCATION_ID") == "" {
		return ReasonNotService
	}
	st, err := dbusOTAUnitStatus(ctx)
	if err != nil || !st.Loaded {
		return ReasonOTANotConfigured
	}
	return ReasonNone
}

func dbusOTAUnitStatus(ctx context.Context) (OTAUnitStatus, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return OTAUnitStatus{}, fmt.Errorf("connect system bus: %w", err)
	}
	defer func() { _ = conn.Close() }()

	mgr := conn.Object("org.freedesktop.systemd1", dbus.ObjectPath("/org/freedesktop/systemd1"))
	var unitPath dbus.ObjectPath
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.LoadUnit", 0, OTAUnitName).Store(&unitPath); err != nil {
		return OTAUnitStatus{}, fmt.Errorf("systemd1 LoadUnit %s: %w", OTAUnitName, err)
	}

	unit := conn.Object("org.freedesktop.systemd1", unitPath)
	loadState, err := readDBusStringProp(ctx, unit, "org.freedesktop.systemd1.Unit", "LoadState")
	if err != nil {
		return OTAUnitStatus{}, fmt.Errorf("systemd1 LoadState %s: %w", OTAUnitName, err)
	}
	if loadState != "loaded" {
		return OTAUnitStatus{Loaded: false}, nil
	}

	activeState, err := readDBusStringProp(ctx, unit, "org.freedesktop.systemd1.Unit", "ActiveState")
	if err != nil {
		return OTAUnitStatus{}, fmt.Errorf("systemd1 ActiveState %s: %w", OTAUnitName, err)
	}
	result, err := readDBusStringProp(ctx, unit, "org.freedesktop.systemd1.Service", "Result")
	if err != nil {
		return OTAUnitStatus{}, fmt.Errorf("systemd1 Result %s: %w", OTAUnitName, err)
	}

	pendingJob := unitHasPendingJob(ctx, unit)

	return OTAUnitStatus{
		Loaded:      true,
		Active:      pendingJob || activeState == "activating" || activeState == "active" || activeState == "reloading",
		ActiveState: activeState,
		Result:      result,
	}, nil
}

func unitHasPendingJob(ctx context.Context, obj dbus.BusObject) bool {
	var v dbus.Variant
	if err := obj.CallWithContext(ctx, "org.freedesktop.DBus.Properties.Get", 0, "org.freedesktop.systemd1.Unit", "Job").Store(&v); err != nil {
		return false
	}
	tuple, ok := v.Value().([]any)
	if !ok || len(tuple) < 1 {
		return false
	}
	id, ok := tuple[0].(uint32)
	return ok && id != 0
}

func readDBusStringProp(ctx context.Context, obj dbus.BusObject, iface, prop string) (string, error) {
	var v dbus.Variant
	if err := obj.CallWithContext(ctx, "org.freedesktop.DBus.Properties.Get", 0, iface, prop).Store(&v); err != nil {
		return "", err
	}
	s, _ := v.Value().(string)
	return s, nil
}

func dbusOTAStartUnit(ctx context.Context) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer func() { _ = conn.Close() }()

	mgr := conn.Object("org.freedesktop.systemd1", dbus.ObjectPath("/org/freedesktop/systemd1"))
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.StartUnit", 0, OTAUnitName, "replace").Err; err != nil {
		return fmt.Errorf("systemd1 StartUnit %s: %w", OTAUnitName, err)
	}
	return nil
}

func dbusOTAStopUnit(ctx context.Context) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer func() { _ = conn.Close() }()

	mgr := conn.Object("org.freedesktop.systemd1", dbus.ObjectPath("/org/freedesktop/systemd1"))
	if err := mgr.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.StopUnit", 0, OTAUnitName, "replace").Err; err != nil {
		return fmt.Errorf("systemd1 StopUnit %s: %w", OTAUnitName, err)
	}
	return nil
}

// dbusRebootDevice asks logind to reboot. It is not interactive, so polkit
// answers from its rules (nix/modules/ota.nix) or refuses.
func dbusRebootDevice(ctx context.Context) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer func() { _ = conn.Close() }()

	const interactive = false
	mgr := conn.Object("org.freedesktop.login1", dbus.ObjectPath("/org/freedesktop/login1"))
	if err := mgr.CallWithContext(ctx, "org.freedesktop.login1.Manager.Reboot", 0, interactive).Err; err != nil {
		return fmt.Errorf("login1 Reboot: %w", err)
	}
	return nil
}
