package system_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
	"sync"
	"testing"
	"time"

	syspkg "github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
	"golang.org/x/time/rate"
)

const (
	speakerAddr  = "AA:BB:CC:DD:EE:01"
	neighborAddr = "AA:BB:CC:DD:EE:99"
	hidUUID      = "00001124-0000-1000-8000-00805f9b34fb"
	hogpUUID     = "00001812-0000-1000-8000-00805f9b34fb"
	hfpUUID      = "0000111e-0000-1000-8000-00805f9b34fb"
	hspUUID      = "00001108-0000-1000-8000-00805f9b34fb"
	avrcpUUID    = "0000110e-0000-1000-8000-00805f9b34fb"
)

// fakeBluetoothBus records every call the manager makes on BlueZ.
type fakeBluetoothBus struct {
	mu      sync.Mutex
	reason  syspkg.Reason
	devices []syspkg.BluetoothDevice
	calls   []string
	filter  []string
	agent   *syspkg.BluetoothAgent
	pairErr error
	// onPair runs inside Pair with the registered agent, as BlueZ would call
	// it back during pairing.
	onPair func(agent *syspkg.BluetoothAgent)
}

func (f *fakeBluetoothBus) record(call string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, call)
}

func (f *fakeBluetoothBus) called() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.calls)
}

func (f *fakeBluetoothBus) Unavailable(context.Context) syspkg.Reason { return f.reason }

func (f *fakeBluetoothBus) Devices(context.Context) ([]syspkg.BluetoothDevice, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.devices), nil
}

func (f *fakeBluetoothBus) StartDiscovery(_ context.Context, uuids []string) error {
	f.mu.Lock()
	f.filter = uuids
	f.mu.Unlock()
	f.record("start")
	return nil
}

func (f *fakeBluetoothBus) StopDiscovery(context.Context) error {
	f.record("stop")
	return nil
}

func (f *fakeBluetoothBus) RegisterAgent(_ context.Context, agent *syspkg.BluetoothAgent) (func(), error) {
	f.mu.Lock()
	f.agent = agent
	f.mu.Unlock()
	f.record("register")
	return func() { f.record("unregister") }, nil
}

func (f *fakeBluetoothBus) Pair(_ context.Context, address string) error {
	f.record("pair:" + address)
	f.mu.Lock()
	agent, onPair := f.agent, f.onPair
	f.mu.Unlock()
	if onPair != nil {
		onPair(agent)
	}
	return f.pairErr
}

func (f *fakeBluetoothBus) Trust(_ context.Context, address string) error {
	f.record("trust:" + address)
	return nil
}

func (f *fakeBluetoothBus) ConnectProfile(_ context.Context, address, uuid string) error {
	f.record("connect:" + address + ":" + uuid)
	return nil
}

func (f *fakeBluetoothBus) Disconnect(_ context.Context, address string) error {
	f.record("disconnect:" + address)
	return nil
}

func (f *fakeBluetoothBus) Remove(_ context.Context, address string) error {
	f.record("remove:" + address)
	return nil
}

func speaker(address string, extra ...string) syspkg.BluetoothDevice {
	return syspkg.BluetoothDevice{Address: address, Name: "Kitchen Speaker", UUIDs: append([]string{syspkg.A2DPSinkUUID}, extra...)}
}

type bluetoothHarness struct {
	engine *gin.Engine
	bus    *fakeBluetoothBus
	events <-chan eventbus.Event
}

func newBluetoothHarness(t *testing.T, bus *fakeBluetoothBus, limiter *ratelimitutil.Limiter) bluetoothHarness {
	t.Helper()
	events, sub := testkit.NewEventBus(t) // the bus, and a subscription to it
	if limiter == nil {
		limiter = ratelimitutil.NewWithRate(rate.Inf, 1)
	}
	engine := testkit.NewTestEngine(
		testkit.WithUser(1, "admin"),
		testkit.WithRouter(syspkg.NewBluetoothRouter(syspkg.BluetoothDeps{
			Bus:          bus,
			EventBus:     events,
			Limiter:      limiter,
			ScanDuration: 20 * time.Millisecond,
			PairWindow:   time.Second,
		})),
	)
	return bluetoothHarness{engine: engine, bus: bus, events: sub}
}

func (h bluetoothHarness) do(method, path string, body any) *httptest.ResponseRecorder {
	if body != nil {
		return testkit.DoJSON(h.engine, method, path, body)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(method, path, nil))
	return w
}

