package system_test

// cspell:ignore webdavs Unspec

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"sync"
	"testing"

	syspkg "github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
)

type fakeAvahiBus struct {
	mu          sync.Mutex
	hostName    string
	hostNameErr error
	newGroupErr error
	groups      []*fakeAvahiGroup
	events      []string

	addErrOnce    error
	commitErrOnce error
	altName       string
	altErr        error
}

type fakeAvahiGroup struct {
	bus       *fakeAvahiBus
	id        int
	services  []syspkg.AvahiAddServiceParams
	committed bool
	reset     int
	freed     int
	closed    int
}

func (b *fakeAvahiBus) NewEntryGroup(context.Context) (syspkg.AvahiEntryGroup, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.events = append(b.events, "EntryGroupNew")
	if b.newGroupErr != nil {
		return nil, b.newGroupErr
	}
	g := &fakeAvahiGroup{
		bus: b,
		id:  len(b.groups) + 1,
	}
	b.groups = append(b.groups, g)
	return g, nil
}

func (b *fakeAvahiBus) snapshotEvents() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return slices.Clone(b.events)
}

func (g *fakeAvahiGroup) HostName(context.Context) (string, error) {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "GetHostName")
	if g.bus.hostNameErr != nil {
		return "", g.bus.hostNameErr
	}
	return g.bus.hostName, nil
}

func (g *fakeAvahiGroup) AlternativeServiceName(_ context.Context, name string) (string, error) {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "GetAlternativeServiceName:"+name)
	if g.bus.altErr != nil {
		return "", g.bus.altErr
	}
	return g.bus.altName, nil
}

func (g *fakeAvahiGroup) AddService(_ context.Context, params syspkg.AvahiAddServiceParams) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, fmt.Sprintf("AddService:%s:%s:%d", params.Name, params.Type, params.Port))
	if g.bus.addErrOnce != nil {
		err := g.bus.addErrOnce
		g.bus.addErrOnce = nil
		return err
	}
	g.services = append(g.services, params)
	return nil
}

func (g *fakeAvahiGroup) Commit(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "Commit")
	if g.bus.commitErrOnce != nil {
		err := g.bus.commitErrOnce
		g.bus.commitErrOnce = nil
		return err
	}
	g.committed = true
	return nil
}

func (g *fakeAvahiGroup) Reset(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "Reset")
	g.reset++
	g.committed = false
	g.services = nil
	return nil
}

func (g *fakeAvahiGroup) Free(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "Free")
	g.freed++
	return nil
}

func (g *fakeAvahiGroup) Close() error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.events = append(g.bus.events, "Close")
	g.closed++
	return nil
}

func TestWebDAVAdvertiser_PublishIdempotentWithdrawAndClose(t *testing.T) {
	ctx := context.Background()
	bus := &fakeAvahiBus{hostName: "quark"}
	adv := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:      bus,
		TLSPort:  func() int { return 443 },
		Hostname: func() (string, error) { return "quark", nil },
	})

	// Initial enable publishes _webdavs._tcp on port 443 with TXT path=/dav/files/.
	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("SetEnabled(true): %v", err)
	}
	wantPublish := []string{
		"EntryGroupNew",
		"GetHostName",
		"AddService:Quark on quark:_webdavs._tcp:443",
		"Commit",
	}
	if got := bus.snapshotEvents(); !slices.Equal(got, wantPublish) {
		t.Fatalf("events after first enable = %v, want %v", got, wantPublish)
	}
	if len(bus.groups) != 1 || len(bus.groups[0].services) != 1 {
		t.Fatalf("groups = %+v, want 1 active service", bus.groups)
	}
	svc := bus.groups[0].services[0]
	if svc.Interface != syspkg.AvahiIfUnspec || svc.Protocol != syspkg.AvahiProtoUnspec || svc.Flags != 0 {
		t.Errorf("AddService interface/proto/flags = (%d, %d, %d), want (-1, -1, 0)", svc.Interface, svc.Protocol, svc.Flags)
	}
	if svc.Domain != "" || svc.Host != "" || svc.Port != 443 || svc.Type != syspkg.WebDAVAvahiServiceType {
		t.Errorf("AddService record = %+v, want type=_webdavs._tcp port=443 empty domain/host", svc)
	}
	if len(svc.TXT) != 1 || string(svc.TXT[0]) != syspkg.WebDAVAvahiTXTPath {
		t.Errorf("AddService TXT = %q, want [%q]", svc.TXT, syspkg.WebDAVAvahiTXTPath)
	}

	// Duplicate SetEnabled(true) is idempotent and makes zero extra D-Bus calls.
	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("second SetEnabled(true): %v", err)
	}
	if got := bus.snapshotEvents(); !slices.Equal(got, wantPublish) {
		t.Fatalf("events after duplicate enable = %v, want unchanged %v", got, wantPublish)
	}

	// SetEnabled(false) withdraws immediately with Reset, Free, and Close.
	if err := adv.SetEnabled(ctx, false); err != nil {
		t.Fatalf("SetEnabled(false): %v", err)
	}
	wantAfterDisable := append(slices.Clone(wantPublish), "Reset", "Free", "Close")
	if got := bus.snapshotEvents(); !slices.Equal(got, wantAfterDisable) {
		t.Fatalf("events after disable = %v, want %v", got, wantAfterDisable)
	}
	if g := bus.groups[0]; g.reset != 1 || g.freed != 1 || g.closed != 1 {
		t.Errorf("first group lifecycle = reset:%d freed:%d closed:%d, want 1/1/1", g.reset, g.freed, g.closed)
	}

	// Duplicate SetEnabled(false) is also a clean no-op.
	if err := adv.SetEnabled(ctx, false); err != nil {
		t.Fatalf("second SetEnabled(false): %v", err)
	}
	if got := bus.snapshotEvents(); !slices.Equal(got, wantAfterDisable) {
		t.Fatalf("events after duplicate disable = %v, want unchanged", got)
	}

	// Re-enabling allocates a fresh EntryGroup, and Close() tears it down permanently.
	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("re-enable: %v", err)
	}
	if len(bus.groups) != 2 || !bus.groups[1].committed {
		t.Fatalf("expected second committed EntryGroup after re-enable")
	}
	if err := adv.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
	if g := bus.groups[1]; g.reset != 1 || g.freed != 1 || g.closed != 1 {
		t.Errorf("second group after Close = reset:%d freed:%d closed:%d, want 1/1/1", g.reset, g.freed, g.closed)
	}

	// Calls after Close() are clean no-ops.
	before := bus.snapshotEvents()
	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("SetEnabled after Close: %v", err)
	}
	if err := adv.Close(); err != nil {
		t.Fatalf("second Close: %v", err)
	}
	if got := bus.snapshotEvents(); !slices.Equal(got, before) {
		t.Errorf("events after Close = %v, want unchanged %v", got, before)
	}
}

