package system

// cspell:ignore webdavs Unspec GVFS

import (
	"context"
	"fmt"
	"log/slog"
	"math"
	"strings"
	"sync"
)

const (
	// WebDAVAvahiServiceType is the DNS-SD service type browsed by Linux file
	// managers (GNOME Files / GVFS and KDE Dolphin / KIO) for WebDAV over HTTPS.
	WebDAVAvahiServiceType = "_webdavs._tcp"

	// WebDAVAvahiTXTPath points DNS-SD WebDAV clients directly at Quark's
	// internal-drive WebDAV collection under /dav/files/.
	WebDAVAvahiTXTPath = "path=/dav/files/"

	// AvahiIfUnspec and AvahiProtoUnspec match Avahi's AVAHI_IF_UNSPEC and
	// AVAHI_PROTO_UNSPEC constants so records publish across every mDNS-enabled
	// local interface and IP family.
	AvahiIfUnspec    int32 = -1
	AvahiProtoUnspec int32 = -1

	avahiCollisionError = "org.freedesktop.Avahi.CollisionError"
	maxAvahiNameRetries = 3
)

// AvahiAddServiceParams holds the arguments passed to
// org.freedesktop.Avahi.EntryGroup.AddService.
type AvahiAddServiceParams struct {
	Interface int32
	Protocol  int32
	Flags     uint32
	Name      string
	Type      string
	Domain    string
	Host      string
	Port      uint16
	TXT       [][]byte
}

// AvahiEntryGroup wraps an org.freedesktop.Avahi.EntryGroup D-Bus object and
// the dedicated D-Bus connection that owns its registration lifetime.
type AvahiEntryGroup interface {
	// HostName returns Avahi's current mDNS host label (without .local) via
	// org.freedesktop.Avahi.Server.GetHostName.
	HostName(ctx context.Context) (string, error)
	// AlternativeServiceName asks org.freedesktop.Avahi.Server.GetAlternativeServiceName
	// for the next free service name after a CollisionError.
	AlternativeServiceName(ctx context.Context, name string) (string, error)
	// AddService calls org.freedesktop.Avahi.EntryGroup.AddService.
	AddService(ctx context.Context, params AvahiAddServiceParams) error
	// Commit calls org.freedesktop.Avahi.EntryGroup.Commit.
	Commit(ctx context.Context) error
	// Reset withdraws all published entries in the group via
	// org.freedesktop.Avahi.EntryGroup.Reset.
	Reset(ctx context.Context) error
	// Free releases the EntryGroup object in avahi-daemon via
	// org.freedesktop.Avahi.EntryGroup.Free.
	Free(ctx context.Context) error
	// Close closes the underlying D-Bus connection so no file descriptors leak.
	Close() error
}

// AvahiWebDAVBus opens org.freedesktop.Avahi.EntryGroup handles over D-Bus.
// Tests substitute an in-memory implementation to verify every state
// transition without a live system D-Bus daemon.
type AvahiWebDAVBus interface {
	NewEntryGroup(ctx context.Context) (AvahiEntryGroup, error)
}

// DefaultAvahiWebDAVBus returns the platform's Avahi D-Bus transport:
// org.freedesktop.Avahi on Linux and nil (no-op) on other operating systems.
func DefaultAvahiWebDAVBus() AvahiWebDAVBus {
	return defaultAvahiWebDAVBus()
}

// WebDAVAdvertiserParams configures a WebDAVAdvertiser.
type WebDAVAdvertiserParams struct {
	// Bus talks to org.freedesktop.Avahi over D-Bus. Nil makes the advertiser a
	// clean no-op (for example on non-Linux hosts).
	Bus AvahiWebDAVBus
	// MultiInstance disables mDNS publishing when multiple instances share one
	// database behind a load balancer (#2969).
	MultiInstance bool
	// TLSPort returns the active HTTPS listener port, or <= 0 when TLS is not
	// active (such as plain-HTTP --insecure dev mode). WebDAV requires HTTPS on
	// the LAN, so _webdavs._tcp is never advertised unless TLSPort returns a
	// valid port in 1..65535.
	TLSPort func() int
	// Hostname optionally reads the local system hostname so hostname changes
	// are detected and used as a fallback if Avahi does not report one.
	Hostname func() (string, error)
}

