// cspell:words CorpDNS loopback tsnetbridge userspace

// Command tsnetbridge is the C library the iOS, Android, Linux, macOS,
// and Windows app loads (#1881, #4097, #5676, #5677).
//
// tailnet_start joins a userspace tailnet node and serves a plain HTTP
// reverse proxy on 127.0.0.1. The proxy dials the upstream with tsnet.Server.Dial.
// The app points its remote address at that proxy. The node never calls
// Listen, so nothing on the tailnet can reach into the device, and it does not
// use Server.Loopback, which speaks SOCKS5 only.
//
// There is one node per process, whichever Flutter engine started it. Each
// Dart side calls start, stop, and status one at a time; the mutex here still
// makes a second start fail cleanly.
//
// A background run (#5566) starts its node with Config.Background and ends it
// with StopBackground, which leaves alone a node anybody else started. A start
// from the app takes over from a background one: it shuts that node first and
// waits until it is gone, so two never run from the same state directory.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/logtail"
	"tailscale.com/tsnet"
)

// upTimeout bounds how long Start waits for the node to reach Running.
const upTimeout = 60 * time.Second

// DialFunc dials the upstream. Tests inject one so they never join a tailnet.
// Production uses tsnet.Server.Dial.
type DialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

// Config is everything Start needs. Dial, when set, skips the tailnet and
// serves the proxy with that dial.
type Config struct {
	StateDir   string
	ControlURL string
	AuthKey    string
	Hostname   string
	Upstream   string
	// CertSHA256 is the hex SHA-256 of the certificate, in DER, an https
	// upstream must present. Empty accepts any certificate.
	CertSHA256 string
	Dial       DialFunc
	// Background marks a node a background run starts for itself.
	Background bool
}

// NodeStatus is the JSON tailnet_status returns.
type NodeStatus struct {
	// State is "Stopped", "Starting", "Running", or another backend state.
	State string `json:"state"`
	// TailnetIPs are this node's own tailnet addresses. Empty when the
	// proxy is running on an injected dial, which has no node.
	TailnetIPs []string `json:"tailnetIPs"`
	// Port is the loopback proxy port, 0 when it is not listening. The token
	// the proxy asks for is not here; tailnet_token returns it.
	Port int `json:"port"`
	// Error is the last start failure, empty after a successful start.
	Error string `json:"error"`
	// ErrorCode says what kind of failure Error is, one of the code constants,
	// empty when a start has not failed.
	ErrorCode string `json:"errorCode"`
}

// The failures of a start, and of OpenVoice, a caller can tell apart.
// TunnelErrorCode in lib/services/tunnel_exception.dart names the same ones.
const (
	codeInvalidConfig    = "invalid_config"
	codeStateUnavailable = "state_unavailable"
	codeJoinFailed       = "join_failed"
	codeJoinTimeout      = "join_timeout"
	codeProxyFailed      = "proxy_failed"
	codeVoicePortTaken   = "voice_port_taken"
	codeVoiceFailed      = "voice_failed"
)

// codedError is a start failure with its code.
type codedError struct {
	code string
	err  error
}

func (e *codedError) Error() string { return e.err.Error() }
func (e *codedError) Unwrap() error { return e.err }

// errorCode is err's code. One without a code came from bringing up the proxy.
func errorCode(err error) string {
	var coded *codedError
	if errors.As(err, &coded) {
		return coded.code
	}
	return codeProxyFailed
}

// joinError marks err, from joining the tailnet, as a timeout or a refusal.
func joinError(err error) error {
	code := codeJoinFailed
	if errors.Is(err, context.DeadlineExceeded) {
		code = codeJoinTimeout
	}
	return &codedError{code, err}
}

