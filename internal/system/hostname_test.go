package system_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	syspkg "github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"

	"github.com/gin-gonic/gin"
)

type hostnameHarness struct {
	engine *gin.Engine
	// calls records every D-Bus operation the handlers ran.
	calls         *[]string
	certRefreshes *int
	events        <-chan eventbus.Event
}

// newHostnameHarness mounts the routes over a fake host called quark, which
// Avahi advertises as advertised.
func newHostnameHarness(t *testing.T, reason syspkg.Reason, advertised string) hostnameHarness {
	t.Helper()
	calls := &[]string{}
	certRefreshes := new(int)
	hostname := "quark"
	system := syspkg.HostnameSystem{
		Unavailable: func() syspkg.Reason { return reason },
		Hostname:    func() (string, error) { return hostname, nil },
		SetStaticHostname: func(_ context.Context, name string) error {
			*calls = append(*calls, "SetStaticHostname:"+name)
			hostname = name
			return nil
		},
		AdvertisedHostname: func(_ context.Context) (string, error) {
			*calls = append(*calls, "GetHostName")
			return advertised, nil
		},
		RefreshCertificate: func() error {
			*certRefreshes++
			return nil
		},
	}
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithRouter(syspkg.NewHostnameRouter(syspkg.HostnameDeps{
			EventBus:       bus,
			HostnameSystem: system,
		})),
	)
	return hostnameHarness{engine: engine, calls: calls, certRefreshes: certRefreshes, events: events}
}

func (h hostnameHarness) do(method, body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(h.engine, method, "/api/v1/hostname", body)
}

// published drains the hostname_changed events so far.
func (h hostnameHarness) published() []eventbus.HostnameChanged {
	var got []eventbus.HostnameChanged
	for {
		select {
		case evt := <-h.events:
			if changed, ok := evt.Data.(eventbus.HostnameChanged); ok && evt.Kind == eventbus.EventHostnameChanged {
				got = append(got, changed)
			}
		default:
			return got
		}
	}
}

// decodeHostnameResp reads a response into exactly the keys the app's model will read.
func decodeHostnameResp(t *testing.T, w *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var got map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("body %q: %v", w.Body.String(), err)
	}
	return got
}

func TestGetHostname(t *testing.T) {
	h := newHostnameHarness(t, syspkg.ReasonNone, "quark-2")
	w := h.do(http.MethodGet, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET = %d: %s", w.Code, w.Body.String())
	}
	got := decodeHostnameResp(t, w)
	want := map[string]any{"available": true, "hostname": "quark", "advertisedHostname": "quark-2"}
	if len(got) != len(want) {
		t.Errorf("GET = %v, want %v", got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("GET %s = %v, want %v", k, got[k], v)
		}
	}
}

// A Mac, or a Quark run by hand, still says what it is called, and gives the
// reason the app hides the rename field for.
func TestGetHostname_Unavailable(t *testing.T) {
	h := newHostnameHarness(t, syspkg.ReasonUnsupportedOS, "quark")
	w := h.do(http.MethodGet, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET = %d: %s", w.Code, w.Body.String())
	}
	got := decodeHostnameResp(t, w)
	if got["available"] != false || got["reason"] != "unsupported_os" || got["hostname"] != "quark" {
		t.Errorf("GET = %v, want unavailable for unsupported_os and still named quark", got)
	}
	if _, ok := got["advertisedHostname"]; ok || len(*h.calls) != 0 {
		t.Errorf("GET = %v after running %v, want no advertised name and no calls", got, *h.calls)
	}

	w = h.do(http.MethodPut, `{"hostname":"kitchen"}`)
	if w.Code != http.StatusConflict {
		t.Errorf("PUT on a Quark that can't be renamed = %d, want 409: %s", w.Code, w.Body.String())
	}
	if len(*h.calls) != 0 || *h.certRefreshes != 0 || len(h.published()) != 0 {
		t.Errorf("a refused rename ran %v (cert refreshes %d) and published events", *h.calls, *h.certRefreshes)
	}
}

