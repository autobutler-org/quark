package system

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"golang.org/x/time/rate"
)

// Bluetooth speaker management for NixOS display kiosks (#5465, design in
// docs/design/frame-bluetooth-audio.md). The kiosk is silent at rest: an admin
// opens a 30-second scan for A2DP speakers and a 60-second outbound pairing
// window for one chosen address, during which an in-process org.bluez.Agent1
// accepts that address alone.

const (
	// A2DPSinkUUID is the Bluetooth audio speaker profile, the only one Quark
	// scans for and connects.
	A2DPSinkUUID = "0000110b-0000-1000-8000-00805f9b34fb"

	// DefaultBluetoothScanDuration is how long a scan runs before it stops on its own.
	DefaultBluetoothScanDuration = 30 * time.Second
	// DefaultBluetoothPairWindow is how long a pairing window stays open.
	DefaultBluetoothPairWindow = 60 * time.Second

	// BluetoothRate and BluetoothBurst bound each admin's scans, pairings and
	// speaker changes, so nobody can keep the radio busy.
	BluetoothRate  = rate.Limit(1.0 / 6)
	BluetoothBurst = 10

	// ReasonNoAdapter means the host has no Bluetooth adapter, or BlueZ is
	// not reachable on the system bus (a container, an ODROID with no dongle).
	ReasonNoAdapter Reason = "no_adapter"
)

// allowedServices are the profiles the agent authorizes: A2DP sink and the
// AVRCP media-control roles. HID (0x1124, 0x1812), HFP/HSP (0x111e, 0x1108,
// 0x111f, 0x1112) and everything else are refused.
var allowedServices = []string{
	A2DPSinkUUID,
	"0000110c-0000-1000-8000-00805f9b34fb",
	"0000110e-0000-1000-8000-00805f9b34fb",
	"0000110f-0000-1000-8000-00805f9b34fb",
}

// hidServices mark a device that can act as a keyboard or mouse. A device
// advertising one is never offered, even if it also claims to be a speaker.
var hidServices = []string{
	"00001124-0000-1000-8000-00805f9b34fb",
	"00001812-0000-1000-8000-00805f9b34fb",
}

var addressPattern = regexp.MustCompile(`^[0-9A-F]{2}(:[0-9A-F]{2}){5}$`)

var (
	// ErrBluetoothUnavailable is returned by every change while Bluetooth
	// cannot be managed; GET /system/bluetooth says why.
	ErrBluetoothUnavailable error = serverutil.NewHttpError(http.StatusConflict, "Bluetooth can't be managed on this Quark")
	// ErrBluetoothBadAddress is an address that is not a BD_ADDR.
	ErrBluetoothBadAddress error = serverutil.NewHttpError(http.StatusBadRequest, "that is not a Bluetooth address")
	// ErrBluetoothNotFound is an address no known speaker has.
	ErrBluetoothNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no speaker has that address")
	// ErrBluetoothBusy is a pairing request while another window is open.
	ErrBluetoothBusy error = serverutil.NewHttpError(http.StatusConflict, "another speaker is pairing")
	// ErrBluetoothNotPaired is a connect to a speaker that was never paired.
	ErrBluetoothNotPaired error = serverutil.NewHttpError(http.StatusConflict, "pair that speaker first")
	// ErrBluetoothNoSpeaker is a chime with no speaker connected.
	ErrBluetoothNoSpeaker error = serverutil.NewHttpError(http.StatusConflict, "no speaker is connected")
	// ErrBluetoothFailed is BlueZ refusing a pair, connect or disconnect. The
	// BlueZ error goes to the log, never to the client.
	ErrBluetoothFailed error = serverutil.NewHttpError(http.StatusConflict, "the speaker did not respond; turn it on, put it in pairing mode and try again")
	// ErrBluetoothTooMany is an admin over BluetoothRate.
	ErrBluetoothTooMany error = serverutil.NewHttpError(http.StatusTooManyRequests, "too many Bluetooth requests; wait a moment")
	// ErrAgentRejected is the agent refusing a request; on D-Bus it is
	// org.bluez.Error.Rejected.
	ErrAgentRejected = errors.New("rejected")
)

