//go:build linux

// cspell:words udisks nvme

package storageutil

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"

	"github.com/godbus/dbus/v5"
)

type dbusUDisksTransport struct{}

func newDefaultUDisksTransport() udisksTransport {
	return &dbusUDisksTransport{}
}

func (t *dbusUDisksTransport) connect() (*dbus.Conn, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return nil, wrapUDisksErr("connect system bus", err)
	}
	return conn, nil
}

func (t *dbusUDisksTransport) GetManagedObjects(ctx context.Context) (udisksObjectMap, error) {
	conn, err := t.connect()
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(udisksRootPath))
	var raw map[dbus.ObjectPath]map[string]map[string]dbus.Variant
	if err := obj.CallWithContext(ctx, udisksIfaceObjectManager+".GetManagedObjects", 0).Store(&raw); err != nil {
		return nil, wrapUDisksErr("GetManagedObjects", err)
	}
	return unwrapObjectMap(raw), nil
}

func (t *dbusUDisksTransport) MountFilesystem(ctx context.Context, objectPath string, options map[string]any) (string, error) {
	conn, err := t.connect()
	if err != nil {
		return "", err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(objectPath))
	var mountPath string
	if err := obj.CallWithContext(ctx, udisksIfaceFilesystem+".Mount", 0, toVariantMap(options)).Store(&mountPath); err != nil {
		return "", wrapUDisksErr("Filesystem.Mount", err)
	}
	return mountPath, nil
}

func (t *dbusUDisksTransport) UnmountFilesystem(ctx context.Context, objectPath string, options map[string]any) error {
	conn, err := t.connect()
	if err != nil {
		return err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(objectPath))
	if err := obj.CallWithContext(ctx, udisksIfaceFilesystem+".Unmount", 0, toVariantMap(options)).Err; err != nil {
		return wrapUDisksErr("Filesystem.Unmount", err)
	}
	return nil
}

func (t *dbusUDisksTransport) ATASmartUpdate(ctx context.Context, drivePath string, options map[string]any) error {
	conn, err := t.connect()
	if err != nil {
		return err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(drivePath))
	if err := obj.CallWithContext(ctx, udisksIfaceDriveATA+".SmartUpdate", 0, toVariantMap(options)).Err; err != nil {
		return wrapUDisksErr("Drive.Ata.SmartUpdate", err)
	}
	return nil
}

type dbusATAAttribute struct {
	ID         byte
	Name       string
	Flags      uint16
	Value      int32
	Worst      int32
	Threshold  int32
	Pretty     int64
	PrettyUnit int32
	Expansion  map[string]dbus.Variant
}

func (t *dbusUDisksTransport) ATASmartGetAttributes(ctx context.Context, drivePath string, options map[string]any) ([]udisksATAAttribute, error) {
	conn, err := t.connect()
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(drivePath))
	var raw []dbusATAAttribute
	if err := obj.CallWithContext(ctx, udisksIfaceDriveATA+".SmartGetAttributes", 0, toVariantMap(options)).Store(&raw); err != nil {
		return nil, wrapUDisksErr("Drive.Ata.SmartGetAttributes", err)
	}
	attrs := make([]udisksATAAttribute, len(raw))
	for i, a := range raw {
		attrs[i] = udisksATAAttribute{
			ID:         a.ID,
			Name:       a.Name,
			Flags:      a.Flags,
			Value:      a.Value,
			Worst:      a.Worst,
			Threshold:  a.Threshold,
			Pretty:     a.Pretty,
			PrettyUnit: a.PrettyUnit,
		}
	}
	return attrs, nil
}

func (t *dbusUDisksTransport) NVMeSmartUpdate(ctx context.Context, drivePath string, options map[string]any) error {
	conn, err := t.connect()
	if err != nil {
		return err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(drivePath))
	if err := obj.CallWithContext(ctx, udisksIfaceNVMeController+".SmartUpdate", 0, toVariantMap(options)).Err; err != nil {
		return wrapUDisksErr("NVMe.Controller.SmartUpdate", err)
	}
	return nil
}

func (t *dbusUDisksTransport) NVMeSmartGetAttributes(ctx context.Context, drivePath string, options map[string]any) (map[string]any, error) {
	conn, err := t.connect()
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	obj := conn.Object(udisksBusName, dbus.ObjectPath(drivePath))
	var raw map[string]dbus.Variant
	if err := obj.CallWithContext(ctx, udisksIfaceNVMeController+".SmartGetAttributes", 0, toVariantMap(options)).Store(&raw); err != nil {
		return nil, wrapUDisksErr("NVMe.Controller.SmartGetAttributes", err)
	}
	return unwrapVariantMap(raw), nil
}