func (h bluetoothHarness) status(t *testing.T) map[string]any {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/system/bluetooth", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET status = %d %s", w.Code, w.Body.String())
	}
	var got map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

func (h bluetoothHarness) kinds() []eventbus.EventKind {
	var got []eventbus.EventKind
	for {
		select {
		case evt := <-h.events:
			got = append(got, evt.Kind)
		default:
			return got
		}
	}
}

func TestBluetooth_UnavailableDegradesCleanly(t *testing.T) {
	for _, reason := range []syspkg.Reason{syspkg.ReasonNoAdapter, syspkg.ReasonUnsupportedOS, syspkg.ReasonMultiInstance} {
		h := newBluetoothHarness(t, &fakeBluetoothBus{reason: reason}, nil)
		got := h.status(t)
		if got["available"] != false || got["reason"] != string(reason) {
			t.Errorf("%s: status = %v", reason, got)
		}
		for _, r := range []struct{ method, path string }{
			{http.MethodPost, "/api/v1/system/bluetooth/scan"},
			{http.MethodPost, "/api/v1/system/bluetooth/chime"},
			{http.MethodPost, "/api/v1/system/bluetooth/devices/" + speakerAddr + "/connect"},
			{http.MethodPost, "/api/v1/system/bluetooth/devices/" + speakerAddr + "/disconnect"},
			{http.MethodDelete, "/api/v1/system/bluetooth/devices/" + speakerAddr},
		} {
			if w := h.do(r.method, r.path, nil); w.Code != http.StatusConflict {
				t.Errorf("%s: %s %s = %d, want 409", reason, r.method, r.path, w.Code)
			}
		}
		if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": speakerAddr}); w.Code != http.StatusConflict {
			t.Errorf("%s: pair = %d, want 409", reason, w.Code)
		}
		if calls := h.bus.called(); len(calls) != 0 {
			t.Errorf("%s: unavailable bus was called: %v", reason, calls)
		}
	}
}

func TestUnavailableBluetoothBus(t *testing.T) {
	bus := syspkg.UnavailableBluetoothBus(syspkg.ReasonMultiInstance)
	if got := bus.Unavailable(context.Background()); got != syspkg.ReasonMultiInstance {
		t.Errorf("reason = %q", got)
	}
	if _, err := bus.Devices(context.Background()); err == nil {
		t.Error("Devices on an unavailable bus succeeded")
	}
}

func TestBluetoothScan_FiltersToA2DPAndStopsOnItsOwn(t *testing.T) {
	h := newBluetoothHarness(t, &fakeBluetoothBus{}, nil)
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/scan", nil); w.Code != http.StatusOK {
		t.Fatalf("scan = %d %s", w.Code, w.Body.String())
	}
	if !slices.Equal(h.bus.filter, []string{syspkg.A2DPSinkUUID}) {
		t.Errorf("discovery filter = %v, want only the A2DP sink UUID", h.bus.filter)
	}
	if got := h.status(t); got["scanning"] != true || got["scanEndsAt"] == nil {
		t.Errorf("status while scanning = %v", got)
	}
	deadline := time.Now().Add(2 * time.Second)
	for !slices.Contains(h.bus.called(), "stop") {
		if time.Now().After(deadline) {
			t.Fatalf("scan never stopped: %v", h.bus.called())
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got := h.status(t); got["scanning"] != false {
		t.Errorf("status after scan = %v", got)
	}
	if kinds := h.kinds(); len(kinds) < 2 || kinds[0] != eventbus.EventBluetoothChanged {
		t.Errorf("events = %v, want bluetooth_changed on start and stop", kinds)
	}
}

func TestBluetoothStatus_ListsOnlySpeakers(t *testing.T) {
	battery := 80
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{
		{Address: speakerAddr, Name: "Kitchen Speaker", Paired: true, Connected: true, Battery: &battery, UUIDs: []string{syspkg.A2DPSinkUUID, avrcpUUID}},
		{Address: "AA:BB:CC:DD:EE:02", Name: "Phone", UUIDs: []string{hfpUUID}},
		speaker("AA:BB:CC:DD:EE:03", hidUUID),
		speaker("AA:BB:CC:DD:EE:04", hogpUUID),
	}}
	h := newBluetoothHarness(t, bus, nil)
	got := h.status(t)
	devices, _ := got["devices"].([]any)
	if len(devices) != 1 {
		t.Fatalf("devices = %v, want only the speaker", devices)
	}
	dev := devices[0].(map[string]any)
	if dev["address"] != speakerAddr || dev["connected"] != true || dev["battery"] != float64(80) {
		t.Errorf("device = %v", dev)
	}
	if got["available"] != true || got["pairing"] != nil {
		t.Errorf("status = %v", got)
	}
}