// BluetoothDevice is one device BlueZ knows about.
type BluetoothDevice struct {
	// Address is the BD_ADDR, upper case, as AA:BB:CC:DD:EE:FF.
	Address   string `json:"address"`
	Name      string `json:"name"`
	Paired    bool   `json:"paired"`
	Connected bool   `json:"connected"`
	Trusted   bool   `json:"trusted"`
	// Battery is the org.bluez.Battery1 percentage, when the speaker reports one.
	Battery *int `json:"battery,omitempty"`
	// UUIDs are the profiles the device advertises.
	UUIDs []string `json:"-"`
}

// isSpeaker reports whether d is an A2DP speaker that cannot act as a keyboard.
func (d BluetoothDevice) isSpeaker() bool {
	return slices.Contains(d.UUIDs, A2DPSinkUUID) && !slices.ContainsFunc(d.UUIDs, func(u string) bool {
		return slices.Contains(hidServices, u)
	})
}

// BluetoothBus is everything speaker management touches in BlueZ, so tests
// can swap it.
type BluetoothBus interface {
	// Unavailable reports why Bluetooth cannot be managed, or ReasonNone.
	Unavailable(ctx context.Context) Reason
	Devices(ctx context.Context) ([]BluetoothDevice, error)
	// StartDiscovery scans for devices advertising one of uuids.
	StartDiscovery(ctx context.Context, uuids []string) error
	StopDiscovery(ctx context.Context) error
	// RegisterAgent registers agent as the default pairing agent and returns
	// the function that unregisters it.
	RegisterAgent(ctx context.Context, agent *BluetoothAgent) (func(), error)
	Pair(ctx context.Context, address string) error
	Trust(ctx context.Context, address string) error
	ConnectProfile(ctx context.Context, address, uuid string) error
	Disconnect(ctx context.Context, address string) error
	Remove(ctx context.Context, address string) error
}

// DefaultBluetoothBus is the host's BlueZ.
func DefaultBluetoothBus() BluetoothBus { return defaultBluetoothBus() }

// UnavailableBluetoothBus is a bus that cannot be managed for reason, used on
// non-Linux hosts, in multi-instance mode (#2969) and on a shared host (#5458).
func UnavailableBluetoothBus(reason Reason) BluetoothBus { return unavailableBluetoothBus{reason} }

type unavailableBluetoothBus struct{ reason Reason }

func (b unavailableBluetoothBus) Unavailable(context.Context) Reason { return b.reason }
func (unavailableBluetoothBus) Devices(context.Context) ([]BluetoothDevice, error) {
	return nil, ErrBluetoothUnavailable
}
func (unavailableBluetoothBus) StartDiscovery(context.Context, []string) error {
	return ErrBluetoothUnavailable
}
func (unavailableBluetoothBus) StopDiscovery(context.Context) error { return ErrBluetoothUnavailable }
func (unavailableBluetoothBus) RegisterAgent(context.Context, *BluetoothAgent) (func(), error) {
	return nil, ErrBluetoothUnavailable
}
func (unavailableBluetoothBus) Pair(context.Context, string) error  { return ErrBluetoothUnavailable }
func (unavailableBluetoothBus) Trust(context.Context, string) error { return ErrBluetoothUnavailable }
func (unavailableBluetoothBus) ConnectProfile(context.Context, string, string) error {
	return ErrBluetoothUnavailable
}
func (unavailableBluetoothBus) Disconnect(context.Context, string) error {
	return ErrBluetoothUnavailable
}
func (unavailableBluetoothBus) Remove(context.Context, string) error { return ErrBluetoothUnavailable }

// BluetoothAgent decides every pairing callback during one window. It
// accepts only the address it is pinned to, only until the window ends or it
// is closed, and only the speaker profiles. It needs no D-Bus, so the
// security rules are tested on their own.
type BluetoothAgent struct {
	mu      sync.Mutex
	address string
	until   time.Time
	now     func() time.Time
	closed  bool
}

// NewBluetoothAgent pins an agent to address until until, reading the time from now.
func NewBluetoothAgent(address string, until time.Time, now func() time.Time) *BluetoothAgent {
	return &BluetoothAgent{address: address, until: until, now: now}
}

