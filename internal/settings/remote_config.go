package settings

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"strings"

	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

const (
	// controlURLEnv and provisioningURLEnv are the operator's overrides. Set,
	// each wins over what an admin stored.
	controlURLEnv      = "QUARK_HEADSCALE_URL"
	provisioningURLEnv = "QUARK_PROVISIONING_URL"
	// allowInsecureEnv is the development flag that lets an admin store
	// plaintext HTTP URLs and a provisioning service on a private address.
	allowInsecureEnv = "QUARK_REMOTE_ACCESS_ALLOW_INSECURE"
	// defaultTailnetControlURL is Tailscale's own control server, which a
	// custom tailnet joins when the admin names no other.
	defaultTailnetControlURL = "https://controlplane.tailscale.com"
	// maxServiceURLLength bounds a stored control or provisioning URL.
	maxServiceURLLength = 2048
)

var (
	// ErrInvalidRemoteConfig means the connection service an admin asked for
	// cannot be used as given. Errors wrapping it say what to change.
	ErrInvalidRemoteConfig = errors.New("invalid connection service")
	// ErrControlURLManaged means the operator pinned the control server, so
	// a stored choice would have no effect.
	ErrControlURLManaged = errors.New("this Quark's connection service is set by " + controlURLEnv + "; change or unset it there")
	// errConfigChanged means the connection service changed while a key was
	// being fetched from the previous one.
	errConfigChanged = errors.New("the connection service changed while enrolling")
)

// remoteConfig is the connection service in effect: what an admin stored, with
// the operator's environment variables and each mode's defaults applied.
type remoteConfig struct {
	mode       settingsutil.RemoteAccessMode
	controlURL string
	// provisioningURL mints keys for controlURL. Empty means nothing does, so
	// a human supplies a key or completes tailscaled's login.
	provisioningURL string
	// publicOnly refuses a provisioningURL that leads to a private address. It
	// is set for a URL an admin stored, never for the operator's.
	publicOnly bool
	authMode   settingsutil.RemoteAccessAuthMode
}

func resolveRemoteConfig(stored settingsutil.RemoteAccessConfig) remoteConfig {
	cfg := remoteConfig{
		mode:            stored.Mode,
		controlURL:      stored.ControlURL,
		provisioningURL: stored.ProvisioningURL,
		authMode:        stored.AuthMode,
	}
	if cfg.controlURL == "" {
		cfg.controlURL = defaultControlURL
		if cfg.mode == settingsutil.RemoteAccessCustomTailnet {
			cfg.controlURL = defaultTailnetControlURL
		}
	}
	if control := os.Getenv(controlURLEnv); control != "" {
		cfg.controlURL = control
		// A stored provisioning service mints keys for the stored control
		// server, not for the operator's.
		cfg.provisioningURL = ""
		if control == defaultControlURL {
			cfg.mode = settingsutil.RemoteAccessAutobutler
		} else if cfg.mode != settingsutil.RemoteAccessCustomTailnet {
			cfg.mode = settingsutil.RemoteAccessCustomHeadscale
		}
	}
	if cfg.mode == settingsutil.RemoteAccessCustomTailnet {
		cfg.provisioningURL = ""
		return cfg
	}
	cfg.publicOnly = cfg.provisioningURL != "" && !allowInsecure()
	if cfg.provisioningURL == "" && cfg.controlURL == defaultControlURL {
		cfg.provisioningURL = defaultProvisioningURL
	}
	if provisioning := os.Getenv(provisioningURLEnv); provisioning != "" {
		cfg.provisioningURL, cfg.publicOnly = provisioning, false
	}
	return cfg
}

func allowInsecure() bool {
	return os.Getenv(allowInsecureEnv) == "true"
}

// ConfigureParams is the connection service an admin wants the Quark to join.
type ConfigureParams struct {
	// Mode is whose service it is.
	Mode settingsutil.RemoteAccessMode
	// ControlURL is the control server. Required for a custom Headscale,
	// optional for a custom tailnet, and refused for Autobutler's service.
	ControlURL string
	// ProvisioningURL is the custom Headscale's key service, if it has one.
	ProvisioningURL string
	// AuthKey joins with this key instead of a provisioned one. It is handed
	// to tailscaled and never stored.
	AuthKey string
}