func TestBluetoothPair_AgentPinnedToChosenSpeaker(t *testing.T) {
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{speaker(speakerAddr), speaker(neighborAddr)}}
	var during []error
	bus.onPair = func(agent *syspkg.BluetoothAgent) {
		during = []error{
			agent.RequestConfirmation(speakerAddr),
			agent.RequestAuthorization(speakerAddr),
			agent.AuthorizeService(speakerAddr, syspkg.A2DPSinkUUID),
			agent.AuthorizeService(speakerAddr, avrcpUUID),
			// Everything below must be refused.
			agent.RequestConfirmation(neighborAddr),
			agent.RequestAuthorization(neighborAddr),
			agent.AuthorizeService(neighborAddr, syspkg.A2DPSinkUUID),
			agent.AuthorizeService(speakerAddr, hidUUID),
			agent.AuthorizeService(speakerAddr, hogpUUID),
			agent.AuthorizeService(speakerAddr, hfpUUID),
			agent.AuthorizeService(speakerAddr, hspUUID),
		}
	}
	h := newBluetoothHarness(t, bus, nil)
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": "aa:bb:cc:dd:ee:01"}); w.Code != http.StatusOK {
		t.Fatalf("pair = %d %s", w.Code, w.Body.String())
	}
	for i, err := range during {
		if accepted := i < 4; accepted != (err == nil) {
			t.Errorf("agent decision %d = %v, want accepted=%v", i, err, accepted)
		}
	}
	want := []string{"register", "pair:" + speakerAddr, "trust:" + speakerAddr, "connect:" + speakerAddr + ":" + syspkg.A2DPSinkUUID, "unregister"}
	if got := h.bus.called(); !slices.Equal(got, want) {
		t.Errorf("calls = %v, want %v", got, want)
	}
	// Once the window closes the agent refuses the speaker it was pinned to.
	if err := bus.agent.RequestConfirmation(speakerAddr); err == nil {
		t.Error("agent accepted a request after the window closed")
	}
	if kinds := h.kinds(); !slices.Contains(kinds, eventbus.EventBluetoothChanged) {
		t.Errorf("events = %v, want bluetooth_changed", kinds)
	}
}

func TestBluetoothAgent_RefusesOnceWindowExpires(t *testing.T) {
	now := time.Now()
	agent := syspkg.NewBluetoothAgent(speakerAddr, now.Add(time.Minute), func() time.Time { return now })
	if err := agent.RequestConfirmation(speakerAddr); err != nil {
		t.Fatalf("inside window: %v", err)
	}
	now = now.Add(61 * time.Second)
	if err := agent.RequestConfirmation(speakerAddr); !errors.Is(err, syspkg.ErrAgentRejected) {
		t.Errorf("after window = %v, want ErrAgentRejected", err)
	}
	if err := agent.AuthorizeService(speakerAddr, syspkg.A2DPSinkUUID); !errors.Is(err, syspkg.ErrAgentRejected) {
		t.Errorf("service after window = %v, want ErrAgentRejected", err)
	}
}

func TestBluetoothPair_FailureForgetsHalfPairedSpeaker(t *testing.T) {
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{speaker(speakerAddr)}, pairErr: errors.New("org.bluez.Error.AuthenticationFailed")}
	h := newBluetoothHarness(t, bus, nil)
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": speakerAddr}); w.Code != http.StatusConflict {
		t.Fatalf("failed pair = %d, want 409", w.Code)
	}
	calls := h.bus.called()
	if !slices.Contains(calls, "remove:"+speakerAddr) || !slices.Contains(calls, "unregister") {
		t.Errorf("calls = %v, want the device removed and the agent unregistered", calls)
	}

	// A speaker that was already paired keeps its bond.
	paired := speaker(speakerAddr)
	paired.Paired = true
	bus2 := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{paired}, pairErr: errors.New("boom")}
	h2 := newBluetoothHarness(t, bus2, nil)
	h2.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": speakerAddr})
	if slices.Contains(h2.bus.called(), "remove:"+speakerAddr) {
		t.Errorf("an already-paired speaker was removed: %v", h2.bus.called())
	}
}