func (a *BluetoothAgent) allows(address string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return !a.closed && address == a.address && a.now().Before(a.until)
}

func (a *BluetoothAgent) decide(ok bool) error {
	if ok {
		return nil
	}
	return ErrAgentRejected
}

// RequestConfirmation answers a numeric-comparison or Just Works request.
func (a *BluetoothAgent) RequestConfirmation(address string) error {
	return a.decide(a.allows(address))
}

// RequestAuthorization answers an incoming pairing request.
func (a *BluetoothAgent) RequestAuthorization(address string) error {
	return a.decide(a.allows(address))
}

// AuthorizeService answers a device asking to use the profile uuid.
func (a *BluetoothAgent) AuthorizeService(address, uuid string) error {
	return a.decide(a.allows(address) && slices.Contains(allowedServices, strings.ToLower(uuid)))
}

// Close ends the window early: every later request is refused.
func (a *BluetoothAgent) Close() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.closed = true
}

// BluetoothPairing is an open pairing window.
type BluetoothPairing struct {
	Address string    `json:"address"`
	EndsAt  time.Time `json:"endsAt"`
}

// BluetoothStatus is what GET /system/bluetooth reports.
type BluetoothStatus struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: unsupported_os,
	// no_adapter, multi_instance, or shared_host.
	Reason     string     `json:"reason,omitempty"`
	Scanning   bool       `json:"scanning"`
	ScanEndsAt *time.Time `json:"scanEndsAt,omitempty"`
	// Pairing is the open pairing window, or null.
	Pairing *BluetoothPairing `json:"pairing"`
	// Devices are the A2DP speakers BlueZ knows about, paired or found by a scan.
	Devices []BluetoothDevice `json:"devices"`
}

// BluetoothManager runs scans and pairing windows over a BluetoothBus.
type BluetoothManager struct {
	bus      BluetoothBus
	events   *eventbus.Bus
	scanFor  time.Duration
	pairFor  time.Duration
	mu       sync.Mutex
	scanEnds time.Time
	pairing  *BluetoothPairing
}

func (m *BluetoothManager) publish(kind eventbus.EventKind) {
	if m.events != nil {
		m.events.Publish(eventbus.Event{Kind: kind})
	}
}

func (m *BluetoothManager) available(ctx context.Context) error {
	if m.bus.Unavailable(ctx) != ReasonNone {
		return ErrBluetoothUnavailable
	}
	return nil
}