// WebDAVAdvertiser dynamically publishes and withdraws a _webdavs._tcp mDNS
// service over Avahi D-Bus while the WebDAV network drive setting is enabled
// (#5501). All methods are safe for concurrent use and nil-safe.
type WebDAVAdvertiser struct {
	bus           AvahiWebDAVBus
	multiInstance bool
	tlsPortFn     func() int
	hostnameFn    func() (string, error)

	mu                 sync.Mutex
	closed             bool
	enabled            bool
	active             AvahiEntryGroup
	publishedPort      uint16
	publishedLocalHost string
	publishedName      string
}

// NewWebDAVAdvertiser creates a dynamic _webdavs._tcp Avahi advertiser.
func NewWebDAVAdvertiser(params WebDAVAdvertiserParams) *WebDAVAdvertiser {
	return &WebDAVAdvertiser{
		bus:           params.Bus,
		multiInstance: params.MultiInstance,
		tlsPortFn:     params.TLSPort,
		hostnameFn:    params.Hostname,
	}
}

// NoopWebDAVAdvertiser returns an advertiser that never touches D-Bus or Avahi,
// used in multi-instance mode (#2969) and tests that disable local mDNS.
func NoopWebDAVAdvertiser() *WebDAVAdvertiser {
	return &WebDAVAdvertiser{multiInstance: true}
}

// SetEnabled publishes _webdavs._tcp when enabled is true (and TLS is active
// on a single-instance Linux host) or withdraws any active EntryGroup when
// enabled is false. Missing or unreachable D-Bus / Avahi degrades quietly
// without returning an error so setting toggles and server startup never fail.
func (a *WebDAVAdvertiser) SetEnabled(ctx context.Context, enabled bool) error {
	if a == nil {
		return nil
	}
	a.mu.Lock()
	defer a.mu.Unlock()

	if a.closed || a.multiInstance || a.bus == nil {
		return nil
	}
	if !enabled {
		a.enabled = false
		a.withdrawLocked(ctx)
		return nil
	}

	a.enabled = true
	port := a.tlsPort()
	if port == 0 {
		a.withdrawLocked(ctx)
		return nil
	}

	localHost := a.localHostname()
	if a.active != nil {
		if a.publishedPort == port && a.publishedLocalHost == localHost {
			return nil
		}
		a.withdrawLocked(ctx)
	}

	a.publishLocked(ctx, port, localHost)
	return nil
}

// Refresh re-publishes _webdavs._tcp under the current hostname when the
// advertiser is active (for example after PUT /api/v0/hostname renames the
// Quark). When disabled or inactive, Refresh is a no-op.
func (a *WebDAVAdvertiser) Refresh(ctx context.Context) error {
	if a == nil {
		return nil
	}
	a.mu.Lock()
	defer a.mu.Unlock()

	if a.closed || a.multiInstance || a.bus == nil || !a.enabled {
		return nil
	}
	a.withdrawLocked(ctx)
	port := a.tlsPort()
	if port == 0 {
		return nil
	}
	a.publishLocked(ctx, port, a.localHostname())
	return nil
}

// Close withdraws any active _webdavs._tcp Avahi EntryGroup (Reset + Free) and
// closes its D-Bus connection. Subsequent SetEnabled or Close calls are no-ops.
func (a *WebDAVAdvertiser) Close() error {
	if a == nil {
		return nil
	}
	a.mu.Lock()
	defer a.mu.Unlock()

	if a.closed {
		return nil
	}
	a.closed = true
	a.enabled = false
	a.withdrawLocked(context.Background())
	return nil
}

