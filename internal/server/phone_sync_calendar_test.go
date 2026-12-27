package server

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

func TestCalendarPhoneSync_EndToEnd(t *testing.T) {
	t.Setenv("HOME", t.TempDir())

	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	ctx := context.Background()

	_, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "admin",
		AuthKey:    dbtest.AuthKey("admin-password"),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}
	createAndLogin := func(username, password string, apps []string) string {
		t.Helper()
		hash, err := authutil.HashKey(dbtest.AuthKey(password))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
			Username: username, AuthKeyHash: hash,
		}); err != nil {
			t.Fatalf("CreateUser %s: %v", username, err)
		}
		if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
			Database: database,
			Username: username,
			Apps:     apps,
		}); err != nil {
			t.Fatalf("SetUserApps %s: %v", username, err)
		}
		res, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
			Username: username,
			AuthKey:  dbtest.AuthKey(password),
		})
		if err != nil {
			t.Fatalf("Login %s: %v", username, err)
		}
		return res.SessionToken
	}
	aliceTok := createAndLogin("alice", "alice-password", []string{authutil.AppCalendar})
	noCalTok := createAndLogin("guest", "guest-password", []string{})

	// Create a display session token to verify /calendar/sync refuses photo-frame sessions.
	adminUser, err := database.Queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername admin: %v", err)
	}
	displayTok, err := authutil.NewDisplaySession(ctx, database.Queries, adminUser.ID)
	if err != nil {
		t.Fatalf("NewDisplaySession: %v", err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.Settings = settings
	deps.EventBus = eventbus.New()

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)
	t.Cleanup(deps.Background.Wait)

	req := func(method, path, token, body string) *httptest.ResponseRecorder {
		var r io.Reader
		if body != "" {
			r = strings.NewReader(body)
		}
		httpReq := httptest.NewRequest(method, path, r)
		if token != "" {
			httpReq.Header.Set("Authorization", "Bearer "+token)
		}
		if body != "" {
			httpReq.Header.Set("Content-Type", "application/json")
		}
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, httpReq)
		return rec
	}

	// 1. Auth gating: unauthenticated -> 401, display session -> 403, account without calendar app -> 403.
	if w := req(http.MethodGet, "/api/v1/calendar/sync", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET /calendar/sync = %d, want 401", w.Code)
	}
	if w := req(http.MethodGet, "/api/v1/calendar/sync", displayTok, ""); w.Code != http.StatusForbidden {
		t.Fatalf("display GET /calendar/sync = %d, want 403", w.Code)
	}
	if w := req(http.MethodGet, "/api/v1/calendar/sync", noCalTok, ""); w.Code != http.StatusForbidden {
		t.Fatalf("no-calendar-app GET /calendar/sync = %d, want 403", w.Code)
	}

	// 2. Happy-path smoke check through the full server router: create and sync.
	createBody := `{"title":"Family lunch","start":"2026-12-05T12:00:00Z","end":"2026-12-05T13:00:00Z","household":true,"clientUid":"phone-alice:1"}`
	w := req(http.MethodPost, "/api/v1/calendar/events", aliceTok, createBody)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	var created calendar.EventJSON
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	w = req(http.MethodGet, "/api/v1/calendar/sync", aliceTok, "")
	if w.Code != http.StatusOK {
		t.Fatalf("sync = %d %s, want 200", w.Code, w.Body.String())
	}
	var synced calendar.SyncEventsJSON
	if err := json.Unmarshal(w.Body.Bytes(), &synced); err != nil {
		t.Fatal(err)
	}
	if len(synced.Events) != 1 || synced.Events[0].ID != created.ID {
		t.Fatalf("alice sync = %+v, want created event %d", synced, created.ID)
	}
}