// validate checks params and returns what to store.
func (params ConfigureParams) validate(ctx context.Context) (settingsutil.RemoteAccessConfig, error) {
	cfg := settingsutil.RemoteAccessConfig{Mode: params.Mode, AuthMode: settingsutil.RemoteAccessAuthProvision}
	invalid := func(format string, args ...any) (settingsutil.RemoteAccessConfig, error) {
		return settingsutil.RemoteAccessConfig{}, fmt.Errorf("%w: "+format, append([]any{ErrInvalidRemoteConfig}, args...)...)
	}
	switch params.Mode {
	case settingsutil.RemoteAccessAutobutler:
		if params.ControlURL != "" || params.ProvisioningURL != "" {
			return invalid("controlUrl and provisioningUrl are only for a custom service")
		}
	case settingsutil.RemoteAccessCustomHeadscale:
		if params.ControlURL == "" {
			return invalid("controlUrl is required for a custom Headscale server")
		}
	case settingsutil.RemoteAccessCustomTailnet:
		if params.ProvisioningURL != "" {
			return invalid("provisioningUrl is only for a custom Headscale server")
		}
	default:
		return invalid("mode must be autobutler, custom_headscale or custom_tailnet")
	}
	if params.ControlURL != "" {
		control, err := parseServiceURL(params.ControlURL)
		if err != nil {
			return invalid("controlUrl %w", err)
		}
		cfg.ControlURL = strings.TrimRight(control, "/")
	}
	if params.ProvisioningURL != "" {
		provisioning, err := parseServiceURL(params.ProvisioningURL)
		if err != nil {
			return invalid("provisioningUrl %w", err)
		}
		if !allowInsecure() {
			if _, err := feeds.CheckAddress(ctx, provisioning, nil); err != nil {
				return invalid("provisioningUrl must lead to a public internet address")
			}
		}
		cfg.ProvisioningURL = provisioning
	}
	return cfg, nil
}

// parseServiceURL accepts an HTTPS URL with a host and at most a path. Its
// error never repeats raw, which could hold a password.
func parseServiceURL(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || len(raw) > maxServiceURLLength {
		return "", errors.New("is not a valid URL")
	}
	if u.Scheme != "https" && (u.Scheme != "http" || !allowInsecure()) {
		return "", errors.New("must start with https://")
	}
	if u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" {
		return "", errors.New("must not hold a username, password, query or fragment")
	}
	return u.String(), nil
}

// publicOnlyClient is an HTTP client that only connects to public addresses.
// The address is checked as it is dialed, so a name that turned private after
// it was stored is refused, and a redirect is not followed: the request holds
// the household token.
func publicOnlyClient() *http.Client {
	return &http.Client{
		Timeout:   requestTimeout,
		Transport: &http.Transport{DialContext: feeds.DialPublic, DisableKeepAlives: true},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

// config is the connection service in effect.
func (m *Manager) config() remoteConfig {
	if m == nil {
		return resolveRemoteConfig((*settingsutil.Store)(nil).GetRemoteAccessConfig())
	}
	return resolveRemoteConfig(m.settings.GetRemoteAccessConfig())
}

// Configure switches the Quark to another connection service and turns remote
// access on there (#5656): it logs tailscaled out of the current one, stores
// the choice, and joins the new one. The household credential is forgotten
// when the service changes, since it is only good at the one that issued it.
//
// A failure to join leaves the new choice stored, so an admin can retry with
// Connect, and leaves the remote access switch as it was. It fails with
// ErrControlURLManaged or ErrInvalidRemoteConfig before changing anything.
func (m *Manager) Configure(ctx context.Context, params ConfigureParams) error {
	if os.Getenv(controlURLEnv) != "" {
		return ErrControlURLManaged
	}
	next, err := params.validate(ctx)
	if err != nil {
		return err
	}
	m.switchMu.Lock()
	defer m.switchMu.Unlock()

	before, after := m.config(), resolveRemoteConfig(next)
	if params.AuthKey != "" || after.provisioningURL == "" {
		next.AuthMode = settingsutil.RemoteAccessAuthManual
	}
	if err := m.Disable(); err != nil {
		return err
	}
	moved := before.controlURL != after.controlURL || before.provisioningURL != after.provisioningURL
	if err := m.settings.SetRemoteAccessConfig(next, moved); err != nil {
		return fmt.Errorf("store the connection service: %w", err)
	}
	return m.connectLocked(params.AuthKey)
}

// Connect turns remote access on with the stored connection service. An empty
// authKey asks its provisioning service for one, or, when it has none, starts
// a login that an admin completes at StatusResult.AuthURL.
func (m *Manager) Connect(authKey string) error {
	m.switchMu.Lock()
	defer m.switchMu.Unlock()
	return m.connectLocked(authKey)
}

// connectLocked is Connect's body. m.switchMu must be held.
func (m *Manager) connectLocked(authKey string) error {
	if m.IsRunning() && m.Status().State == NodeFailed {
		// The node is up but cannot sign in, and would retry the same key
		// forever. Turning it on again is asking for a fresh try.
		if err := m.Disable(); err != nil {
			return err
		}
	}
	if !m.IsRunning() {
		provision := func() (string, error) {
			result, err := Enroll(m.settings)
			return result.AuthKey, err
		}
		if authKey != "" {
			provision = func() (string, error) { return authKey, nil }
		}
		if authKey != "" || m.config().provisioningURL == "" {
			if err := m.settings.SetRemoteAccessAuthMode(settingsutil.RemoteAccessAuthManual); err != nil {
				return err
			}
		}
		if err := m.Enable(serverutil.ServingPort(), serverutil.ServingTLS(), provision); err != nil {
			return err
		}
	}
	return m.settings.SetRemoteAccess(true)
}

// Disconnect turns remote access off and keeps the connection service.
func (m *Manager) Disconnect() error {
	m.switchMu.Lock()
	defer m.switchMu.Unlock()
	if err := m.Disable(); err != nil {
		return err
	}
	return m.settings.SetRemoteAccess(false)
}
