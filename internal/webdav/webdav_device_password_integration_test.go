package webdav_test

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/webdav"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestWebDAVDevicePasswordSignIn drives the production credential path
// (#5438): a device password minted by POST /auth/device-passwords signs in to
// /dav/ over TLS with the scope it was created for, a password of another
// protocol's scope never does, and a revoked one answers 401 without counting
// against the sign-in lockout.
func TestWebDAVDevicePasswordSignIn(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t)
	settingsStore := settingsutil.NewStore(database.Queries)
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:      database,
		PairThreshold: 3,
		BaseLockout:   30 * time.Second,
	})
	bus, _ := testkit.NewEventBus(t)

	testkit.CreateAdmin(t, database, "admin", "admin-secret-pw", storage.Files)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-secret-pw")
	testkit.CreateUserWithAuthKey(t, database, "bob", "bob-secret-pw")
	if err := storage.Files.MkdirAll(ctx, "users/alice"); err != nil {
		t.Fatalf("mkdir home: %v", err)
	}
	testkit.GrantPathAccess(t, database, alice.ID, "users/alice", accessutil.Owner)
	// Bob keeps every app but Files, so he may not mint a network drive password.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{authutil.AppBooks},
	}); err != nil {
		t.Fatalf("SetUserApps: %v", err)
	}
	login := func(username, password string) string {
		t.Helper()
		result, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
			Username: username,
			AuthKey:  dbtest.AuthKey(password),
		})
		if err != nil {
			t.Fatalf("login %s: %v", username, err)
		}
		return result.SessionToken
	}
	aliceToken := login("alice", "alice-secret-pw")
	bobToken := login("bob", "bob-secret-pw")

	var background sync.WaitGroup
	deps := webdav.Deps{
		Background:   &background,
		Credentials:  webdav.NewDevicePasswordVerifier(database.Queries),
		Database:     database,
		EventBus:     bus,
		LANAddresses: func() []string { return []string{"quark.local", "192.168.1.20"} },
		Locks:        webdav.NewLockManager(),
		LoginGuard:   guard,
		RemoteURL:    func() string { return "https://quark.example.ts.net/" },
		Settings:     settingsStore,
		Storage:      storage.Service,
		VFSRegistry:  storage.Registry,
	}
	limiter := ratelimitutil.NewWithRate(1000, 1000)
	engine := testkit.NewAuthEngine(t, middleware.Config{
		Database:        database,
		AuthRateLimiter: limiter,
		LoginGuard:      guard,
		Background:      &background,
	}, auth.NewRouter(auth.Deps{
		Database:        database,
		AuthRateLimiter: limiter,
		LoginGuard:      guard,
	}), webdav.NewRouter(deps))
	webdav.Register(engine, deps)
	server := httptest.NewTLSServer(engine)
	t.Cleanup(server.Close)

	dav := func(method, path, user, pass, body string) (int, string) {
		t.Helper()
		req, err := http.NewRequest(method, server.URL+path, strings.NewReader(body))
		if err != nil {
			t.Fatalf("NewRequest: %v", err)
		}
		req.SetBasicAuth(user, pass)
		resp, err := server.Client().Do(req)
		if err != nil {
			t.Fatalf("%s %s: %v", method, path, err)
		}
		defer resp.Body.Close()
		got, err := io.ReadAll(resp.Body)
		if err != nil {
			t.Fatalf("read %s %s: %v", method, path, err)
		}
		return resp.StatusCode, string(got)
	}
	type created struct {
		ID       int64  `json:"id"`
		Scope    string `json:"scope"`
		Password string `json:"password"`
	}
	mint := func(token, password, scope string) (int, created) {
		t.Helper()
		w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/device-passwords", token, map[string]string{
			"label":    "MacBook",
			"scope":    scope,
			"password": dbtest.AuthKey(password),
		})
		if w.Code != http.StatusCreated {
			return w.Code, created{}
		}
		return w.Code, testkit.DecodeJSON[created](t, w)
	}

	// The setup info reports the switch, the caller's mount paths and the
	// https addresses, before and after an admin turns the drive on.
	info := func() webdav.SetupInfo {
		t.Helper()
		w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/webdav/info", aliceToken, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /webdav/info = %d: %s", w.Code, w.Body.String())
		}
		return testkit.DecodeJSON[webdav.SetupInfo](t, w)
	}
	got := info()
	if got.Enabled || got.Username != "alice" || got.FilesPath != "/dav/files/" || got.HomePath != "/dav/files/users/alice/" ||
		got.ReadScope != authutil.ScopeDAVRead || got.ReadWriteScope != authutil.ScopeDAVReadWrite || len(got.Drives) != 0 {
		t.Fatalf("setup info = %+v", got)
	}
	wantAddresses := []webdav.MountAddress{
		{Kind: "local", Label: "Home Wi-Fi", Origin: "https://quark.local"},
		{Kind: "lan", Label: "Home Wi-Fi (IP address)", Origin: "https://192.168.1.20"},
		{Kind: "remote", Label: "Remote access", Origin: "https://quark.example.ts.net"},
	}
	if fmt.Sprint(got.Addresses) != fmt.Sprint(wantAddresses) {
		t.Errorf("addresses = %+v, want %+v", got.Addresses, wantAddresses)
	}

	_, readWrite := mint(aliceToken, "alice-secret-pw", authutil.ScopeDAVReadWrite)
	_, readOnly := mint(aliceToken, "alice-secret-pw", authutil.ScopeDAVRead)
	_, opds := mint(aliceToken, "alice-secret-pw", authutil.ScopeBooksOPDS)
	if readWrite.Scope != authutil.ScopeDAVReadWrite || readOnly.Scope != authutil.ScopeDAVRead || opds.Password == "" {
		t.Fatalf("minted read-write=%+v read-only=%+v opds=%+v", readWrite, readOnly, opds)
	}
	if code, _ := mint(bobToken, "bob-secret-pw", authutil.ScopeDAVRead); code != http.StatusForbidden {
		t.Errorf("minting without the Files app = %d, want 403", code)
	}

	const file = "/dav/files/users/alice/note.txt"
	if code, _ := dav(http.MethodPut, file, "alice", readWrite.Password, "hello"); code != http.StatusNotFound {
		t.Fatalf("PUT while the drive is off = %d, want 404", code)
	}
	if err := settingsStore.SetNetworkDriveEnabled(true); err != nil {
		t.Fatalf("SetNetworkDriveEnabled: %v", err)
	}
	if !info().Enabled {
		t.Error("setup info reads off after the drive was turned on")
	}

	if code, _ := dav(http.MethodPut, file, "alice", readWrite.Password, "hello"); code != http.StatusCreated {
		t.Fatalf("PUT with a read-write password = %d, want 201", code)
	}
	if code, body := dav(http.MethodGet, file, "alice", readOnly.Password, ""); code != http.StatusOK || body != "hello" {
		t.Fatalf("GET with a read-only password = %d %q, want 200 hello", code, body)
	}
	if code, _ := dav(http.MethodPut, file, "alice", readOnly.Password, "nope"); code != http.StatusForbidden {
		t.Errorf("PUT with a read-only password = %d, want 403", code)
	}
	// What a person types: lowercase, no dashes, and their name in capitals.
	typed := strings.ToLower(strings.ReplaceAll(readWrite.Password, "-", ""))
	if code, _ := dav(http.MethodGet, file, "Alice", typed, ""); code != http.StatusOK {
		t.Errorf("GET with the password typed plainly = %d, want 200", code)
	}

	// A reading app password and the account's own auth key never open /dav/.
	if code, _ := dav(http.MethodGet, file, "alice", opds.Password, ""); code != http.StatusUnauthorized {
		t.Errorf("GET with a books:opds password = %d, want 401", code)
	}
	if code, _ := dav(http.MethodGet, file, "alice", dbtest.AuthKey("alice-secret-pw"), ""); code != http.StatusUnauthorized {
		t.Errorf("GET with the auth key = %d, want 401", code)
	}
	// Another account's name with Alice's password is a miss.
	if code, _ := dav(http.MethodGet, file, "bob", readWrite.Password, ""); code != http.StatusUnauthorized {
		t.Errorf("GET as bob with alice's password = %d, want 401", code)
	}

	// Revoking takes effect on the next request. A stale mount retrying the
	// revoked password past the lockout threshold never locks the account.
	w := testkit.DoBearer(engine, http.MethodDelete, fmt.Sprintf("/api/v1/auth/device-passwords/%d", readWrite.ID), aliceToken, nil)
	if w.Code != http.StatusNoContent {
		t.Fatalf("revoke = %d: %s", w.Code, w.Body.String())
	}
	for i := range 6 {
		if code, _ := dav(http.MethodGet, file, "alice", readWrite.Password, ""); code != http.StatusUnauthorized {
			t.Fatalf("GET %d with the revoked password = %d, want 401", i, code)
		}
	}
	if code, _ := dav(http.MethodGet, file, "alice", readOnly.Password, ""); code != http.StatusOK {
		t.Errorf("GET with the surviving password after revoked retries = %d, want 200", code)
	}
}