func TestWebDAVAdvertiser_DegradesQuietlyWhenAvahiUnavailable(t *testing.T) {
	ctx := context.Background()

	// 1. D-Bus or org.freedesktop.Avahi unavailable on EntryGroupNew.
	unavailableBus := &fakeAvahiBus{
		newGroupErr: errors.New("org.freedesktop.DBus.Error.ServiceUnknown: The name org.freedesktop.Avahi was not provided"),
	}
	adv := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:     unavailableBus,
		TLSPort: func() int { return 443 },
	})
	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("SetEnabled when Avahi absent returned error: %v", err)
	}
	if err := adv.SetEnabled(ctx, false); err != nil {
		t.Fatalf("SetEnabled(false) when Avahi absent returned error: %v", err)
	}

	// 2. Commit fails with non-collision error (e.g. user service publishing disabled):
	// EntryGroup is still Reset, Freed, and Closed so no D-Bus connection leaks.
	deniedBus := &fakeAvahiBus{
		hostName:      "quark",
		commitErrOnce: errors.New("org.freedesktop.Avahi.NotPermittedError: Not permitted"),
	}
	advDenied := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:     deniedBus,
		TLSPort: func() int { return 8443 },
	})
	if err := advDenied.SetEnabled(ctx, true); err != nil {
		t.Fatalf("SetEnabled on NotPermittedError returned error: %v", err)
	}
	if len(deniedBus.groups) != 1 {
		t.Fatalf("expected 1 attempted EntryGroup, got %d", len(deniedBus.groups))
	}
	if g := deniedBus.groups[0]; g.reset != 1 || g.freed != 1 || g.closed != 1 {
		t.Errorf("failed group cleanup = reset:%d freed:%d closed:%d, want 1/1/1", g.reset, g.freed, g.closed)
	}
}

