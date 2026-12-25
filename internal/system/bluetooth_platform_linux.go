//go:build linux

package system

import (
	"context"
	"errors"
	"fmt"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"
)

const (
	bluezService   = "org.bluez"
	bluezAdapter   = "org.bluez.Adapter1"
	bluezDevice    = "org.bluez.Device1"
	bluezAgentPath = dbus.ObjectPath("/org/autobutler/quark/bluetooth_agent")
)

// bluezBus talks to bluetoothd over the shared system bus connection. The
// connection stays open: BlueZ stops a discovery, and drops an agent, when
// the connection that started it closes.
type bluezBus struct{}

func defaultBluetoothBus() BluetoothBus { return bluezBus{} }

type bluezObjects = map[dbus.ObjectPath]map[string]map[string]dbus.Variant

func bluezManaged(ctx context.Context) (*dbus.Conn, bluezObjects, error) {
	conn, err := dbus.SystemBus()
	if err != nil {
		return nil, nil, fmt.Errorf("connect system bus: %w", err)
	}
	var objects bluezObjects
	if err := conn.Object(bluezService, "/").CallWithContext(ctx, "org.freedesktop.DBus.ObjectManager.GetManagedObjects", 0).Store(&objects); err != nil {
		return nil, nil, fmt.Errorf("bluez GetManagedObjects: %w", err)
	}
	return conn, objects, nil
}

// firstAdapter is the lowest-numbered adapter, such as /org/bluez/hci0.
func firstAdapter(objects bluezObjects) (dbus.ObjectPath, bool) {
	var paths []dbus.ObjectPath
	for p, ifaces := range objects {
		if _, ok := ifaces[bluezAdapter]; ok {
			paths = append(paths, p)
		}
	}
	slices.Sort(paths)
	if len(paths) == 0 {
		return "", false
	}
	return paths[0], true
}

// Unavailable: no system bus, no bluetoothd, or no adapter all read as
// no_adapter, without logging.
func (bluezBus) Unavailable(ctx context.Context) Reason {
	_, objects, err := bluezManaged(ctx)
	if err != nil {
		return ReasonNoAdapter
	}
	if _, ok := firstAdapter(objects); !ok {
		return ReasonNoAdapter
	}
	return ReasonNone
}

func variantAs[T any](props map[string]dbus.Variant, key string) T {
	v, _ := props[key].Value().(T)
	return v
}

func (bluezBus) Devices(ctx context.Context) ([]BluetoothDevice, error) {
	_, objects, err := bluezManaged(ctx)
	if err != nil {
		return nil, err
	}
	var devices []BluetoothDevice
	for _, ifaces := range objects {
		props, ok := ifaces[bluezDevice]
		if !ok {
			continue
		}
		d := BluetoothDevice{
			Address:   strings.ToUpper(variantAs[string](props, "Address")),
			Name:      variantAs[string](props, "Alias"),
			Paired:    variantAs[bool](props, "Paired"),
			Connected: variantAs[bool](props, "Connected"),
			Trusted:   variantAs[bool](props, "Trusted"),
		}
		for _, u := range variantAs[[]string](props, "UUIDs") {
			d.UUIDs = append(d.UUIDs, strings.ToLower(u))
		}
		if battery, ok := ifaces["org.bluez.Battery1"]; ok {
			if pct, ok := battery["Percentage"].Value().(byte); ok {
				n := int(pct)
				d.Battery = &n
			}
		}
		devices = append(devices, d)
	}
	slices.SortFunc(devices, func(a, b BluetoothDevice) int { return strings.Compare(a.Address, b.Address) })
	return devices, nil
}

// device finds the object for address and the adapter it belongs to.
func device(ctx context.Context, address string) (*dbus.Conn, dbus.ObjectPath, dbus.ObjectPath, error) {
	conn, objects, err := bluezManaged(ctx)
	if err != nil {
		return nil, "", "", err
	}
	for p, ifaces := range objects {
		if props, ok := ifaces[bluezDevice]; ok && strings.EqualFold(variantAs[string](props, "Address"), address) {
			return conn, p, variantAs[dbus.ObjectPath](props, "Adapter"), nil
		}
	}
	return nil, "", "", fmt.Errorf("bluez: no device %s", address)
}

func adapter(ctx context.Context) (dbus.BusObject, error) {
	conn, objects, err := bluezManaged(ctx)
	if err != nil {
		return nil, err
	}
	p, ok := firstAdapter(objects)
	if !ok {
		return nil, errors.New("bluez: no adapter")
	}
	return conn.Object(bluezService, p), nil
}

func (bluezBus) StartDiscovery(ctx context.Context, uuids []string) error {
	a, err := adapter(ctx)
	if err != nil {
		return err
	}
	filter := map[string]dbus.Variant{"UUIDs": dbus.MakeVariant(uuids), "Transport": dbus.MakeVariant("bredr")}
	if err := a.CallWithContext(ctx, bluezAdapter+".SetDiscoveryFilter", 0, filter).Err; err != nil {
		return fmt.Errorf("bluez SetDiscoveryFilter: %w", err)
	}
	if err := a.CallWithContext(ctx, bluezAdapter+".StartDiscovery", 0).Err; err != nil {
		return fmt.Errorf("bluez StartDiscovery: %w", err)
	}
	return nil
}

