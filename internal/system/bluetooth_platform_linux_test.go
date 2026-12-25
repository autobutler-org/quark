//go:build linux

package system

import (
	"testing"
	"time"
)

// TestBluezAgent_MapsDevicePathsAndRejects checks the D-Bus side of the
// agent: device paths resolve to the pinned address, refusals are
// org.bluez.Error.Rejected, and PIN and passkey requests are never answered.
func TestBluezAgent_MapsDevicePathsAndRejects(t *testing.T) {
	if got := deviceAddress("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_01"); got != "AA:BB:CC:DD:EE:01" {
		t.Fatalf("deviceAddress = %q", got)
	}
	a := bluezAgent{agent: NewBluetoothAgent("AA:BB:CC:DD:EE:01", time.Now().Add(time.Minute), time.Now)}
	if err := a.RequestConfirmation("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_01", 123456); err != nil {
		t.Errorf("pinned confirmation = %v", err)
	}
	if err := a.RequestConfirmation("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_99", 123456); err == nil || err.Name != "org.bluez.Error.Rejected" {
		t.Errorf("other device = %v, want org.bluez.Error.Rejected", err)
	}
	if err := a.AuthorizeService("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_01", "00001124-0000-1000-8000-00805f9b34fb"); err == nil {
		t.Error("HID service authorized")
	}
	if _, err := a.RequestPinCode("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_01"); err == nil {
		t.Error("PIN request answered")
	}
	if _, err := a.RequestPasskey("/org/bluez/hci0/dev_AA_BB_CC_DD_EE_01"); err == nil {
		t.Error("passkey request answered")
	}
}
