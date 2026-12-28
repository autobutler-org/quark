package settings

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"time"
)

const (
	// defaultTailscaleSocket is the Unix socket path exposed by NixOS
	// services.tailscale (tailscaled).
	defaultTailscaleSocket = "/run/tailscale/tailscaled.sock"
	// tailscaleSocketEnv overrides defaultTailscaleSocket (for local
	// development and tests).
	tailscaleSocketEnv = "QUARK_TAILSCALE_SOCKET"
	// localAPIHost is the Host header required by tailscaled's LocalAPI.
	localAPIHost = "local-tailscaled.sock"
	// localAPITimeout bounds a single LocalAPI call over the Unix socket.
	localAPITimeout = 5 * time.Second
	// maxLocalAPIResponseBytes caps what one LocalAPI call will read.
	maxLocalAPIResponseBytes = 4 << 20
)

// BackendState strings returned by tailscaled /localapi/v0/status.
const (
	stateNoState    = "NoState"
	stateNeedsLogin = "NeedsLogin"
	stateStopped    = "Stopped"
	stateStarting   = "Starting"
	stateRunning    = "Running"
)

// localStatus is the subset of tailscaled's /localapi/v0/status response that
// remote access uses.
type localStatus struct {
	BackendState string                      `json:"BackendState"`
	HaveNodeKey  bool                        `json:"HaveNodeKey"`
	AuthURL      string                      `json:"AuthURL"`
	TailscaleIPs []netip.Addr                `json:"TailscaleIPs"`
	Self         *localPeerStatus            `json:"Self"`
	Peer         map[string]*localPeerStatus `json:"Peer"`
	// Health is what tailscaled finds wrong, in English. It is the only place
	// a failed sign-in is reported; see loginFailure.
	Health []string `json:"Health"`
}

// localPeerStatus is the subset of a peer entry from /localapi/v0/status.
type localPeerStatus struct {
	HostName      string       `json:"HostName"`
	DNSName       string       `json:"DNSName"`
	OS            string       `json:"OS"`
	TailscaleIPs  []netip.Addr `json:"TailscaleIPs"`
	CurAddr       string       `json:"CurAddr"`
	Relay         string       `json:"Relay"`
	PeerRelay     string       `json:"PeerRelay"`
	RxBytes       int64        `json:"RxBytes"`
	TxBytes       int64        `json:"TxBytes"`
	LastHandshake time.Time    `json:"LastHandshake"`
	Online        bool         `json:"Online"`
	Active        bool         `json:"Active"`
}

// localPrefsPatch is the MaskedPrefs payload accepted by PATCH
// /localapi/v0/prefs.
type localPrefsPatch struct {
	ControlURL     string `json:"ControlURL,omitempty"`
	ControlURLSet  bool   `json:"ControlURLSet,omitempty"`
	Hostname       string `json:"Hostname,omitempty"`
	HostnameSet    bool   `json:"HostnameSet,omitempty"`
	WantRunning    bool   `json:"WantRunning,omitempty"`
	WantRunningSet bool   `json:"WantRunningSet,omitempty"`
	LoggedOut      bool   `json:"LoggedOut,omitempty"`
	LoggedOutSet   bool   `json:"LoggedOutSet,omitempty"`
}

// localStartOptions is the Options payload accepted by POST /localapi/v0/start.
type localStartOptions struct {
	AuthKey string `json:"AuthKey,omitempty"`
}

// netcheckReport is the structured summary of a Tailscale network check.
type netcheckReport struct {
	Now                   time.Time             `json:"Now"`
	UDP                   bool                  `json:"UDP"`
	IPv4                  bool                  `json:"IPv4"`
	IPv6                  bool                  `json:"IPv6"`
	MappingVariesByDestIP *bool                 `json:"MappingVariesByDestIP"`
	UPnP                  *bool                 `json:"UPnP"`
	PMP                   *bool                 `json:"PMP"`
	PCP                   *bool                 `json:"PCP"`
	PreferredDERP         int                   `json:"PreferredDERP"`
	RegionLatency         map[int]time.Duration `json:"RegionLatency"`
}

// socketUnavailableError reports that tailscaled's LocalAPI socket could not be
// dialed (missing, stopped, or permission denied).
type socketUnavailableError struct {
	socket string
	err    error
}

func (e *socketUnavailableError) Error() string {
	return fmt.Sprintf("tailscaled unavailable at %s: %v", e.socket, e.err)
}

func (e *socketUnavailableError) Unwrap() error { return e.err }

func isDialError(err error) bool {
	if errors.Is(err, fs.ErrNotExist) || errors.Is(err, fs.ErrPermission) {
		return true
	}
	var opErr *net.OpError
	return errors.As(err, &opErr) && opErr.Op == "dial"
}