// Status reports the adapter, the scan, the pairing window and the speakers.
func (m *BluetoothManager) Status(ctx context.Context) (BluetoothStatus, error) {
	if reason := m.bus.Unavailable(ctx); reason != ReasonNone {
		return BluetoothStatus{Reason: string(reason), Devices: []BluetoothDevice{}}, nil
	}
	devices, err := m.bus.Devices(ctx)
	if err != nil {
		return BluetoothStatus{}, err
	}
	status := BluetoothStatus{Available: true, Devices: []BluetoothDevice{}}
	for _, d := range devices {
		if d.isSpeaker() {
			status.Devices = append(status.Devices, d)
		}
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.scanEnds.IsZero() {
		ends := m.scanEnds
		status.Scanning, status.ScanEndsAt = true, &ends
	}
	if m.pairing != nil {
		p := *m.pairing
		status.Pairing = &p
	}
	return status, nil
}

// Scan starts a scan for A2DP speakers that stops on its own. A scan already
// running keeps its end time.
func (m *BluetoothManager) Scan(ctx context.Context) error {
	if err := m.available(ctx); err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.scanEnds.IsZero() {
		return nil
	}
	if err := m.bus.StartDiscovery(ctx, []string{A2DPSinkUUID}); err != nil {
		slog.Warn("bluetooth: start discovery", "error", err)
		return ErrBluetoothFailed
	}
	m.scanEnds = time.Now().Add(m.scanFor)
	time.AfterFunc(m.scanFor, m.stopScan)
	m.publish(eventbus.EventBluetoothChanged)
	return nil
}

func (m *BluetoothManager) stopScan() {
	m.mu.Lock()
	m.scanEnds = time.Time{}
	m.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := m.bus.StopDiscovery(ctx); err != nil {
		slog.Warn("bluetooth: stop discovery", "error", err)
	}
	m.publish(eventbus.EventBluetoothChanged)
}

// find returns the device with address, which must be a valid BD_ADDR. With
// speaker set it must also be an A2DP speaker.
func (m *BluetoothManager) find(ctx context.Context, address string, speaker bool) (BluetoothDevice, error) {
	if err := m.available(ctx); err != nil {
		return BluetoothDevice{}, err
	}
	address = strings.ToUpper(address)
	if !addressPattern.MatchString(address) {
		return BluetoothDevice{}, ErrBluetoothBadAddress
	}
	devices, err := m.bus.Devices(ctx)
	if err != nil {
		return BluetoothDevice{}, err
	}
	i := slices.IndexFunc(devices, func(d BluetoothDevice) bool { return d.Address == address })
	if i < 0 || (speaker && !devices[i].isSpeaker()) {
		return BluetoothDevice{}, ErrBluetoothNotFound
	}
	return devices[i], nil
}

// Pair opens the pairing window for one speaker: it registers an agent pinned
// to its address, then pairs, trusts and connects A2DP. A speaker that fails
// to pair is removed, so no half-made bond stays behind.
func (m *BluetoothManager) Pair(ctx context.Context, address string) error {
	dev, err := m.find(ctx, address, true)
	if err != nil {
		return err
	}
	m.mu.Lock()
	if m.pairing != nil {
		m.mu.Unlock()
		return ErrBluetoothBusy
	}
	ends := time.Now().Add(m.pairFor)
	m.pairing = &BluetoothPairing{Address: dev.Address, EndsAt: ends}
	m.mu.Unlock()
	m.publish(eventbus.EventBluetoothChanged)

	agent := NewBluetoothAgent(dev.Address, ends, time.Now)
	defer func() {
		agent.Close()
		m.mu.Lock()
		m.pairing = nil
		m.mu.Unlock()
		m.publish(eventbus.EventBluetoothChanged)
	}()

	windowCtx, cancel := context.WithDeadline(ctx, ends)
	defer cancel()
	unregister, err := m.bus.RegisterAgent(windowCtx, agent)
	if err != nil {
		slog.Warn("bluetooth: register agent", "error", err)
		return ErrBluetoothFailed
	}
	err = m.pairSteps(windowCtx, dev.Address)
	unregister()
	if err == nil {
		return nil
	}
	slog.Warn("bluetooth: pair", "address", dev.Address, "error", err)
	if !dev.Paired {
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if err := m.bus.Remove(cleanup, dev.Address); err != nil {
			slog.Warn("bluetooth: remove after failed pair", "address", dev.Address, "error", err)
		}
	}
	return ErrBluetoothFailed
}

func (m *BluetoothManager) pairSteps(ctx context.Context, address string) error {
	if err := m.bus.Pair(ctx, address); err != nil {
		return err
	}
	if err := m.bus.Trust(ctx, address); err != nil {
		return err
	}
	return m.bus.ConnectProfile(ctx, address, A2DPSinkUUID)
}

// Connect connects A2DP to a paired speaker.
func (m *BluetoothManager) Connect(ctx context.Context, address string) error {
	dev, err := m.find(ctx, address, true)
	if err != nil {
		return err
	}
	if !dev.Paired {
		return ErrBluetoothNotPaired
	}
	return m.change("connect", dev.Address, m.bus.ConnectProfile(ctx, dev.Address, A2DPSinkUUID))
}

// Disconnect drops a speaker's connection and keeps its bond.
func (m *BluetoothManager) Disconnect(ctx context.Context, address string) error {
	dev, err := m.find(ctx, address, true)
	if err != nil {
		return err
	}
	return m.change("disconnect", dev.Address, m.bus.Disconnect(ctx, dev.Address))
}

// Forget removes a device and its link keys. Any known device can be
// forgotten, not only speakers.
func (m *BluetoothManager) Forget(ctx context.Context, address string) error {
	dev, err := m.find(ctx, address, false)
	if err != nil {
		return err
	}
	return m.change("forget", dev.Address, m.bus.Remove(ctx, dev.Address))
}

// change logs a failed speaker change, or publishes a successful one.
func (m *BluetoothManager) change(what, address string, err error) error {
	if err != nil {
		slog.Warn("bluetooth: "+what, "address", address, "error", err)
		return ErrBluetoothFailed
	}
	m.publish(eventbus.EventBluetoothChanged)
	return nil
}

// Chime asks the kiosk to play its test chime on the connected speaker.
func (m *BluetoothManager) Chime(ctx context.Context) error {
	if err := m.available(ctx); err != nil {
		return err
	}
	devices, err := m.bus.Devices(ctx)
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(devices, func(d BluetoothDevice) bool { return d.isSpeaker() && d.Connected }) {
		return ErrBluetoothNoSpeaker
	}
	m.publish(eventbus.EventBluetoothChime)
	return nil
}

// BluetoothDeps holds the dependencies of the Bluetooth router.
type BluetoothDeps struct {
	Bus      BluetoothBus
	EventBus *eventbus.Bus
	// Limiter is each admin's budget for scans, pairings and speaker changes,
	// normally built with BluetoothRate and BluetoothBurst.
	Limiter *ratelimitutil.Limiter
	// ScanDuration and PairWindow default to DefaultBluetoothScanDuration and
	// DefaultBluetoothPairWindow when zero.
	ScanDuration time.Duration
	PairWindow   time.Duration
}

// NewBluetoothRouter returns the Bluetooth speaker routes. Mount it behind
// middleware.RequireAdmin: pairing changes what the kiosk's radio accepts.
func NewBluetoothRouter(deps BluetoothDeps) serverutil.Router {
	m := &BluetoothManager{bus: deps.Bus, events: deps.EventBus, scanFor: deps.ScanDuration, pairFor: deps.PairWindow}
	if m.scanFor == 0 {
		m.scanFor = DefaultBluetoothScanDuration
	}
	if m.pairFor == 0 {
		m.pairFor = DefaultBluetoothPairWindow
	}
	return &bluetoothRouter{manager: m, limiter: deps.Limiter}
}

type bluetoothRouter struct {
	manager *BluetoothManager
	limiter *ratelimitutil.Limiter
}

type pairBluetoothBody struct {
	// Address is the speaker's BD_ADDR, from GET /system/bluetooth.
	Address string `json:"address" binding:"required"`
}

func (r *bluetoothRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/system/bluetooth", r.getStatus),
		serverutil.ApiRoute(http.MethodPost, "/system/bluetooth/scan", r.limited(r.manager.Scan)),
		serverutil.ApiRoute(http.MethodPost, "/system/bluetooth/pair", r.pair),
		serverutil.ApiRoute(http.MethodPost, "/system/bluetooth/chime", r.limited(r.manager.Chime)),
		serverutil.ApiRoute(http.MethodPost, "/system/bluetooth/devices/:address/connect", r.byAddress(r.manager.Connect)),
		serverutil.ApiRoute(http.MethodPost, "/system/bluetooth/devices/:address/disconnect", r.byAddress(r.manager.Disconnect)),
		serverutil.ApiRoute(http.MethodDelete, "/system/bluetooth/devices/:address", r.byAddress(r.manager.Forget)),
	}, bluetoothRouteOps)
}