func TestWebDAVAdvertiser_CollisionRetryAndHostnameRefresh(t *testing.T) {
	ctx := context.Background()
	localHost := "quark"
	bus := &fakeAvahiBus{
		hostName:   "quark",
		addErrOnce: errors.New("org.freedesktop.Avahi.CollisionError: Local name collision"),
		altName:    "Quark on quark #2",
	}
	adv := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:      bus,
		TLSPort:  func() int { return 8443 },
		Hostname: func() (string, error) { return localHost, nil },
	})

	if err := adv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("SetEnabled with collision: %v", err)
	}
	want := []string{
		"EntryGroupNew",
		"GetHostName",
		"AddService:Quark on quark:_webdavs._tcp:8443",
		"Reset",
		"GetAlternativeServiceName:Quark on quark",
		"AddService:Quark on quark #2:_webdavs._tcp:8443",
		"Commit",
	}
	if got := bus.snapshotEvents(); !slices.Equal(got, want) {
		t.Fatalf("collision events = %v, want %v", got, want)
	}

	// Renaming the device via PUT /api/v0/hostname refreshes the published
	// _webdavs._tcp service name immediately when enabled.
	system := syspkg.HostnameSystem{
		Unavailable: func() syspkg.Reason { return syspkg.ReasonNone },
		Hostname:    func() (string, error) { return localHost, nil },
		SetStaticHostname: func(_ context.Context, name string) error {
			localHost = name
			bus.mu.Lock()
			bus.hostName = name
			bus.mu.Unlock()
			return nil
		},
		AdvertisedHostname: func(_ context.Context) (string, error) { return localHost, nil },
		RefreshCertificate: func() error { return nil },
	}
	engine := testkit.NewTestEngine(
		testkit.WithRouter(syspkg.NewHostnameRouter(syspkg.HostnameDeps{
			HostnameSystem:   system,
			WebDAVAdvertiser: adv,
		})),
	)
	w := testkit.DoJSON(engine, http.MethodPut, "/api/v0/hostname", `{"hostname":"kitchen"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /api/v0/hostname = %d: %s", w.Code, w.Body.String())
	}
	if len(bus.groups) != 2 || !bus.groups[1].committed {
		t.Fatalf("expected second EntryGroup committed after rename, got %d", len(bus.groups))
	}
	if gotName := bus.groups[1].services[0].Name; gotName != "Quark on kitchen" {
		t.Errorf("service name after rename = %q, want %q", gotName, "Quark on kitchen")
	}
	if g := bus.groups[0]; g.freed != 1 || g.closed != 1 {
		t.Errorf("previous EntryGroup after rename = freed:%d closed:%d, want 1/1", g.freed, g.closed)
	}
}

func TestWebDAVAdvertiser_NoopModes(t *testing.T) {
	ctx := context.Background()

	// Nil receiver is safe.
	var nilAdv *syspkg.WebDAVAdvertiser
	if err := nilAdv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("nil SetEnabled: %v", err)
	}
	if err := nilAdv.Refresh(ctx); err != nil {
		t.Fatalf("nil Refresh: %v", err)
	}
	if err := nilAdv.Close(); err != nil {
		t.Fatalf("nil Close: %v", err)
	}

	// TLS disabled (plain-HTTP dev mode: port <= 0) never publishes.
	tlsPort := 0
	bus := &fakeAvahiBus{hostName: "quark"}
	plainAdv := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:     bus,
		TLSPort: func() int { return tlsPort },
	})
	if err := plainAdv.SetEnabled(ctx, true); err != nil {
		t.Fatalf("plain SetEnabled(true): %v", err)
	}
	if len(bus.snapshotEvents()) != 0 {
		t.Errorf("plain-HTTP mode called Avahi: %v", bus.snapshotEvents())
	}

	// Multi-instance mode and NoopWebDAVAdvertiser never publish even with TLS port 443.
	for _, adv := range []*syspkg.WebDAVAdvertiser{
		syspkg.NoopWebDAVAdvertiser(),
		syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
			Bus:           bus,
			MultiInstance: true,
			TLSPort:       func() int { return 443 },
		}),
		syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
			Bus:     nil, // non-Linux DefaultAvahiWebDAVBus()
			TLSPort: func() int { return 443 },
		}),
	} {
		if err := adv.SetEnabled(ctx, true); err != nil {
			t.Fatalf("no-op SetEnabled(true): %v", err)
		}
		if err := adv.Refresh(ctx); err != nil {
			t.Fatalf("no-op Refresh: %v", err)
		}
		if err := adv.Close(); err != nil {
			t.Fatalf("no-op Close: %v", err)
		}
	}
	if len(bus.snapshotEvents()) != 0 {
		t.Errorf("no-op advertisers called Avahi: %v", bus.snapshotEvents())
	}
}

func TestWebDAVAdvertiser_ConcurrentTransitions(t *testing.T) {
	ctx := context.Background()
	bus := &fakeAvahiBus{hostName: "quark"}
	adv := syspkg.NewWebDAVAdvertiser(syspkg.WebDAVAdvertiserParams{
		Bus:      bus,
		TLSPort:  func() int { return 443 },
		Hostname: func() (string, error) { return "quark", nil },
	})

	var wg sync.WaitGroup
	for i := range 16 {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			for j := range 20 {
				_ = adv.SetEnabled(ctx, (n+j)%2 == 0)
				if j%5 == 0 {
					_ = adv.Refresh(ctx)
				}
			}
		}(i)
	}
	wg.Wait()
	if err := adv.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}

	bus.mu.Lock()
	defer bus.mu.Unlock()
	for i, g := range bus.groups {
		if g.freed != 1 || g.closed != 1 {
			t.Errorf("group %d leaked after Close: freed=%d closed=%d", i, g.freed, g.closed)
		}
	}
}
