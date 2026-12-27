package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/envknob"
	"tailscale.com/tsnet"
)

func TestStartStopStatus_ProxiesThroughInjectedDial(t *testing.T) {
	const upstream = "http://100.64.0.1"
	body := bytes.Repeat([]byte("abc"), 350000)
	var dialed string
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/v1/version" || r.URL.RawQuery != "q=1" {
			t.Errorf("url = %s?%s", r.URL.Path, r.URL.RawQuery)
		}
		if r.Header.Get("Range") != "bytes=0-4" {
			t.Errorf("Range = %q", r.Header.Get("Range"))
		}
		if r.Header.Get(TokenHeader) != "" {
			t.Error("the token reached the upstream")
		}
		if r.Host != "100.64.0.1:80" {
			t.Errorf("Host = %q", r.Host)
		}
		got, err := io.ReadAll(r.Body)
		if err != nil {
			t.Errorf("read body: %v", err)
		}
		if !bytes.Equal(got, []byte("ping")) {
			t.Errorf("body = %q", got)
		}
		w.Header().Set("Content-Range", "bytes 0-4/10")
		w.WriteHeader(http.StatusPartialContent)
		if _, err := w.Write(body); err != nil {
			t.Errorf("write: %v", err)
		}
	}))
	t.Cleanup(backend.Close)

	if st := Status(); st.State != "Stopped" || st.Port != 0 || st.Error != "" {
		t.Fatalf("initial status = %+v", st)
	}

	port, token, err := Start(Config{
		Upstream: upstream,
		Dial: func(_ context.Context, network, addr string) (net.Conn, error) {
			if network != "tcp" {
				t.Errorf("network = %s", network)
			}
			dialed = addr
			return net.Dial("tcp", backend.Listener.Addr().String())
		},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	t.Cleanup(func() { _ = Stop() })
	if dialed != "" {
		t.Fatal("dial ran before a request")
	}

	st := Status()
	if st.State != "Running" || st.Port != port || st.Error != "" || len(st.TailnetIPs) != 0 {
		t.Fatalf("running status = %+v, port %d", st, port)
	}
	if _, _, err := Start(Config{Upstream: upstream, Dial: func(context.Context, string, string) (net.Conn, error) {
		t.Fatal("second start dialed")
		return nil, nil
	}}); err == nil || !strings.Contains(err.Error(), "already running") {
		t.Fatalf("second Start err = %v", err)
	}

	// The server closes a request body when the handler writes the response.
	// Repeating the exchange makes that race fail the test instead of slipping
	// through one lucky run.
	for try := 0; try < 24; try++ {
		req, err := http.NewRequest(http.MethodPost, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/version?q=1", strings.NewReader("ping"))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Range", "bytes=0-4")
		req.Header.Set(TokenHeader, token)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != http.StatusPartialContent {
			resp.Body.Close()
			t.Fatalf("try %d: status = %d", try, resp.StatusCode)
		}
		if resp.Header.Get("Content-Range") != "bytes 0-4/10" {
			resp.Body.Close()
			t.Fatalf("try %d: Content-Range = %q", try, resp.Header.Get("Content-Range"))
		}
		got, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, body) {
			t.Fatalf("try %d: response length = %d, want %d", try, len(got), len(body))
		}
	}
	if dialed != "100.64.0.1:80" {
		t.Fatalf("dialed %q", dialed)
	}

	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	st = Status()
	if st.State != "Stopped" || st.Port != 0 {
		t.Fatalf("stopped status = %+v", st)
	}
	if err := Stop(); err != nil {
		t.Fatalf("second Stop: %v", err)
	}
}

func TestStart_RejectsBadUpstream(t *testing.T) {
	dial := func(context.Context, string, string) (net.Conn, error) {
		t.Fatal("dialed")
		return nil, nil
	}
	if _, _, err := Start(Config{Dial: dial}); err == nil {
		t.Fatal("empty upstream started")
	}
	st := Status()
	if st.State != "Stopped" || st.Port != 0 || st.Error == "" || st.ErrorCode != codeInvalidConfig {
		t.Fatalf("status after failure = %+v", st)
	}
	// A rejected start must not stick the bridge in the running state.
	if _, _, err := Start(Config{Upstream: "ftp://100.64.0.1", Dial: dial}); err == nil {
		t.Fatal("ftp upstream started")
	}
}

