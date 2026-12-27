//go:build linux

package system

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestHasLoginShell(t *testing.T) {
	path := filepath.Join(t.TempDir(), "passwd")
	content := "root:x:0:0:root:/root:/bin/bash\n" +
		"quark:x:999:999:Quark service account:/home/quark:/usr/sbin/nologin\n" +
		"shell:x:1000:1000::/home/shell:/bin/bash\n" +
		"stuck:x:1001:1001::/home/stuck:/bin/false\n" +
		"plain:x:1002:1002::/home/plain:\n"
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	for user, want := range map[string]bool{"quark": false, "shell": true, "stuck": false, "plain": true, "absent": false} {
		if got := hasLoginShell(path, user); got != want {
			t.Errorf("hasLoginShell(%s) = %v, want %v", user, got, want)
		}
	}
}

func TestIsAvahiCollision_DBusError(t *testing.T) {
	if DefaultAvahiWebDAVBus() == nil {
		t.Fatal("DefaultAvahiWebDAVBus() = nil on linux, want D-Bus implementation")
	}
	collision := dbus.Error{Name: avahiCollisionError}
	if !isAvahiCollision(collision) {
		t.Errorf("isAvahiCollision(%v) = false, want true", collision)
	}
	other := dbus.Error{Name: "org.freedesktop.Avahi.NotPermittedError"}
	if isAvahiCollision(other) {
		t.Errorf("isAvahiCollision(%v) = true, want false", other)
	}
	if isAvahiCollision(errors.New("plain error")) {
		t.Error("isAvahiCollision(plain error) = true, want false")
	}
}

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