func (r *bluetoothRouter) getStatus(c *gin.Context) *serverutil.Response {
	status, err := r.manager.Status(c.Request.Context())
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(status)
}

// allow spends one request from the caller's budget.
func (r *bluetoothRouter) allow(c *gin.Context) bool {
	username, _ := ctxutil.Get[string](c, "username")
	return r.limiter == nil || r.limiter.Allow("bluetooth\x00"+username)
}

func (r *bluetoothRouter) limited(action func(context.Context) error) func(*gin.Context) *serverutil.Response {
	return func(c *gin.Context) *serverutil.Response {
		if !r.allow(c) {
			return serverutil.ErrorResponse(ErrBluetoothTooMany)
		}
		if err := action(c.Request.Context()); err != nil {
			return serverutil.ErrorResponse(err)
		}
		return serverutil.Ok()
	}
}

func (r *bluetoothRouter) byAddress(action func(context.Context, string) error) func(*gin.Context) *serverutil.Response {
	return func(c *gin.Context) *serverutil.Response {
		address := c.Param("address")
		return r.limited(func(ctx context.Context) error { return action(ctx, address) })(c)
	}
}

func (r *bluetoothRouter) pair(c *gin.Context) *serverutil.Response {
	var body pairBluetoothBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.ErrorResponse(ErrBluetoothBadAddress)
	}
	return r.limited(func(ctx context.Context) error { return r.manager.Pair(ctx, body.Address) })(c)
}