func TestStart_ReportsErrorCode(t *testing.T) {
	previous := joinTailnet
	t.Cleanup(func() { joinTailnet = previous })
	stateFile := filepath.Join(t.TempDir(), "state")
	if err := os.WriteFile(stateFile, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	failWith := func(err error) func(context.Context, Config) (*tsnet.Server, DialFunc, error) {
		return func(context.Context, Config) (*tsnet.Server, DialFunc, error) { return nil, nil, err }
	}
	for _, tc := range []struct {
		want string
		cfg  Config
		join func(context.Context, Config) (*tsnet.Server, DialFunc, error)
	}{
		{want: codeInvalidConfig, join: upNode},
		{want: codeStateUnavailable, cfg: Config{StateDir: stateFile, ControlURL: "http://127.0.0.1", Hostname: "h"}, join: upNode},
		{want: codeJoinFailed, join: failWith(joinError(errors.New("refused")))},
		{want: codeJoinTimeout, join: failWith(joinError(fmt.Errorf("up: %w", context.DeadlineExceeded)))},
		{want: codeProxyFailed, join: failWith(errors.New("no port"))},
	} {
		joinTailnet = tc.join
		if _, _, err := Start(tc.cfg); err == nil {
			t.Fatalf("%s: started", tc.want)
		}
		if st := Status(); st.ErrorCode != tc.want || st.Error == "" {
			t.Errorf("status = %+v, want code %s", st, tc.want)
		}
	}
}

// TestProxy_HTTPSUpstreamNegotiatesPostQuantumTLS verifies an https upstream
// is reached with TLS 1.3 and the hybrid X25519MLKEM768 key exchange inside
// the tunnel, so traffic recorded on a relay stays sealed against a future
// quantum computer (#5245), and that an upstream offering only a classical
// exchange is refused rather than used.
func TestProxy_HTTPSUpstreamNegotiatesPostQuantumTLS(t *testing.T) {
	for _, tc := range []struct {
		name   string
		curves []tls.CurveID
		status int
	}{
		{"hybrid", nil, http.StatusOK},
		{"classical only", []tls.CurveID{tls.X25519}, http.StatusBadGateway},
	} {
		t.Run(tc.name, func(t *testing.T) {
			backend := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.TLS == nil || r.TLS.Version != tls.VersionTLS13 || r.TLS.CurveID != tls.X25519MLKEM768 {
					t.Errorf("TLS = %+v", r.TLS)
				}
				if r.Host != "100.64.0.8:443" {
					t.Errorf("Host = %q", r.Host)
				}
				_, _ = io.WriteString(w, "sealed")
			}))
			backend.TLS = &tls.Config{MinVersion: tls.VersionTLS13, CurvePreferences: tc.curves}
			backend.StartTLS()
			t.Cleanup(backend.Close)

			var dialed string
			port, token, err := Start(Config{
				Upstream: "https://100.64.0.8",
				Dial: func(_ context.Context, _, addr string) (net.Conn, error) {
					dialed = addr
					return net.Dial("tcp", backend.Listener.Addr().String())
				},
			})
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = Stop() })

			req, err := http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/version", nil)
			if err != nil {
				t.Fatal(err)
			}
			req.Header.Set(TokenHeader, token)
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			got, _ := io.ReadAll(resp.Body)
			resp.Body.Close()
			if resp.StatusCode != tc.status {
				t.Fatalf("status = %d, want %d", resp.StatusCode, tc.status)
			}
			if tc.status == http.StatusOK && string(got) != "sealed" {
				t.Fatalf("body = %q", got)
			}
			if dialed != "100.64.0.8:443" {
				t.Fatalf("dialed %q", dialed)
			}
		})
	}
}

