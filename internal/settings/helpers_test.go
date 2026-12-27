package settings

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// mockTailscaled is an in-process mock of tailscaled's Unix-socket LocalAPI
// server for unit tests.
type mockTailscaled struct {
	socketPath string

	mu          sync.Mutex
	status      localStatus
	statusErr   int
	prefsErr    int
	startErr    int
	logoutErr   int
	restunErr   int
	prefsPatch  []localPrefsPatch
	startOpts   []localStartOptions
	logoutCalls int
	loginCalls  int
	onLogin     func()
	restunCalls int
	hosts       []string
	secHeaders  []string
	onStart     func(opts localStartOptions)
}

func startMockTailscaled(t *testing.T, initial localStatus) *mockTailscaled {
	t.Helper()
	// Keep the socket path short to stay under macOS's 104-byte sun_path limit.
	dir, err := os.MkdirTemp("/tmp", "qk-ts-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })

	sockPath := filepath.Join(dir, "ts.sock")
	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		t.Fatalf("listen unix %s: %v", sockPath, err)
	}

	m := &mockTailscaled{
		socketPath: sockPath,
		status:     initial,
	}
	srv := &http.Server{Handler: http.HandlerFunc(m.serveHTTP)}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() {
		_ = srv.Close()
		_ = ln.Close()
	})
	return m
}

func (m *mockTailscaled) setStatus(st localStatus) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status = st
}

