package users_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/users"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

func putLandingApp(t *testing.T, do func(*http.Request) *httptest.ResponseRecorder, body any) *httptest.ResponseRecorder {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPut, "/api/v1/users/me/landing-app", bytes.NewReader(raw))
	req.Header.Set("Content-Type", "application/json")
	return do(req)
}

func TestSetLandingApp_NoDB(t *testing.T) {
	h := newHarness(t)
	w := putLandingApp(t, h.do, map[string]any{"landingApp": "files"})
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("without database = %d, want 500: %s", w.Code, w.Body.String())
	}
}

func TestSetLandingApp_BadJSON_And_UnknownApp(t *testing.T) {
	database := dbtest.NewDB(t)
	bus, _ := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithUser(callerID, "alice"),
		testkit.WithRouter(users.NewRouter(users.Deps{Database: database, EventBus: bus})),
	)
	do := func(req *http.Request) *httptest.ResponseRecorder { return testkit.Serve(engine, req) }

	req := httptest.NewRequest(http.MethodPut, "/api/v1/users/me/landing-app", bytes.NewBufferString("{bad"))
	req.Header.Set("Content-Type", "application/json")
	if w := do(req); w.Code != http.StatusBadRequest {
		t.Errorf("bad JSON = %d, want 400", w.Code)
	}

	if w := putLandingApp(t, do, map[string]any{"landingApp": "radio"}); w.Code != http.StatusBadRequest {
		t.Errorf("unknown app = %d, want 400: %s", w.Code, w.Body.String())
	}
}