func (bluezBus) StopDiscovery(ctx context.Context) error {
	a, err := adapter(ctx)
	if err != nil {
		return err
	}
	if err := a.CallWithContext(ctx, bluezAdapter+".StopDiscovery", 0).Err; err != nil {
		return fmt.Errorf("bluez StopDiscovery: %w", err)
	}
	return nil
}

func deviceCall(ctx context.Context, address, method string, args ...any) error {
	conn, p, _, err := device(ctx, address)
	if err != nil {
		return err
	}
	if err := conn.Object(bluezService, p).CallWithContext(ctx, method, 0, args...).Err; err != nil {
		return fmt.Errorf("bluez %s %s: %w", path.Ext(method)[1:], address, err)
	}
	return nil
}

func (bluezBus) Pair(ctx context.Context, address string) error {
	err := deviceCall(ctx, address, bluezDevice+".Pair")
	var dbusErr dbus.Error
	if errors.As(err, &dbusErr) && dbusErr.Name == "org.bluez.Error.AlreadyExists" {
		return nil
	}
	return err
}

func (bluezBus) Trust(ctx context.Context, address string) error {
	return deviceCall(ctx, address, "org.freedesktop.DBus.Properties.Set", bluezDevice, "Trusted", dbus.MakeVariant(true))
}

func (bluezBus) ConnectProfile(ctx context.Context, address, uuid string) error {
	return deviceCall(ctx, address, bluezDevice+".ConnectProfile", uuid)
}

func (bluezBus) Disconnect(ctx context.Context, address string) error {
	return deviceCall(ctx, address, bluezDevice+".Disconnect")
}

func (bluezBus) Remove(ctx context.Context, address string) error {
	conn, p, adapterPath, err := device(ctx, address)
	if err != nil {
		return err
	}
	if err := conn.Object(bluezService, adapterPath).CallWithContext(ctx, bluezAdapter+".RemoveDevice", 0, p).Err; err != nil {
		return fmt.Errorf("bluez RemoveDevice %s: %w", address, err)
	}
	return nil
}

func (bluezBus) RegisterAgent(ctx context.Context, agent *BluetoothAgent) (func(), error) {
	conn, err := dbus.SystemBus()
	if err != nil {
		return nil, fmt.Errorf("connect system bus: %w", err)
	}
	if err := conn.Export(bluezAgent{agent: agent}, bluezAgentPath, "org.bluez.Agent1"); err != nil {
		return nil, fmt.Errorf("export agent: %w", err)
	}
	unexport := func() { _ = conn.Export(nil, bluezAgentPath, "org.bluez.Agent1") }
	manager := conn.Object(bluezService, "/org/bluez")
	if err := manager.CallWithContext(ctx, "org.bluez.AgentManager1.RegisterAgent", 0, bluezAgentPath, "NoInputNoOutput").Err; err != nil {
		unexport()
		return nil, fmt.Errorf("bluez RegisterAgent: %w", err)
	}
	unregister := func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = manager.CallWithContext(ctx, "org.bluez.AgentManager1.UnregisterAgent", 0, bluezAgentPath).Err
		unexport()
	}
	if err := manager.CallWithContext(ctx, "org.bluez.AgentManager1.RequestDefaultAgent", 0, bluezAgentPath).Err; err != nil {
		unregister()
		return nil, fmt.Errorf("bluez RequestDefaultAgent: %w", err)
	}
	return unregister, nil
}

// bluezAgent exports a BluetoothAgent as org.bluez.Agent1. Every exported
// method is an Agent1 method. A PIN or passkey is never entered or shown:
// a speaker pairs with Just Works or numeric comparison.
type bluezAgent struct {
	agent *BluetoothAgent
}

var errBluezRejected = dbus.NewError("org.bluez.Error.Rejected", nil)

// deviceAddress reads the address from a device path such as
// /org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF.
func deviceAddress(device dbus.ObjectPath) string {
	return strings.ReplaceAll(strings.TrimPrefix(path.Base(string(device)), "dev_"), "_", ":")
}

func rejectUnless(err error) *dbus.Error {
	if err != nil {
		return errBluezRejected
	}
	return nil
}

func (bluezAgent) Release() *dbus.Error { return nil }

func (bluezAgent) Cancel() *dbus.Error { return nil }

func (bluezAgent) RequestPinCode(dbus.ObjectPath) (string, *dbus.Error) {
	return "", errBluezRejected
}

func (bluezAgent) DisplayPinCode(dbus.ObjectPath, string) *dbus.Error { return errBluezRejected }

func (bluezAgent) RequestPasskey(dbus.ObjectPath) (uint32, *dbus.Error) {
	return 0, errBluezRejected
}

func (bluezAgent) DisplayPasskey(dbus.ObjectPath, uint32, uint16) *dbus.Error {
	return errBluezRejected
}

func (a bluezAgent) RequestConfirmation(device dbus.ObjectPath, _ uint32) *dbus.Error {
	return rejectUnless(a.agent.RequestConfirmation(deviceAddress(device)))
}

func (a bluezAgent) RequestAuthorization(device dbus.ObjectPath) *dbus.Error {
	return rejectUnless(a.agent.RequestAuthorization(deviceAddress(device)))
}

func (a bluezAgent) AuthorizeService(device dbus.ObjectPath, uuid string) *dbus.Error {
	return rejectUnless(a.agent.AuthorizeService(deviceAddress(device), uuid))
}