func (a *WebDAVAdvertiser) tlsPort() uint16 {
	if a.tlsPortFn == nil {
		return 0
	}
	p := a.tlsPortFn()
	if p <= 0 || p > math.MaxUint16 {
		return 0
	}
	return uint16(p)
}

func (a *WebDAVAdvertiser) localHostname() string {
	if a.hostnameFn == nil {
		return ""
	}
	name, err := a.hostnameFn()
	if err != nil {
		return ""
	}
	return cleanHostLabel(name)
}

func (a *WebDAVAdvertiser) publishLocked(ctx context.Context, port uint16, localHost string) {
	dbusCtx, cancel := context.WithTimeout(withoutCancel(ctx), avahiTimeout)
	defer cancel()

	group, err := a.bus.NewEntryGroup(dbusCtx)
	if err != nil {
		slog.Debug("webdav: avahi entry group unavailable", "error", err)
		return
	}

	host := localHost
	if advHost, err := group.HostName(dbusCtx); err == nil {
		if cleaned := cleanHostLabel(advHost); cleaned != "" {
			host = cleaned
		}
	}
	baseName := formatWebDAVServiceName(host)
	candidate := baseName
	txt := [][]byte{[]byte(WebDAVAvahiTXTPath)}

	for attempt := 0; attempt <= maxAvahiNameRetries; attempt++ {
		err = group.AddService(dbusCtx, AvahiAddServiceParams{
			Interface: AvahiIfUnspec,
			Protocol:  AvahiProtoUnspec,
			Flags:     0,
			Name:      candidate,
			Type:      WebDAVAvahiServiceType,
			Domain:    "",
			Host:      "",
			Port:      port,
			TXT:       txt,
		})
		if err == nil {
			err = group.Commit(dbusCtx)
		}
		if err == nil {
			a.active = group
			a.publishedPort = port
			a.publishedLocalHost = localHost
			a.publishedName = candidate
			return
		}
		if !isAvahiCollision(err) || attempt == maxAvahiNameRetries {
			slog.Debug("webdav: avahi service publish skipped", "name", candidate, "port", port, "error", err)
			withdrawEntryGroup(ctx, group)
			return
		}

		_ = group.Reset(dbusCtx)
		next, altErr := group.AlternativeServiceName(dbusCtx, candidate)
		next = strings.TrimSpace(next)
		if altErr != nil || next == "" || next == candidate {
			next = fmt.Sprintf("%s #%d", baseName, attempt+2)
		}
		candidate = next
	}
}

func (a *WebDAVAdvertiser) withdrawLocked(ctx context.Context) {
	group := a.active
	a.active = nil
	a.publishedPort = 0
	a.publishedLocalHost = ""
	a.publishedName = ""
	if group != nil {
		withdrawEntryGroup(ctx, group)
	}
}

func withdrawEntryGroup(ctx context.Context, group AvahiEntryGroup) {
	wCtx, cancel := context.WithTimeout(withoutCancel(ctx), avahiTimeout)
	defer cancel()
	_ = group.Reset(wCtx)
	_ = group.Free(wCtx)
	_ = group.Close()
}

func withoutCancel(ctx context.Context) context.Context {
	if ctx == nil {
		return context.Background()
	}
	return context.WithoutCancel(ctx)
}

func cleanHostLabel(raw string) string {
	s := strings.TrimSpace(raw)
	s = strings.TrimSuffix(s, ".")
	if strings.HasSuffix(strings.ToLower(s), ".local") {
		s = s[:len(s)-len(".local")]
	}
	return strings.TrimSpace(s)
}

func formatWebDAVServiceName(host string) string {
	if host == "" {
		return "Quark"
	}
	return "Quark on " + host
}

func isAvahiCollision(err error) bool {
	if err == nil {
		return false
	}
	if isPlatformAvahiCollision(err) {
		return true
	}
	return strings.Contains(err.Error(), avahiCollisionError)
}