func TestSetLandingApp_DB_SetClearAndValidate(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	user := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-password")
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "alice",
		Apps:     []string{authutil.AppFiles, authutil.AppPhotos},
	}); err != nil {
		t.Fatal(err)
	}

	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithUser(user.ID, "alice"),
		testkit.WithRouter(users.NewRouter(users.Deps{Database: database, EventBus: bus})),
	)
	h := harness{engine: engine, events: events}

	// Set a granted app -> 200, saves to DB, emits account_changed.
	w := putLandingApp(t, h.do, map[string]any{"landingApp": "photos"})
	if w.Code != http.StatusOK {
		t.Fatalf("set photos = %d: %s", w.Code, w.Body.String())
	}
	var resp users.SetLandingAppResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.LandingApp == nil || *resp.LandingApp != "photos" {
		t.Errorf("response landingApp = %v, want photos", resp.LandingApp)
	}
	h.expectAccountChanged(t)

	// Not-granted app -> 400, leaves existing value untouched, emits no event.
	w = putLandingApp(t, h.do, map[string]any{"landingApp": "chat"})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("set disallowed chat = %d, want 400: %s", w.Code, w.Body.String())
	}
	select {
	case e := <-h.events:
		t.Errorf("refused PUT published %q", e.Kind)
	default:
	}
	row, err := database.Queries.GetUserByID(ctx, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	if !row.LandingApp.Valid || row.LandingApp.String != "photos" {
		t.Errorf("LandingApp after refused PUT = %+v, want photos", row.LandingApp)
	}

	// Empty string clears to NULL.
	w = putLandingApp(t, h.do, map[string]any{"landingApp": ""})
	if w.Code != http.StatusOK {
		t.Fatalf("clear with empty string = %d: %s", w.Code, w.Body.String())
	}
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if val, ok := raw["landingApp"]; !ok || val != nil {
		t.Errorf("cleared response = %v (present=%v), want explicit null", val, ok)
	}
	h.expectAccountChanged(t)

	// Set again, then clear with null.
	if w := putLandingApp(t, h.do, map[string]any{"landingApp": "files"}); w.Code != http.StatusOK {
		t.Fatalf("set files = %d: %s", w.Code, w.Body.String())
	}
	h.expectAccountChanged(t)
	if w := putLandingApp(t, h.do, map[string]any{"landingApp": nil}); w.Code != http.StatusOK {
		t.Fatalf("clear with null = %d: %s", w.Code, w.Body.String())
	}
	h.expectAccountChanged(t)

	row, err = database.Queries.GetUserByID(ctx, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	if row.LandingApp.Valid {
		t.Errorf("LandingApp after null clear = %+v, want NULL", row.LandingApp)
	}
}

func TestSetPinnedApps_ValidationAndPersistence(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	user := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-password")
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "alice",
		Apps:     []string{authutil.AppFiles, authutil.AppPhotos, authutil.AppChat},
	}); err != nil {
		t.Fatal(err)
	}

	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithUser(user.ID, "alice"),
		testkit.WithRouter(users.NewRouter(users.Deps{Database: database, EventBus: bus})),
	)
	h := harness{engine: engine, events: events}

	// Empty object -> 400.
	if w := putLandingApp(t, h.do, map[string]any{}); w.Code != http.StatusBadRequest {
		t.Fatalf("empty body = %d, want 400: %s", w.Code, w.Body.String())
	}

	// Set ordered pins with duplicates -> 200, deduplicates preserving order, leaves landingApp untouched.
	w := putLandingApp(t, h.do, map[string]any{
		"pinnedApps": []string{"chat", "files", "chat"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("set pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	var resp users.SetLandingAppResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.LandingApp != nil {
		t.Errorf("response landingApp = %v, want nil", resp.LandingApp)
	}
	if !slices.Equal(resp.PinnedApps, []string{"chat", "files"}) {
		t.Errorf("response pinnedApps = %v, want [chat files]", resp.PinnedApps)
	}
	h.expectAccountChanged(t)

	// Setting landingApp alone preserves existing pinnedApps.
	w = putLandingApp(t, h.do, map[string]any{"landingApp": "photos"})
	if w.Code != http.StatusOK {
		t.Fatalf("set landingApp only = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.LandingApp == nil || *resp.LandingApp != "photos" {
		t.Errorf("landingApp = %v, want photos", resp.LandingApp)
	}
	if !slices.Equal(resp.PinnedApps, []string{"chat", "files"}) {
		t.Errorf("pinnedApps after landingApp-only PUT = %v, want [chat files]", resp.PinnedApps)
	}
	h.expectAccountChanged(t)

	// Unknown or ungranted pin -> 400, leaves DB untouched, emits no event.
	for _, bad := range []any{
		[]string{"radio"},
		[]string{"settings"},
		[]string{"files", "vault"},
		"files",
	} {
		w = putLandingApp(t, h.do, map[string]any{"pinnedApps": bad})
		if w.Code != http.StatusBadRequest {
			t.Fatalf("bad pinnedApps %v = %d, want 400: %s", bad, w.Code, w.Body.String())
		}
		select {
		case e := <-h.events:
			t.Errorf("refused PUT %v published %q", bad, e.Kind)
		default:
		}
	}
	row, err := database.Queries.GetUserByID(ctx, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	if row.PinnedApps != `["chat","files"]` {
		t.Errorf("DB PinnedApps after refused PUTs = %q, want [chat,files]", row.PinnedApps)
	}

	// Combined update of landingApp + pinnedApps.
	w = putLandingApp(t, h.do, map[string]any{
		"landingApp": "files",
		"pinnedApps": []string{"photos", "chat"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("combined update = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.LandingApp == nil || *resp.LandingApp != "files" || !slices.Equal(resp.PinnedApps, []string{"photos", "chat"}) {
		t.Errorf("combined response = %+v, want files + [photos chat]", resp)
	}
	h.expectAccountChanged(t)

	// Clear with empty array, then re-set and clear with null.
	w = putLandingApp(t, h.do, map[string]any{"pinnedApps": []string{}})
	if w.Code != http.StatusOK {
		t.Fatalf("clear with [] = %d: %s", w.Code, w.Body.String())
	}
	h.expectAccountChanged(t)

	if w := putLandingApp(t, h.do, map[string]any{"pinnedApps": []string{"photos"}}); w.Code != http.StatusOK {
		t.Fatalf("re-set pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	h.expectAccountChanged(t)
	if w := putLandingApp(t, h.do, map[string]any{"pinnedApps": nil}); w.Code != http.StatusOK {
		t.Fatalf("clear with null = %d: %s", w.Code, w.Body.String())
	}
	h.expectAccountChanged(t)

	row, err = database.Queries.GetUserByID(ctx, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	if row.PinnedApps != "[]" {
		t.Errorf("DB PinnedApps after null clear = %q, want []", row.PinnedApps)
	}
	if !row.LandingApp.Valid || row.LandingApp.String != "files" {
		t.Errorf("DB LandingApp after pinnedApps clear = %+v, want files preserved", row.LandingApp)
	}
}