// TestProxy_PinsUpstreamCertificate verifies an https upstream is reached only
// when its leaf certificate has the pinned SHA-256, whichever control server
// named the peer, and that a refused one never sees the request (#5655).
func TestProxy_PinsUpstreamCertificate(t *testing.T) {
	var served atomic.Int32
	backend := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		served.Add(1)
	}))
	t.Cleanup(backend.Close)
	sum := sha256.Sum256(backend.Certificate().Raw)
	pinned := hex.EncodeToString(sum[:])
	other := sha256.Sum256([]byte("another certificate"))

	for _, control := range []string{"https://quark.ts.autobutler.org", "https://headscale.example"} {
		for _, tc := range []struct {
			name, pin   string
			status      int
			unavailable string
			served      int32
		}{
			{"pinned", pinned, http.StatusOK, "", 1},
			{"pinned in upper case", strings.ToUpper(pinned), http.StatusOK, "", 1},
			{"mismatched", hex.EncodeToString(other[:]), http.StatusBadGateway, "unreachable", 0},
			{"no pin", "", http.StatusOK, "", 1},
		} {
			t.Run(control+"/"+tc.name, func(t *testing.T) {
				served.Store(0)
				port, token, err := Start(Config{
					ControlURL: control,
					Upstream:   "https://100.64.0.8",
					CertSHA256: tc.pin,
					Dial: func(context.Context, string, string) (net.Conn, error) {
						return net.Dial("tcp", backend.Listener.Addr().String())
					},
				})
				if err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { _ = Stop() })
				resp, _ := proxyGet(t, port, token)
				if resp.StatusCode != tc.status || resp.Header.Get(UnavailableHeader) != tc.unavailable {
					t.Fatalf("status = %d, unavailable = %q", resp.StatusCode, resp.Header.Get(UnavailableHeader))
				}
				if got := served.Load(); got != tc.served {
					t.Fatalf("upstream served %d requests, want %d", got, tc.served)
				}
			})
		}
	}
}

// TestStart_RejectsMalformedPin verifies a pin that is not a SHA-256 fails the
// start instead of leaving the upstream unchecked (#5655).
func TestStart_RejectsMalformedPin(t *testing.T) {
	dial := func(context.Context, string, string) (net.Conn, error) { return nil, net.ErrClosed }
	for _, pin := range []string{"nope", "abcd", strings.Repeat("a1", 33)} {
		if _, _, err := Start(Config{Upstream: "https://100.64.0.8", CertSHA256: pin, Dial: dial}); err == nil {
			_ = Stop()
			t.Errorf("Start accepted the pin %q", pin)
		}
	}
}

func TestParseUpstream(t *testing.T) {
	t.Parallel()
	cases := []struct {
		in     string
		scheme string
		host   string
		err    bool
	}{
		{in: "http://100.64.0.1", scheme: "http", host: "100.64.0.1:80"},
		{in: "http://100.64.0.1:8080", scheme: "http", host: "100.64.0.1:8080"},
		{in: "  100.64.0.1 ", scheme: "http", host: "100.64.0.1:80"},
		{in: "https://100.64.0.1", scheme: "https", host: "100.64.0.1:443"},
		{in: "https://100.64.0.1:8443", scheme: "https", host: "100.64.0.1:8443"},
		{in: "", err: true},
		{in: "ftp://100.64.0.1", err: true},
		{in: "not a url", err: true},
	}
	for _, tc := range cases {
		u, err := parseUpstream(tc.in)
		if tc.err {
			if err == nil {
				t.Errorf("parseUpstream(%q) = %v, want error", tc.in, u)
			}
			continue
		}
		if err != nil {
			t.Errorf("parseUpstream(%q): %v", tc.in, err)
			continue
		}
		if u.Scheme != tc.scheme || u.Host != tc.host || u.Path != "" {
			t.Errorf("parseUpstream(%q) = %s %s", tc.in, u.Scheme, u.Host)
		}
	}
}

func TestProxy_ForwardsUpgrade(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hj, ok := w.(http.Hijacker)
		if !ok {
			t.Fatal("no hijack")
		}
		conn, buf, err := hj.Hijack()
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		if _, err := buf.WriteString("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n"); err != nil {
			t.Fatal(err)
		}
		if err := buf.Flush(); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, 4)
		if _, err := io.ReadFull(buf, got); err != nil {
			t.Fatal(err)
		}
		if string(got) != "ping" {
			t.Fatalf("upgrade payload = %q", got)
		}
		if _, err := buf.WriteString("pong"); err != nil {
			t.Fatal(err)
		}
		if err := buf.Flush(); err != nil {
			t.Fatal(err)
		}
	}))
	t.Cleanup(backend.Close)

	port, token, err := Start(Config{
		Upstream: "http://100.64.0.2",
		Dial: func(context.Context, string, string) (net.Conn, error) {
			return net.Dial("tcp", backend.Listener.Addr().String())
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Stop() })

	req, err := http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set(TokenHeader, token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	rw, ok := resp.Body.(io.ReadWriter)
	if !ok {
		t.Fatalf("body type %T", resp.Body)
	}
	if _, err := rw.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 4)
	if _, err := io.ReadFull(rw, got); err != nil {
		t.Fatal(err)
	}
	if string(got) != "pong" {
		t.Fatalf("pong = %q", got)
	}
}

