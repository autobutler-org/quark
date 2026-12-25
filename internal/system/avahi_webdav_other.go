//go:build !linux

package system

// defaultAvahiWebDAVBus: only Linux hosts run avahi-daemon over D-Bus.
func defaultAvahiWebDAVBus() AvahiWebDAVBus {
	return nil
}

func isPlatformAvahiCollision(error) bool {
	return false
}