func (t *dbusUDisksTransport) WatchSignals(ctx context.Context) (<-chan udisksSignal, error) {
	conn, err := t.connect()
	if err != nil {
		return nil, err
	}

	// Verify udisks2 is reachable before keeping a watch connection open.
	obj := conn.Object(udisksBusName, dbus.ObjectPath(udisksRootPath))
	if err := obj.CallWithContext(ctx, "org.freedesktop.DBus.Peer.Ping", 0).Err; err != nil {
		conn.Close()
		return nil, wrapUDisksErr("Peer.Ping", err)
	}

	matchRules := [][]dbus.MatchOption{
		{
			dbus.WithMatchSender(udisksBusName),
			dbus.WithMatchObjectPath(dbus.ObjectPath(udisksRootPath)),
			dbus.WithMatchInterface(udisksIfaceObjectManager),
			dbus.WithMatchMember("InterfacesAdded"),
		},
		{
			dbus.WithMatchSender(udisksBusName),
			dbus.WithMatchObjectPath(dbus.ObjectPath(udisksRootPath)),
			dbus.WithMatchInterface(udisksIfaceObjectManager),
			dbus.WithMatchMember("InterfacesRemoved"),
		},
		{
			dbus.WithMatchSender(udisksBusName),
			dbus.WithMatchPathNamespace(dbus.ObjectPath("/org/freedesktop/UDisks2/block_devices")),
			dbus.WithMatchInterface(udisksIfaceProperties),
			dbus.WithMatchMember("PropertiesChanged"),
			dbus.WithMatchArg(0, udisksIfaceFilesystem),
		},
	}
	for _, opts := range matchRules {
		if err := conn.AddMatchSignal(opts...); err != nil {
			conn.Close()
			return nil, wrapUDisksErr("AddMatchSignal", err)
		}
	}

	rawCh := make(chan *dbus.Signal, 32)
	conn.Signal(rawCh)

	out := make(chan udisksSignal, 32)
	go func() {
		defer close(out)
		defer conn.Close()
		defer conn.RemoveSignal(rawCh)

		for {
			select {
			case <-ctx.Done():
				return
			case sig, ok := <-rawCh:
				if !ok {
					return
				}
				decoded, ok := decodeDBusSignal(sig)
				if !ok {
					continue
				}
				select {
				case out <- decoded:
				case <-ctx.Done():
					return
				}
			}
		}
	}()
	return out, nil
}

func decodeDBusSignal(sig *dbus.Signal) (udisksSignal, bool) {
	if sig == nil {
		return udisksSignal{}, false
	}
	switch sig.Name {
	case udisksSignalInterfacesAdded:
		if len(sig.Body) < 2 {
			return udisksSignal{}, false
		}
		path, ok := sig.Body[0].(dbus.ObjectPath)
		if !ok {
			return udisksSignal{}, false
		}
		ifaceMap, ok := sig.Body[1].(map[string]map[string]dbus.Variant)
		if !ok {
			return udisksSignal{}, false
		}
		interfaces := make([]string, 0, len(ifaceMap))
		for name := range ifaceMap {
			interfaces = append(interfaces, name)
		}
		return udisksSignal{
			Name:       sig.Name,
			ObjectPath: string(path),
			Interfaces: interfaces,
		}, true

	case udisksSignalInterfacesRemoved:
		if len(sig.Body) < 2 {
			return udisksSignal{}, false
		}
		path, ok := sig.Body[0].(dbus.ObjectPath)
		if !ok {
			return udisksSignal{}, false
		}
		interfaces, ok := sig.Body[1].([]string)
		if !ok {
			return udisksSignal{}, false
		}
		return udisksSignal{
			Name:       sig.Name,
			ObjectPath: string(path),
			Interfaces: interfaces,
		}, true

	case udisksSignalPropertiesChanged:
		if len(sig.Body) < 2 {
			return udisksSignal{}, false
		}
		iface, ok := sig.Body[0].(string)
		if !ok {
			return udisksSignal{}, false
		}
		changed, ok := sig.Body[1].(map[string]dbus.Variant)
		if !ok {
			return udisksSignal{}, false
		}
		props := make([]string, 0, len(changed))
		for prop := range changed {
			props = append(props, prop)
		}
		return udisksSignal{
			Name:         sig.Name,
			ObjectPath:   string(sig.Path),
			Interfaces:   []string{iface},
			ChangedProps: props,
		}, true
	}
	return udisksSignal{}, false
}

func unwrapObjectMap(raw map[dbus.ObjectPath]map[string]map[string]dbus.Variant) udisksObjectMap {
	out := make(udisksObjectMap, len(raw))
	for objPath, interfaces := range raw {
		ifaceOut := make(map[string]map[string]any, len(interfaces))
		for ifaceName, props := range interfaces {
			ifaceOut[ifaceName] = unwrapVariantMap(props)
		}
		out[string(objPath)] = ifaceOut
	}
	return out
}

func unwrapVariantMap(raw map[string]dbus.Variant) map[string]any {
	out := make(map[string]any, len(raw))
	for k, v := range raw {
		out[k] = unwrapVariantValue(v.Value())
	}
	return out
}

func unwrapVariantValue(v any) any {
	switch x := v.(type) {
	case dbus.ObjectPath:
		return string(x)
	case []dbus.ObjectPath:
		s := make([]string, len(x))
		for i, p := range x {
			s[i] = string(p)
		}
		return s
	default:
		return v
	}
}

func toVariantMap(m map[string]any) map[string]dbus.Variant {
	out := make(map[string]dbus.Variant, len(m))
	for k, v := range m {
		out[k] = dbus.MakeVariant(v)
	}
	return out
}

func wrapUDisksErr(op string, err error) error {
	if isDBusUnavailableError(err) {
		return fmt.Errorf("%s: %w: %w", op, ErrUDisksUnavailable, err)
	}
	return fmt.Errorf("udisks2 %s: %w", op, err)
}

func isDBusUnavailableError(err error) bool {
	if errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
		return true
	}
	var dbusErr dbus.Error
	if errors.As(err, &dbusErr) {
		switch dbusErr.Name {
		case "org.freedesktop.DBus.Error.ServiceUnknown",
			"org.freedesktop.DBus.Error.NameHasNoOwner",
			"org.freedesktop.DBus.Error.FileNotFound",
			"org.freedesktop.DBus.Error.NoServer",
			"org.freedesktop.DBus.Error.Spawn.ExecFailed",
			"org.freedesktop.DBus.Error.Spawn.ServiceNotFound":
			return true
		}
	}
	return false
}