func (m *mockTailscaled) serveHTTP(w http.ResponseWriter, r *http.Request) {
	m.mu.Lock()
	m.hosts = append(m.hosts, r.Host)
	m.secHeaders = append(m.secHeaders, r.Header.Get("Sec-Tailscale"))
	m.mu.Unlock()

	if r.Host != localAPIHost {
		http.Error(w, "invalid host", http.StatusForbidden)
		return
	}
	if r.Header.Get("Sec-Tailscale") != "localapi" {
		http.Error(w, "missing Sec-Tailscale header", http.StatusForbidden)
		return
	}

	switch r.URL.Path {
	case "/localapi/v0/status":
		m.mu.Lock()
		code := m.statusErr
		st := m.status
		m.mu.Unlock()
		if code != 0 {
			http.Error(w, "status error", code)
			return
		}
		if r.URL.Query().Get("peers") == "false" {
			st.Peer = nil
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(st)

	case "/localapi/v0/prefs":
		if r.Method != http.MethodPatch {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var patch localPrefsPatch
		if err := json.NewDecoder(r.Body).Decode(&patch); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		m.mu.Lock()
		m.prefsPatch = append(m.prefsPatch, patch)
		code := m.prefsErr
		m.mu.Unlock()
		if code != 0 {
			http.Error(w, "prefs error", code)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{}`))

	case "/localapi/v0/start":
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var opts localStartOptions
		if err := json.NewDecoder(r.Body).Decode(&opts); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		m.mu.Lock()
		m.startOpts = append(m.startOpts, opts)
		code := m.startErr
		cb := m.onStart
		m.mu.Unlock()
		if code != 0 {
			http.Error(w, "start error", code)
			return
		}
		if cb != nil {
			cb(opts)
		}
		w.WriteHeader(http.StatusNoContent)

	case "/localapi/v0/login-interactive":
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		m.mu.Lock()
		m.loginCalls++
		cb := m.onLogin
		m.mu.Unlock()
		if cb != nil {
			cb()
		}
		w.WriteHeader(http.StatusNoContent)

	case "/localapi/v0/logout":
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		m.mu.Lock()
		m.logoutCalls++
		code := m.logoutErr
		if code == 0 {
			m.status.BackendState = stateStopped
			m.status.HaveNodeKey = false
		}
		m.mu.Unlock()
		if code != 0 {
			http.Error(w, "logout error", code)
			return
		}
		w.WriteHeader(http.StatusNoContent)

	case "/localapi/v0/debug":
		if r.Method != http.MethodPost || r.URL.Query().Get("action") != "restun" {
			http.Error(w, "bad debug action", http.StatusBadRequest)
			return
		}
		m.mu.Lock()
		m.restunCalls++
		code := m.restunErr
		m.mu.Unlock()
		if code != 0 {
			http.Error(w, "restun error", code)
			return
		}
		w.WriteHeader(http.StatusOK)

	default:
		http.NotFound(w, r)
	}
}

// TestLocalAPIClient_HeadersAndEndpoints verifies that every LocalAPI call sets
// Host: local-tailscaled.sock and Sec-Tailscale: localapi and talks over the
// Unix socket.
func TestLocalAPIClient_HeadersAndEndpoints(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
	})
	client := newLocalAPIClient(mock.socketPath)
	ctx := context.Background()

	st, err := client.StatusWithoutPeers(ctx)
	if err != nil {
		t.Fatalf("StatusWithoutPeers: %v", err)
	}
	if st.BackendState != stateRunning || !st.HaveNodeKey {
		t.Fatalf("status = %+v; want Running with HaveNodeKey", st)
	}
	if err := client.EditPrefs(ctx, localPrefsPatch{ControlURL: "https://hs.example", ControlURLSet: true}); err != nil {
		t.Fatalf("EditPrefs: %v", err)
	}
	if err := client.Start(ctx, "tskey-123"); err != nil {
		t.Fatalf("Start: %v", err)
	}
	if err := client.ReSTUN(ctx); err != nil {
		t.Fatalf("ReSTUN: %v", err)
	}
	if err := client.Logout(ctx); err != nil {
		t.Fatalf("Logout: %v", err)
	}

	mock.mu.Lock()
	defer mock.mu.Unlock()
	if len(mock.hosts) != 5 {
		t.Fatalf("recorded %d requests; want 5", len(mock.hosts))
	}
	for i, h := range mock.hosts {
		if h != localAPIHost {
			t.Errorf("request %d Host = %q; want %q", i, h, localAPIHost)
		}
		if mock.secHeaders[i] != "localapi" {
			t.Errorf("request %d Sec-Tailscale = %q; want localapi", i, mock.secHeaders[i])
		}
	}
	if mock.restunCalls != 1 || mock.logoutCalls != 1 {
		t.Errorf("restunCalls=%d logoutCalls=%d; want 1, 1", mock.restunCalls, mock.logoutCalls)
	}
}

// TestLocalAPIClient_UnreachableSocket verifies a missing Unix socket returns a
// clear socketUnavailableError that satisfies isSocketNotRunning.
func TestLocalAPIClient_UnreachableSocket(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "does-not-exist.sock")
	client := newLocalAPIClient(missing)
	_, err := client.Status(context.Background())
	if err == nil {
		t.Fatal("Status() = nil; want socket error")
	}
	if !isSocketNotRunning(err) {
		t.Errorf("isSocketNotRunning(%v) = false; want true", err)
	}
	var unavailable *socketUnavailableError
	if !errors.As(err, &unavailable) || !strings.Contains(err.Error(), missing) {
		t.Errorf("err = %v; want socketUnavailableError naming %q", err, missing)
	}
}

// TestLocalAPIClient_HTTPError verifies non-2xx responses from tailscaled are
// surfaced with their status code and body.
func TestLocalAPIClient_HTTPError(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{BackendState: stateStopped})
	mock.mu.Lock()
	mock.statusErr = http.StatusForbidden
	mock.mu.Unlock()

	client := newLocalAPIClient(mock.socketPath)
	_, err := client.Status(context.Background())
	if err == nil || !strings.Contains(err.Error(), "403") {
		t.Fatalf("Status() = %v; want HTTP 403 error", err)
	}
	if isSocketNotRunning(err) {
		t.Error("isSocketNotRunning() = true for HTTP 403; want false")
	}
}