func TestProxy_RejectsMissingTokenWrongTokenAndForeignHost(t *testing.T) {
	dialed := 0
	noDial := func(context.Context, string, string) (net.Conn, error) {
		dialed++
		return nil, io.EOF
	}
	port, token, err := Start(Config{Upstream: "http://100.64.0.3", Dial: noDial})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Stop() })
	if len(token) != 64 || Token() != token {
		t.Fatalf("token = %q, Token() = %q", token, Token())
	}

	addr := "127.0.0.1:" + strconv.Itoa(port)
	cases := []struct {
		name, host, token string
	}{
		{name: "missing token", host: addr},
		{name: "wrong token", host: addr, token: strings.Repeat("0", 64)},
		{name: "foreign host", host: "rebind.example:" + strconv.Itoa(port), token: token},
		{name: "localhost", host: "localhost:" + strconv.Itoa(port), token: token},
		{name: "no port", host: "127.0.0.1", token: token},
	}
	for _, tc := range cases {
		req, err := http.NewRequest(http.MethodGet, "http://"+addr+"/api/v1/version", nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Host = tc.host
		if tc.token != "" {
			req.Header.Set(TokenHeader, tc.token)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden {
			t.Errorf("%s: status = %d, want 403", tc.name, resp.StatusCode)
		}
	}
	if dialed != 0 {
		t.Fatalf("a rejected request dialed the upstream %d times", dialed)
	}

	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	if Token() != "" {
		t.Fatal("the token outlived the proxy")
	}
	if _, next, err := Start(Config{Upstream: "http://100.64.0.3", Dial: noDial}); err != nil || next == token {
		t.Fatalf("restart: token reused %v, err %v", next == token, err)
	}
}

// TestUpNode_DisablesLogUploadBeforeNode verifies upNode turns off the
// networking library's diagnostic log upload before it builds a node, so a
// phone sends nothing to the library vendor (#3786). The config is rejected,
// so the node is never built and the switch must already be set.
func TestUpNode_DisablesLogUploadBeforeNode(t *testing.T) {
	envknob.SetenvForTest(t, "TS_NO_LOGS_NO_SUPPORT", "")
	if _, _, err := upNode(context.Background(), Config{}); err == nil {
		t.Fatal("upNode(Config{}) = nil error; want the missing-field error")
	}
	if !envknob.NoLogsNoSupport() {
		t.Fatal("NoLogsNoSupport() = false after upNode; want log upload off before the node is built")
	}
}

// shortTunnelTimeouts shortens the proxy's tunnel bounds for one test.
func shortTunnelTimeouts(t *testing.T, dial, header time.Duration) {
	t.Helper()
	prevDial, prevHeader := tunnelDialTimeout, responseHeaderTimeout
	tunnelDialTimeout, responseHeaderTimeout = dial, header
	t.Cleanup(func() { tunnelDialTimeout, responseHeaderTimeout = prevDial, prevHeader })
}

// proxyGet sends one tokened GET through the proxy on port and times it.
func proxyGet(t *testing.T, port int, token string) (*http.Response, time.Duration) {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/files", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set(TokenHeader, token)
	start := time.Now()
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp, time.Since(start)
}

// TestProxy_BoundsTunnelDial verifies a dial that never completes ends at the
// dial bound with a 504 the app can tell from the upstream's own answers (#3884).
func TestProxy_BoundsTunnelDial(t *testing.T) {
	shortTunnelTimeouts(t, 100*time.Millisecond, 5*time.Second)
	hang := func(ctx context.Context, _, _ string) (net.Conn, error) {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(10 * time.Second):
			return nil, io.EOF
		}
	}
	port, token, err := Start(Config{Upstream: "http://100.64.0.4", Dial: hang})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Stop() })

	resp, took := proxyGet(t, port, token)
	if took > 3*time.Second {
		t.Fatalf("a hung dial took %v", took)
	}
	if resp.StatusCode != http.StatusGatewayTimeout || resp.Header.Get(UnavailableHeader) != "timeout" {
		t.Fatalf("status %d, %s = %q", resp.StatusCode, UnavailableHeader, resp.Header.Get(UnavailableHeader))
	}
}