var (
	mu       sync.Mutex
	node     *tsnet.Server
	proxy    *http.Server
	port     int
	token    string
	starting bool
	lastErr  string
	lastCode string
	// upstream and proxyDial are the running proxy's target and dial, for
	// the path diagnostics in diag.go.
	upstream  string
	proxyDial DialFunc
	// voice is the open voice forwarder, nil when there is none.
	voice *voiceForwarder
	// epoch bumps on Stop so a start that loses the race closes what it opened.
	epoch uint64
	// startEpoch is the epoch of the start going on, or of the last one.
	startEpoch uint64
	// cancelStart ends the start going on, nil when there is none.
	cancelStart context.CancelFunc
	// background says the node, or the start going on, is a background run's.
	background bool
	// closing counts the nodes being shut down with mu released.
	closing int
	// changed wakes a start or stop waiting for a node to go.
	changed = sync.NewCond(&mu)
	// joinTailnet is upNode; tests replace it so they never join a tailnet.
	joinTailnet = upNode
)

// Start joins the tailnet, unless Config.Dial is set, and serves the proxy.
// It returns the proxy port and the token every request must carry in
// TokenHeader. A second start without a stop fails, except that a start that is
// not in the background replaces a background node or start.
func Start(cfg Config) (int, string, error) {
	mu.Lock()
	for {
		if background && !cfg.Background {
			stopLocked()
			continue
		}
		if closing == 0 && !startStopped() {
			break
		}
		changed.Wait()
	}
	if node != nil || proxy != nil || starting {
		mu.Unlock()
		return 0, "", errors.New("tsnet bridge is already running; stop it first")
	}
	starting = true
	background = cfg.Background
	lastErr, lastCode = "", ""
	resetDiag()
	epoch++
	myEpoch := epoch
	startEpoch = myEpoch
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	cancelStart = cancel
	mu.Unlock()

	dial := cfg.Dial
	var n *tsnet.Server
	var err error
	if dial == nil {
		n, dial, err = joinTailnet(ctx, cfg)
	}
	var srv *http.Server
	var p int
	var tok string
	if err == nil {
		p, tok, srv, err = serveProxy(cfg.Upstream, cfg.CertSHA256, dial)
	}

	mu.Lock()
	defer mu.Unlock()
	defer changed.Broadcast()
	starting = false
	cancelStart = nil
	if epoch != myEpoch {
		closePair(n, srv)
		return 0, "", errors.New("tsnet bridge stopped before it finished starting")
	}
	if err != nil {
		closePair(n, srv)
		background = false
		lastErr, lastCode = err.Error(), errorCode(err)
		return 0, "", err
	}
	node, proxy, port, token = n, srv, p, tok
	upstream, proxyDial = cfg.Upstream, dial
	if n != nil {
		if ip, err := upstreamIP(cfg.Upstream); err == nil {
			go watchPath(n, ip)
		}
	}
	return p, tok, nil
}

// Token is the running proxy's token, empty when it is stopped.
func Token() string {
	mu.Lock()
	defer mu.Unlock()
	return token
}

// Stop shuts the proxy and the node down, and ends a start that is going on.
// Stopping a stopped bridge is a no-op.
func Stop() error {
	mu.Lock()
	defer mu.Unlock()
	stopLocked()
	return nil
}

// StopBackground shuts down the node a background run started, or ends its
// start, and returns once it is gone. It does nothing to a node the app
// started, including one that took over from the background.
func StopBackground() {
	mu.Lock()
	defer mu.Unlock()
	if background {
		stopLocked()
	}
	for startStopped() {
		changed.Wait()
	}
}

// startStopped says a start is still winding down after a stop. mu is held.
func startStopped() bool { return starting && startEpoch != epoch }

// stopLocked is Stop with mu held. It releases mu while the node closes, which
// can take a moment, and holds it again on return.
func stopLocked() {
	n, srv := node, proxy
	node, proxy, port, token = nil, nil, 0, ""
	upstream, proxyDial = "", nil
	voice.close()
	voice = nil
	background = false
	epoch++
	if cancelStart != nil {
		cancelStart()
	}
	closing++
	mu.Unlock()
	closePair(n, srv)
	mu.Lock()
	closing--
	changed.Broadcast()
}

