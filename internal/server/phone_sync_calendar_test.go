package server

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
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

	admin, err := authutil.Setup(ctx, authutil.SetupParams{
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
	bobTok := createAndLogin("bob", "bob-password", []string{authutil.AppCalendar})
	noCalTok := createAndLogin("guest", "guest-password", []string{})
	adminTok := admin.SessionToken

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

	// 2. Idempotent create with clientUid: 201 then 200 with same ID.
	createBody := `{"title":"Family lunch","start":"2026-12-05T12:00:00Z","end":"2026-12-05T13:00:00Z","household":true,"clientUid":"phone-alice:1"}`
	w := req(http.MethodPost, "/api/v1/calendar/events", aliceTok, createBody)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	var created calendar.EventJSON
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}

	w = req(http.MethodPost, "/api/v1/calendar/events", aliceTok, createBody)
	if w.Code != http.StatusOK {
		t.Fatalf("retry create = %d %s, want 200", w.Code, w.Body.String())
	}
	var retried calendar.EventJSON
	if err := json.Unmarshal(w.Body.Bytes(), &retried); err != nil {
		t.Fatal(err)
	}
	if retried.ID != created.ID || retried.SyncVersion != created.SyncVersion {
		t.Fatalf("retried = %+v, want id=%d syncVersion=%d", retried, created.ID, created.SyncVersion)
	}

	// 3. Initial sync for Bob and Admin sees the household event.
	decodeSync := func(w *httptest.ResponseRecorder) calendar.SyncEventsJSON {
		t.Helper()
		if w.Code != http.StatusOK {
			t.Fatalf("sync status = %d %s, want 200", w.Code, w.Body.String())
		}
		var out calendar.SyncEventsJSON
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
		return out
	}
	bobSync := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync", bobTok, ""))
	adminSync := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?includeEveryone=true&includePrivate=true", adminTok, ""))
	if len(bobSync.Events) != 1 || bobSync.Events[0].ID != created.ID {
		t.Fatalf("bob initial sync = %+v", bobSync)
	}

	// 4. Optimistic concurrency: Alice updates, then Bob's stale update receives 409 with current EventJSON.
	eventPath := fmt.Sprintf("/api/v1/calendar/events/%d", created.ID)
	w = req(http.MethodPut, eventPath, aliceTok, fmt.Sprintf(
		`{"title":"Family lunch at Noon","start":"2026-12-05T12:00:00Z","end":"2026-12-05T13:00:00Z","household":true,"expectedSyncVersion":%d}`,
		created.SyncVersion))
	if w.Code != http.StatusOK {
		t.Fatalf("alice update = %d %s, want 200", w.Code, w.Body.String())
	}
	var updated calendar.EventJSON
	if err := json.Unmarshal(w.Body.Bytes(), &updated); err != nil {
		t.Fatal(err)
	}

	w = req(http.MethodPut, eventPath, bobTok, fmt.Sprintf(
		`{"title":"Bob edit","start":"2026-12-05T12:00:00Z","end":"2026-12-05T13:00:00Z","household":true,"expectedSyncVersion":%d}`,
		created.SyncVersion))
	if w.Code != http.StatusConflict {
		t.Fatalf("bob stale update = %d %s, want 409", w.Code, w.Body.String())
	}
	var conflict calendar.SyncConflictJSON
	if err := json.Unmarshal(w.Body.Bytes(), &conflict); err != nil {
		t.Fatal(err)
	}
	if conflict.Event.Title != "Family lunch at Noon" || conflict.Event.SyncVersion != updated.SyncVersion {
		t.Errorf("conflict = %+v, want live event at syncVersion %d", conflict, updated.SyncVersion)
	}

	// 5. Alice flips event to private (must clear household first) -> Bob and Admin see it in removedIds, never in events.
	w = req(http.MethodPut, eventPath, aliceTok, fmt.Sprintf(
		`{"title":"Alice private lunch","start":"2026-12-05T12:00:00Z","end":"2026-12-05T13:00:00Z","household":false,"private":true,"expectedSyncVersion":%d}`,
		updated.SyncVersion))
	if w.Code != http.StatusOK {
		t.Fatalf("alice flip private = %d %s, want 200", w.Code, w.Body.String())
	}
	bobAfterPrivate := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?cursor="+bobSync.Cursor, bobTok, ""))
	if len(bobAfterPrivate.Events) != 0 || !slices.Equal(bobAfterPrivate.RemovedIDs, []int64{created.ID}) {
		t.Errorf("bob after private flip = %+v, want removedIds=[%d]", bobAfterPrivate, created.ID)
	}
	adminAfterPrivate := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?includeEveryone=true&includePrivate=true&cursor="+adminSync.Cursor, adminTok, ""))
	if len(adminAfterPrivate.Events) != 0 || !slices.Equal(adminAfterPrivate.RemovedIDs, []int64{created.ID}) {
		t.Errorf("admin after private flip = %+v, want removedIds=[%d]", adminAfterPrivate, created.ID)
	}

	// 6. Soft-delete and restore round-trip visible to Alice (owner) via delta sync, invisible to Bob/Admin.
	aliceSync := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?includePrivate=true", aliceTok, ""))
	if len(aliceSync.Events) != 1 || !aliceSync.Events[0].Private {
		t.Fatalf("alice initial includePrivate = %+v", aliceSync)
	}
	if w := req(http.MethodDelete, eventPath, aliceTok, ""); w.Code != http.StatusNoContent {
		t.Fatalf("alice delete = %d", w.Code)
	}
	aliceAfterDel := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?includePrivate=true&cursor="+aliceSync.Cursor, aliceTok, ""))
	if len(aliceAfterDel.Events) != 0 || !slices.Equal(aliceAfterDel.RemovedIDs, []int64{created.ID}) {
		t.Errorf("alice after delete = %+v, want removedIds=[%d]", aliceAfterDel, created.ID)
	}
	if w := req(http.MethodPost, eventPath+"/restore", aliceTok, ""); w.Code != http.StatusOK {
		t.Fatalf("alice restore = %d %s", w.Code, w.Body.String())
	}
	aliceAfterRestore := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?includePrivate=true&cursor="+aliceAfterDel.Cursor, aliceTok, ""))
	if len(aliceAfterRestore.Events) != 1 || aliceAfterRestore.Events[0].ID != created.ID || len(aliceAfterRestore.RemovedIDs) != 0 {
		t.Errorf("alice after restore = %+v, want restored private event", aliceAfterRestore)
	}
	bobAfterRestore := decodeSync(req(http.MethodGet, "/api/v1/calendar/sync?cursor="+bobAfterPrivate.Cursor, bobTok, ""))
	if len(bobAfterRestore.Events) != 0 || len(bobAfterRestore.RemovedIDs) != 0 {
		t.Errorf("bob saw alice's private delete/restore: %+v", bobAfterRestore)
	}
}