// TestProxy_RefusedDialIsUnreachable verifies a dial that fails at once is a
// 502 marked unreachable, not a bare 502 that reads as the upstream's (#3884).
func TestProxy_RefusedDialIsUnreachable(t *testing.T) {
	refuse := func(context.Context, string, string) (net.Conn, error) {
		return nil, errors.New("no route")
	}
	port, token, err := Start(Config{Upstream: "http://100.64.0.5", Dial: refuse})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Stop() })

	resp, _ := proxyGet(t, port, token)
	if resp.StatusCode != http.StatusBadGateway || resp.Header.Get(UnavailableHeader) != "unreachable" {
		t.Fatalf("status %d, %s = %q", resp.StatusCode, UnavailableHeader, resp.Header.Get(UnavailableHeader))
	}
}

// TestProxy_BoundsResponseHeaderWaitNotBody verifies an upstream that accepts the
// connection and never answers is cut off at the header bound, while one that
// answers at once and then streams a body for longer than that bound is not
// (#3884). An upstream error keeps no unavailable header.
func TestProxy_BoundsResponseHeaderWaitNotBody(t *testing.T) {
	const bound = 200 * time.Millisecond
	shortTunnelTimeouts(t, 5*time.Second, bound)
	release := make(chan struct{})
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v1/files":
			<-release
		case "/api/v1/stream":
			w.WriteHeader(http.StatusOK)
			for i := 0; i < 5; i++ {
				_, _ = w.Write([]byte("chunk"))
				w.(http.Flusher).Flush()
				time.Sleep(bound)
			}
		default:
			w.WriteHeader(http.StatusBadGateway)
		}
	}))
	t.Cleanup(backend.Close)
	t.Cleanup(func() { close(release) })

	port, token, err := Start(Config{
		Upstream: "http://100.64.0.6",
		Dial: func(context.Context, string, string) (net.Conn, error) {
			return net.Dial("tcp", backend.Listener.Addr().String())
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Stop() })

	resp, took := proxyGet(t, port, token)
	if took > 3*time.Second {
		t.Fatalf("a silent upstream held the request %v", took)
	}
	if resp.StatusCode != http.StatusGatewayTimeout || resp.Header.Get(UnavailableHeader) != "timeout" {
		t.Fatalf("silent: status %d, %s = %q", resp.StatusCode, UnavailableHeader, resp.Header.Get(UnavailableHeader))
	}

	req, err := http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/stream", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set(TokenHeader, token)
	stream, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(stream.Body)
	stream.Body.Close()
	if err != nil || string(got) != strings.Repeat("chunk", 5) {
		t.Fatalf("slow body = %q, err %v", got, err)
	}

	req, err = http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/v1/broken", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set(TokenHeader, token)
	upstream, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	upstream.Body.Close()
	if upstream.StatusCode != http.StatusBadGateway || upstream.Header.Get(UnavailableHeader) != "" {
		t.Fatalf("the upstream's own 502 came back as %d with %q", upstream.StatusCode, upstream.Header.Get(UnavailableHeader))
	}
}

func TestPrepareStateDir_EnforcesOwnerOnlyPermissions(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	stateDir := filepath.Join(root, "tsnet", "state")
	subDir := filepath.Join(stateDir, "certs")
	if err := os.MkdirAll(subDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(stateDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(subDir, 0o755); err != nil {
		t.Fatal(err)
	}
	stateFile := filepath.Join(stateDir, "tailscaled.state")
	if err := os.WriteFile(stateFile, []byte("{}"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(stateFile, 0o644); err != nil {
		t.Fatal(err)
	}
	nestedFile := filepath.Join(subDir, "cert.pem")
	if err := os.WriteFile(nestedFile, []byte("pem"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(nestedFile, 0o644); err != nil {
		t.Fatal(err)
	}

	if err := prepareStateDir(stateDir); err != nil {
		t.Fatalf("prepareStateDir: %v", err)
	}
	if runtime.GOOS == "windows" {
		return
	}
	for _, tc := range []struct {
		path string
		want os.FileMode
	}{
		{stateDir, 0o700},
		{subDir, 0o700},
		{stateFile, 0o600},
		{nestedFile, 0o600},
	} {
		info, err := os.Stat(tc.path)
		if err != nil {
			t.Fatalf("stat %s: %v", tc.path, err)
		}
		if got := info.Mode().Perm(); got != tc.want {
			t.Errorf("%s mode = %04o, want %04o", tc.path, got, tc.want)
		}
	}
}