// Status reports the node and the proxy port.
func Status() NodeStatus {
	mu.Lock()
	n, p, isStarting, errText, errCode := node, port, starting, lastErr, lastCode
	running := proxy != nil
	mu.Unlock()

	st := NodeStatus{State: "Stopped", TailnetIPs: []string{}, Port: p, Error: errText, ErrorCode: errCode}
	if isStarting {
		st.State = "Starting"
		return st
	}
	if n == nil {
		if running {
			st.State = "Running"
		}
		return st
	}
	lc, err := n.LocalClient()
	if err != nil {
		st.Error = err.Error()
		return st
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	got, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		st.Error = err.Error()
		return st
	}
	st.State = got.BackendState
	for _, ip := range got.TailscaleIPs {
		st.TailnetIPs = append(st.TailnetIPs, ip.String())
	}
	return st
}

// statusJSON is what the C API returns. It never returns an empty pointer.
func statusJSON() string {
	b, err := json.Marshal(Status())
	if err != nil {
		return `{"state":"Stopped","tailnetIPs":[],"port":0,"error":"status could not be encoded","errorCode":""}`
	}
	return string(b)
}

func upNode(parent context.Context, cfg Config) (*tsnet.Server, DialFunc, error) {
	// The library uploads diagnostic logs and client metrics to its vendor
	// from the moment a node starts until the coordination server's first
	// map response, and for the life of the process if that response never
	// comes (#3786). Turn it off before a node exists. Native builds also
	// pass ts_omit_logtail, which compiles the uploader out.
	logtail.Disable()
	envknob.SetNoLogsNoSupport()
	if cfg.StateDir == "" || cfg.ControlURL == "" || cfg.Hostname == "" {
		return nil, nil, &codedError{codeInvalidConfig, errors.New("stateDir, controlUrl, and hostname are required")}
	}
	if err := prepareStateDir(cfg.StateDir); err != nil {
		return nil, nil, &codedError{codeStateUnavailable, fmt.Errorf("preparing state directory: %w", err)}
	}
	silent := func(string, ...any) {}
	srv := &tsnet.Server{
		Dir:        cfg.StateDir,
		ControlURL: cfg.ControlURL,
		AuthKey:    cfg.AuthKey,
		Hostname:   cfg.Hostname,
		Logf:       silent,
		UserLogf:   silent,
	}
	ctx, cancel := context.WithTimeout(parent, upTimeout)
	defer cancel()
	if _, err := srv.Up(ctx); err != nil {
		_ = srv.Close()
		return nil, nil, joinError(fmt.Errorf("joining the tailnet: %w", err))
	}
	// The same idea as `tailscale up --accept-dns=false`. Headscale pushes
	// override_local_dns. CorpDNSSet with CorpDNS left false turns that off.
	// There is no TUN here, so this does not touch the device's resolver; it
	// keeps the node from applying the push if one ever could.
	lc, err := srv.LocalClient()
	if err == nil {
		prefsCtx, prefsCancel := context.WithTimeout(context.Background(), 10*time.Second)
		_, err = lc.EditPrefs(prefsCtx, &ipn.MaskedPrefs{CorpDNSSet: true})
		prefsCancel()
	}
	if err != nil {
		_ = srv.Close()
		return nil, nil, joinError(fmt.Errorf("turning off tailnet DNS: %w", err))
	}
	return srv, srv.Dial, nil
}

func closePair(n *tsnet.Server, srv *http.Server) {
	if srv != nil {
		_ = srv.Close()
	}
	if n != nil {
		_ = n.Close()
	}
}

// prepareStateDir creates dir with owner-only permissions (0700) and tightens
// existing entries inside it to 0600 for files and 0700 for subdirectories.
func prepareStateDir(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.Type()&os.ModeSymlink != 0 {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		if entry.IsDir() {
			if err := prepareStateDir(path); err != nil {
				return err
			}
			continue
		}
		if err := os.Chmod(path, 0o600); err != nil {
			return err
		}
	}
	return nil
}