// isSocketNotRunning reports whether err indicates tailscaled is not running
// (missing socket file or refused connection), as distinct from permission
// errors or HTTP errors from a live daemon.
func isSocketNotRunning(err error) bool {
	if errors.Is(err, fs.ErrPermission) {
		return false
	}
	var unavailable *socketUnavailableError
	return errors.As(err, &unavailable) || errors.Is(err, fs.ErrNotExist)
}

// localAPIClient speaks HTTP over a Unix domain socket to tailscaled's LocalAPI.
type localAPIClient struct {
	socketPath string
	httpClient *http.Client
}

func newLocalAPIClient(socketPath string) *localAPIClient {
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			if err := statSocketPath(socketPath); err != nil {
				return nil, err
			}
			var d net.Dialer
			return d.DialContext(ctx, "unix", socketPath)
		},
		// Avoid stale pooled Unix sockets if tailscaled restarts.
		DisableKeepAlives: true,
	}
	return &localAPIClient{
		socketPath: socketPath,
		httpClient: &http.Client{Transport: transport},
	}
}

func (c *localAPIClient) do(ctx context.Context, method, path string, payload any) ([]byte, error) {
	var body io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return nil, fmt.Errorf("marshal localapi request %s %s: %w", method, path, err)
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://"+localAPIHost+path, body)
	if err != nil {
		return nil, fmt.Errorf("build localapi request %s %s: %w", method, path, err)
	}
	req.Host = localAPIHost
	req.Header.Set("Sec-Tailscale", "localapi")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	resp, err := c.httpClient.Do(req)
	if err != nil {
		if isDialError(err) {
			return nil, &socketUnavailableError{socket: c.socketPath, err: err}
		}
		return nil, fmt.Errorf("localapi %s %s: %w", method, path, err)
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(io.LimitReader(resp.Body, maxLocalAPIResponseBytes+1))
	if err != nil {
		return nil, fmt.Errorf("read localapi %s %s response: %w", method, path, err)
	}
	if len(respBody) > maxLocalAPIResponseBytes {
		return nil, fmt.Errorf("localapi %s %s response exceeded %d bytes", method, path, maxLocalAPIResponseBytes)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg := strings.TrimSpace(string(respBody))
		if msg == "" {
			msg = resp.Status
		}
		return nil, fmt.Errorf("localapi %s %s returned %d: %s", method, path, resp.StatusCode, msg)
	}
	return respBody, nil
}

// ProbeTailscaled checks whether the host's tailscaled LocalAPI socket is
// reachable and returns its BackendState when it answers.
func ProbeTailscaled(ctx context.Context) (string, error) {
	st, err := NewManager(nil).localClient().StatusWithoutPeers(ctx)
	if err != nil {
		return "", err
	}
	return st.BackendState, nil
}

func (c *localAPIClient) Status(ctx context.Context) (*localStatus, error) {
	return c.status(ctx, "/localapi/v0/status")
}

func (c *localAPIClient) StatusWithoutPeers(ctx context.Context) (*localStatus, error) {
	return c.status(ctx, "/localapi/v0/status?peers=false")
}

func (c *localAPIClient) status(ctx context.Context, path string) (*localStatus, error) {
	body, err := c.do(ctx, http.MethodGet, path, nil)
	if err != nil {
		return nil, err
	}
	var st localStatus
	if err := json.Unmarshal(body, &st); err != nil {
		return nil, fmt.Errorf("decode localapi status: %w", err)
	}
	return &st, nil
}

func (c *localAPIClient) EditPrefs(ctx context.Context, patch localPrefsPatch) error {
	_, err := c.do(ctx, http.MethodPatch, "/localapi/v0/prefs", patch)
	return err
}

func (c *localAPIClient) Start(ctx context.Context, authKey string) error {
	_, err := c.do(ctx, http.MethodPost, "/localapi/v0/start", localStartOptions{AuthKey: authKey})
	return err
}

// LoginInteractive makes tailscaled register a new node key, which Start alone
// does only when it has one saved. It uses the key given to Start, or, without
// one, asks control for the AuthURL that status then reports. `tailscale up`
// makes the same call.
func (c *localAPIClient) LoginInteractive(ctx context.Context) error {
	_, err := c.do(ctx, http.MethodPost, "/localapi/v0/login-interactive", nil)
	return err
}

func (c *localAPIClient) Logout(ctx context.Context) error {
	_, err := c.do(ctx, http.MethodPost, "/localapi/v0/logout", nil)
	return err
}

func (c *localAPIClient) ReSTUN(ctx context.Context) error {
	_, err := c.do(ctx, http.MethodPost, "/localapi/v0/debug?action=restun", nil)
	return err
}