var bluetoothRouteOps = map[string]serverutil.OperationSpec{
	"GET /system/bluetooth": {
		Summary:     "Get Bluetooth speaker status",
		Description: "Whether this Quark can manage Bluetooth speakers (and why not), the running scan, the open pairing window, and the A2DP speakers BlueZ knows. Devices that also advertise HID are never listed. Admin-only; display sessions are refused.",
		Tags:        []string{"bluetooth"},
		Response:    BluetoothStatus{},
		Errors:      []int{401, 403, 500},
	},
	"POST /system/bluetooth/scan": {
		Summary:     "Scan for Bluetooth speakers",
		Description: "Scans for 30 seconds for devices advertising the A2DP sink profile (0x110B) and stops on its own. A scan already running keeps its end time. Rate-limited. Admin-only.",
		Tags:        []string{"bluetooth"},
		Errors:      []int{401, 403, 409, 429, 500},
	},
	"POST /system/bluetooth/pair": {
		Summary:         "Pair a Bluetooth speaker",
		Description:     "Opens a 60-second outbound pairing window for one speaker found by a scan: an agent pinned to its address refuses every other device and every profile but A2DP and AVRCP, then the speaker is paired, trusted and connected. A speaker that fails to pair is removed. One window at a time. Rate-limited. Admin-only.",
		Tags:            []string{"bluetooth"},
		Request:         pairBluetoothBody{},
		RequestRequired: true,
		RequestDesc:     "The speaker to pair",
		Errors:          []int{400, 401, 403, 404, 409, 429, 500},
	},
	"POST /system/bluetooth/chime": {
		Summary:     "Play the test chime on the speaker",
		Description: "Publishes bluetooth_chime so the display kiosk plays a 1-second chime on the connected speaker. Rate-limited. Admin-only.",
		Tags:        []string{"bluetooth"},
		Errors:      []int{401, 403, 409, 429, 500},
	},
	"POST /system/bluetooth/devices/{address}/connect": {
		Summary:     "Connect a paired speaker",
		Description: "Connects the A2DP profile of a paired speaker. Rate-limited. Admin-only.",
		Tags:        []string{"bluetooth"},
		Params:      []serverutil.ParamSpec{{Name: "address", In: "path", Required: true, Description: "BD_ADDR, as AA:BB:CC:DD:EE:FF"}},
		Errors:      []int{400, 401, 403, 404, 409, 429, 500},
	},
	"POST /system/bluetooth/devices/{address}/disconnect": {
		Summary:     "Disconnect a speaker",
		Description: "Disconnects a speaker and keeps it paired. Rate-limited. Admin-only.",
		Tags:        []string{"bluetooth"},
		Params:      []serverutil.ParamSpec{{Name: "address", In: "path", Required: true, Description: "BD_ADDR, as AA:BB:CC:DD:EE:FF"}},
		Errors:      []int{400, 401, 403, 404, 409, 429, 500},
	},
	"DELETE /system/bluetooth/devices/{address}": {
		Summary:     "Forget a Bluetooth device",
		Description: "Removes the device and its link keys from BlueZ. Rate-limited. Admin-only.",
		Tags:        []string{"bluetooth"},
		Params:      []serverutil.ParamSpec{{Name: "address", In: "path", Required: true, Description: "BD_ADDR, as AA:BB:CC:DD:EE:FF"}},
		Errors:      []int{400, 401, 403, 404, 409, 429, 500},
	},
}
