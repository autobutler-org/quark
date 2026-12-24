package auth

import (
	"context"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
)

func TestDevicePasswordsAPI(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	_, adminSetup := testkit.CreateAdmin(t, database, "alice", "alice-pw", nil)
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pw")
	bobLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pw"),
	})
	if err != nil {
		t.Fatalf("bob login: %v", err)
	}

	router := NewRouter(Deps{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{}),
	})
	engine := testkit.NewAuthEngine(t, middleware.Config{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{}),
	}, router)

	// HTTP Basic auth is refused (requires an interactive session).
	req := httptest.NewRequest(http.MethodGet, "/api/v0/auth/device-passwords", nil)
	req.Header.Set("Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte("alice:"+dbtest.AuthKey("alice-pw"))))
	w := testkit.Serve(engine, req)
	if w.Code != http.StatusForbidden {
		t.Fatalf("Basic GET status = %d, want 403 (%s)", w.Code, w.Body.String())
	}

	// Wrong authKey is 403; raw password is 426.
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", adminSetup.SessionToken, map[string]string{
		"label":    "Paperwhite",
		"password": dbtest.AuthKey("wrong"),
	})
	if w.Code != http.StatusForbidden {
		t.Fatalf("wrong authKey status = %d, want 403", w.Code)
	}
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", adminSetup.SessionToken, map[string]string{
		"label":    "Paperwhite",
		"password": "raw-password",
	})
	if w.Code != http.StatusUpgradeRequired {
		t.Fatalf("raw password status = %d, want 426", w.Code)
	}

	// Valid creation returns 201 with one-time password and default scope books:opds.
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", adminSetup.SessionToken, map[string]string{
		"label":    "Paperwhite",
		"password": dbtest.AuthKey("alice-pw"),
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create status = %d, want 201 (%s)", w.Code, w.Body.String())
	}
	created := testkit.DecodeJSON[createDevicePasswordResponse](t, w)
	if created.ID <= 0 || created.Label != "Paperwhite" || created.Scope != authutil.ScopeBooksOPDS || created.Password == "" {
		t.Fatalf("created = %+v", created)
	}

	// List returns metadata only (no secret).
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v0/auth/device-passwords", adminSetup.SessionToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list status = %d, want 200", w.Code)
	}
	if strings.Contains(w.Body.String(), created.Password) {
		t.Fatal("GET /auth/device-passwords leaked the one-time password")
	}
	listed := testkit.DecodeJSON[listDevicePasswordsResponse](t, w)
	if len(listed.DevicePasswords) != 1 || listed.DevicePasswords[0].ID != created.ID {
		t.Fatalf("listed = %+v", listed)
	}

	// Bob cannot see or revoke Alice's device password.
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v0/auth/device-passwords", bobLogin.SessionToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("bob list status = %d, want 200", w.Code)
	}
	bobListed := testkit.DecodeJSON[listDevicePasswordsResponse](t, w)
	if len(bobListed.DevicePasswords) != 0 {
		t.Fatalf("bob saw %d passwords, want 0", len(bobListed.DevicePasswords))
	}
	w = testkit.DoBearer(engine, http.MethodDelete, fmt.Sprintf("/api/v0/auth/device-passwords/%d", created.ID), bobLogin.SessionToken, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("bob delete alice's password = %d, want 404", w.Code)
	}

	// Account without Books app grant cannot create a books:opds password.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: bob.Username,
		Apps:     []string{authutil.AppFiles},
	}); err != nil {
		t.Fatal(err)
	}
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", bobLogin.SessionToken, map[string]string{
		"label":    "Kobo",
		"scope":    authutil.ScopeBooksOPDS,
		"password": dbtest.AuthKey("bob-pw"),
	})
	if w.Code != http.StatusForbidden {
		t.Fatalf("bob without Books grant create = %d, want 403", w.Code)
	}
	for _, koScope := range []string{authutil.ScopeBooksKOReader, authutil.ScopeBooksOPDSAndKOReader} {
		w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", bobLogin.SessionToken, map[string]string{
			"label":    "Kobo",
			"scope":    koScope,
			"password": dbtest.AuthKey("bob-pw"),
		})
		if w.Code != http.StatusForbidden {
			t.Fatalf("bob without Books grant create (%s) = %d, want 403", koScope, w.Code)
		}
	}

	// Alice (with Books grant) can create both books:koreader and combined passwords.
	for _, koScope := range []string{authutil.ScopeBooksKOReader, authutil.ScopeBooksOPDSAndKOReader} {
		w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", adminSetup.SessionToken, map[string]string{
			"label":    "Kobo " + koScope,
			"scope":    koScope,
			"password": dbtest.AuthKey("alice-pw"),
		})
		if w.Code != http.StatusCreated {
			t.Fatalf("alice create (%s) = %d, want 201 (%s)", koScope, w.Code, w.Body.String())
		}
		got := testkit.DecodeJSON[createDevicePasswordResponse](t, w)
		if got.Scope != koScope || got.Password == "" {
			t.Fatalf("created (%s) = %+v", koScope, got)
		}
	}

	// Bob can still create a music:subsonic device password even without the Books grant.
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/device-passwords", bobLogin.SessionToken, map[string]string{
		"label":    "Symfonium",
		"scope":    authutil.ScopeMusicSubsonic,
		"password": dbtest.AuthKey("bob-pw"),
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("bob music:subsonic create = %d, want 201 (%s)", w.Code, w.Body.String())
	}
	bobSub := testkit.DecodeJSON[createDevicePasswordResponse](t, w)
	if bobSub.Scope != authutil.ScopeMusicSubsonic || bobSub.Password == "" {
		t.Fatalf("bobSub = %+v", bobSub)
	}

	// Alice revokes her own password.
	w = testkit.DoBearer(engine, http.MethodDelete, fmt.Sprintf("/api/v0/auth/device-passwords/%d", created.ID), adminSetup.SessionToken, nil)
	if w.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d, want 204", w.Code)
	}
	w = testkit.DoBearer(engine, http.MethodDelete, fmt.Sprintf("/api/v0/auth/device-passwords/%d", created.ID), adminSetup.SessionToken, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("second delete status = %d, want 404", w.Code)
	}
}