// A rename updates the static hostname via D-Bus, answers with the name
// the device ends up advertising, tells every open app, and shows on the next
// read.
func TestSetHostname(t *testing.T) {
	h := newHostnameHarness(t, syspkg.ReasonNone, "kitchen-2")
	w := h.do(http.MethodPut, `{"hostname":"kitchen"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	got := decodeHostnameResp(t, w)
	if got["available"] != true || got["hostname"] != "kitchen" || got["advertisedHostname"] != "kitchen-2" {
		t.Errorf("PUT = %v, want kitchen advertised as kitchen-2", got)
	}
	if want := []string{"SetStaticHostname:kitchen", "GetHostName"}; !slices.Equal(*h.calls, want) {
		t.Errorf("PUT ran %v, want %v", *h.calls, want)
	}
	if *h.certRefreshes != 1 {
		t.Errorf("certificate refreshed %d times, want 1", *h.certRefreshes)
	}
	want := []eventbus.HostnameChanged{{Hostname: "kitchen", AdvertisedHostname: "kitchen-2"}}
	if events := h.published(); !slices.Equal(events, want) {
		t.Errorf("published %+v, want %+v", events, want)
	}
	if got := decodeHostnameResp(t, h.do(http.MethodGet, "")); got["hostname"] != "kitchen" {
		t.Errorf("GET after the rename = %v, want kitchen", got)
	}
}

func TestSetHostname_RejectsInvalidNames(t *testing.T) {
	h := newHostnameHarness(t, syspkg.ReasonNone, "quark")
	for _, body := range []string{
		``,
		`{}`,
		`{"hostname":""}`,
		`{"hostname":42}`,
		`{"hostname":"Kitchen"}`,
		`{"hostname":"-kitchen"}`,
		`{"hostname":"kitchen.local"}`,
		`{"hostname":"kitchen; reboot"}`,
		`{"hostname":"$(reboot)"}`,
		`{"hostname":"kitchen\nreboot"}`,
		`{"hostname":"` + strings.Repeat("a", 64) + `"}`,
		`{"hostname":"` + strings.Repeat("a", 4096) + `"}`,
	} {
		w := h.do(http.MethodPut, body)
		if w.Code != http.StatusBadRequest {
			t.Errorf("PUT %.60s = %d, want 400", body, w.Code)
		}
		if errText, _ := decodeHostnameResp(t, w)["error"].(string); errText == "" {
			t.Errorf("PUT %.60s = %s, want a message saying why", body, w.Body.String())
		}
	}
	if len(*h.calls) != 0 || *h.certRefreshes != 0 || len(h.published()) != 0 {
		t.Errorf("rejected names ran %v (cert refreshes %d) and published events", *h.calls, *h.certRefreshes)
	}
}

func TestHostname_MultiInstance(t *testing.T) {
	engine := testkit.NewTestEngine(
		testkit.WithRouter(syspkg.NewHostnameRouter(syspkg.HostnameDeps{
			HostnameSystem: syspkg.UnavailableHostnameSystem(syspkg.ReasonMultiInstance),
		})),
	)
	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/hostname", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /hostname = %d: %s", w.Code, w.Body.String())
	}
	got := decodeHostnameResp(t, w)
	if got["available"] != false || got["reason"] != string(syspkg.ReasonMultiInstance) {
		t.Errorf("GET = %v, want available=false, reason=multi_instance", got)
	}
	if _, ok := got["advertisedHostname"]; ok {
		t.Errorf("GET = %v, want advertisedHostname omitted", got)
	}

	w = testkit.DoJSON(engine, http.MethodPut, "/api/v1/hostname", `{"hostname":"kitchen"}`)
	if w.Code != http.StatusConflict {
		t.Fatalf("PUT /hostname = %d: %s, want 409", w.Code, w.Body.String())
	}
	if !strings.Contains(w.Body.String(), "multi-instance") {
		t.Errorf("PUT /hostname body = %s, want multi-instance explanation", w.Body.String())
	}
}
