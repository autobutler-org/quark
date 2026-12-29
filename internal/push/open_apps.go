package push

import "sync"

// OpenApps knows which registered devices have the app open, from their live
// /api/v1/events sockets (#5901). A Mac keeps the app running behind other
// windows, where it shows its own alert for a message, so a wake would show a
// second one.
//
// Only a Mac is spared the wake. iOS suspends an app without closing its
// socket, so an iPhone's says nothing about whether it can show an alert.
//
// The counts are this instance's own: with several on one database, a Mac
// connected to another one gets both alerts.
type OpenApps struct {
	mu      sync.Mutex
	sockets map[openApp]int
}

type openApp struct {
	userID   int64
	deviceID string
}

// NewOpenApps returns an empty OpenApps.
func NewOpenApps() *OpenApps {
	return &OpenApps{sockets: map[openApp]int{}}
}

// Connect counts one live socket of userID's device deviceID, and returns the
// function that counts it closed. A nil OpenApps, or a socket that names no
// account or device, counts nothing.
func (o *OpenApps) Connect(userID int64, deviceID string) (release func()) {
	if o == nil || userID == 0 {
		return func() {}
	}
	deviceID, err := validateDeviceID(deviceID)
	if err != nil {
		return func() {}
	}
	key := openApp{userID: userID, deviceID: deviceID}
	o.mu.Lock()
	o.sockets[key]++
	o.mu.Unlock()
	return sync.OnceFunc(func() {
		o.mu.Lock()
		defer o.mu.Unlock()
		if o.sockets[key]--; o.sockets[key] == 0 {
			delete(o.sockets, key)
		}
	})
}

// Has reports whether userID's device deviceID has a live socket.
func (o *OpenApps) Has(userID int64, deviceID string) bool {
	if o == nil {
		return false
	}
	o.mu.Lock()
	defer o.mu.Unlock()
	return o.sockets[openApp{userID: userID, deviceID: deviceID}] > 0
}