func TestBluetoothPair_OneWindowAtATime(t *testing.T) {
	release := make(chan struct{})
	entered := make(chan struct{})
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{speaker(speakerAddr), speaker(neighborAddr)}}
	bus.onPair = func(*syspkg.BluetoothAgent) {
		close(entered)
		<-release
	}
	h := newBluetoothHarness(t, bus, nil)
	done := make(chan int)
	go func() {
		done <- h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": speakerAddr}).Code
	}()
	<-entered
	if got := h.status(t)["pairing"]; got == nil {
		t.Error("status shows no pairing window while one is open")
	}
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": neighborAddr}); w.Code != http.StatusConflict {
		t.Errorf("second pair = %d, want 409", w.Code)
	}
	close(release)
	if code := <-done; code != http.StatusOK {
		t.Errorf("first pair = %d", code)
	}
}

func TestBluetoothPair_RejectsBadOrUnknownAddress(t *testing.T) {
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{speaker(speakerAddr), {Address: neighborAddr, UUIDs: []string{hidUUID}}}}
	h := newBluetoothHarness(t, bus, nil)
	for addr, want := range map[string]int{
		"not-an-address":    http.StatusBadRequest,
		"":                  http.StatusBadRequest,
		"AA:BB:CC:DD:EE:42": http.StatusNotFound,
		// A keyboard is not offered, so it cannot be paired either.
		neighborAddr: http.StatusNotFound,
	} {
		if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/pair", map[string]string{"address": addr}); w.Code != want {
			t.Errorf("pair %q = %d, want %d", addr, w.Code, want)
		}
	}
	if slices.Contains(h.bus.called(), "register") {
		t.Errorf("an agent was registered for a refused address: %v", h.bus.called())
	}
}

func TestBluetoothDevices_ConnectDisconnectForget(t *testing.T) {
	paired := speaker(speakerAddr)
	paired.Paired = true
	h := newBluetoothHarness(t, &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{paired, speaker(neighborAddr)}}, nil)
	base := "/api/v1/system/bluetooth/devices/"
	for _, r := range []struct {
		method, path string
		want         int
	}{
		{http.MethodPost, base + speakerAddr + "/connect", http.StatusOK},
		{http.MethodPost, base + speakerAddr + "/disconnect", http.StatusOK},
		{http.MethodDelete, base + speakerAddr, http.StatusOK},
		// An unpaired speaker has to be paired first.
		{http.MethodPost, base + neighborAddr + "/connect", http.StatusConflict},
		{http.MethodDelete, base + "AA:BB:CC:DD:EE:42", http.StatusNotFound},
		{http.MethodDelete, base + "nope", http.StatusBadRequest},
	} {
		if w := h.do(r.method, r.path, nil); w.Code != r.want {
			t.Errorf("%s %s = %d, want %d (%s)", r.method, r.path, w.Code, r.want, w.Body.String())
		}
	}
	want := []string{"connect:" + speakerAddr + ":" + syspkg.A2DPSinkUUID, "disconnect:" + speakerAddr, "remove:" + speakerAddr}
	if got := h.bus.called(); !slices.Equal(got, want) {
		t.Errorf("calls = %v, want %v", got, want)
	}
}

func TestBluetoothChime_NeedsAConnectedSpeaker(t *testing.T) {
	bus := &fakeBluetoothBus{devices: []syspkg.BluetoothDevice{speaker(speakerAddr)}}
	h := newBluetoothHarness(t, bus, nil)
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/chime", nil); w.Code != http.StatusConflict {
		t.Errorf("chime with no speaker connected = %d, want 409", w.Code)
	}
	bus.devices[0].Connected = true
	bus.devices[0].Paired = true
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/chime", nil); w.Code != http.StatusOK {
		t.Errorf("chime = %d, want 200", w.Code)
	}
	if kinds := h.kinds(); !slices.Contains(kinds, eventbus.EventBluetoothChime) {
		t.Errorf("events = %v, want bluetooth_chime", kinds)
	}
}

func TestBluetooth_RateLimited(t *testing.T) {
	h := newBluetoothHarness(t, &fakeBluetoothBus{}, ratelimitutil.NewWithRate(rate.Every(time.Hour), 1))
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/scan", nil); w.Code != http.StatusOK {
		t.Fatalf("first scan = %d", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/system/bluetooth/scan", nil); w.Code != http.StatusTooManyRequests {
		t.Errorf("second scan = %d, want 429", w.Code)
	}
	// Reading status is not limited.
	h.status(t)
}
