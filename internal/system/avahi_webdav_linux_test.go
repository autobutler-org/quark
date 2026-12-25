//go:build linux

package system

import (
	"errors"
	"testing"

	"github.com/godbus/dbus/v5"
)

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
