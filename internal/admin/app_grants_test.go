package admin_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

func (h adminHarness) putJSON(path string, body any) *httptest.ResponseRecorder {
	raw, _ := json.Marshal(body)
	req := httptest.NewRequest(http.MethodPut, path, bytes.NewReader(raw))
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func TestCreateUser_AppGrants(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	key := dbtest.AuthKey("initial-password")

	// Omitted apps defaults to all 9 grantable apps.
	w := h.postJSON("/api/v0/admin/users", map[string]any{"username": "full", "authKey": key})
	if w.Code != http.StatusCreated {
		t.Fatalf("create full = %d: %s", w.Code, w.Body.String())
	}
	var created struct {
		ID   int64    `json:"id"`
		Apps []string `json:"apps"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(created.Apps, authutil.AllApps()) {
		t.Errorf("omitted apps = %v, want %v", created.Apps, authutil.AllApps())
	}

	// Explicit subset without files still creates the user's home folder (#4116).
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username": "chatter",
		"authKey":  key,
		"apps":     []string{"vault", "chat", "chat"},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create chatter = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if want := []string{"chat", "vault"}; !slices.Equal(created.Apps, want) {
		t.Errorf("chatter apps = %v, want %v", created.Apps, want)
	}
	if info, err := h.files.Stat(ctx, "users/chatter"); err != nil || !info.IsDir {
		t.Errorf("chatter home folder missing without files grant: %v", err)
	}

	// Empty array grants no apps and still creates home.
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username": "restricted",
		"authKey":  key,
		"apps":     []string{},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create restricted = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if len(created.Apps) != 0 {
		t.Errorf("restricted apps = %v, want empty", created.Apps)
	}
	if info, err := h.files.Stat(ctx, "users/restricted"); err != nil || !info.IsDir {
		t.Errorf("restricted home folder missing: %v", err)
	}

	// Unknown app id returns 400 and creates neither account nor home folder.
	h.drainEvents()
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username": "invalid",
		"authKey":  key,
		"apps":     []string{"files", "bogus"},
	})
	if w.Code != http.StatusBadRequest || errorText(t, w) != authutil.ErrInvalidApp.Error() {
		t.Fatalf("invalid app create = %d (%s), want 400 %q", w.Code, w.Body.String(), authutil.ErrInvalidApp.Error())
	}
	if _, err := h.database.Queries.GetUserByUsername(ctx, "invalid"); err == nil {
		t.Error("refused create inserted user row")
	}
	if _, err := h.files.Stat(ctx, "users/invalid"); err == nil {
		t.Error("refused create left home directory")
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused create published %d account_changed events", n)
	}
}

func TestApproveUser_AppGrants(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	for _, name := range []string{"normal", "subset", "none", "bad"} {
		h.addUser(t, name, authutil.StatusPending, false)
	}

	if w := h.do(http.MethodPut, "/api/v0/admin/approve/normal"); w.Code != http.StatusOK {
		t.Fatalf("approve normal = %d: %s", w.Code, w.Body.String())
	}
	uAll, err := h.database.Queries.GetUserByUsername(ctx, "normal")
	if err != nil {
		t.Fatal(err)
	}
	if apps, err := authutil.ListUserApps(ctx, h.database.Queries, uAll.ID); err != nil || !slices.Equal(apps, authutil.AllApps()) {
		t.Errorf("normal grants = %v, %v; want %v", apps, err, authutil.AllApps())
	}

	if w := h.putJSON("/api/v0/admin/approve/subset", map[string]any{"apps": []string{"photos"}}); w.Code != http.StatusOK {
		t.Fatalf("approve subset = %d: %s", w.Code, w.Body.String())
	}
	uSubset, err := h.database.Queries.GetUserByUsername(ctx, "subset")
	if err != nil {
		t.Fatal(err)
	}
	if apps, err := authutil.ListUserApps(ctx, h.database.Queries, uSubset.ID); err != nil || !slices.Equal(apps, []string{"photos"}) {
		t.Errorf("subset grants = %v, %v; want [photos]", apps, err)
	}
	if info, err := h.files.Stat(ctx, "users/subset"); err != nil || !info.IsDir {
		t.Errorf("subset home folder missing without files grant: %v", err)
	}

	if w := h.putJSON("/api/v0/admin/approve/none", map[string]any{"apps": []string{}}); w.Code != http.StatusOK {
		t.Fatalf("approve none = %d: %s", w.Code, w.Body.String())
	}
	uNone, err := h.database.Queries.GetUserByUsername(ctx, "none")
	if err != nil {
		t.Fatal(err)
	}
	if apps, err := authutil.ListUserApps(ctx, h.database.Queries, uNone.ID); err != nil || len(apps) != 0 {
		t.Errorf("none grants = %v, %v; want empty", apps, err)
	}

	h.drainEvents()
	if w := h.putJSON("/api/v0/admin/approve/bad", map[string]any{"apps": []string{"nope"}}); w.Code != http.StatusBadRequest {
		t.Fatalf("approve bad = %d: %s", w.Code, w.Body.String())
	}
	uBad, err := h.database.Queries.GetUserByUsername(ctx, "bad")
	if err != nil || uBad.Status != authutil.StatusPending {
		t.Errorf("bad user = %+v (%v), want still pending", uBad, err)
	}
	if _, err := h.files.Stat(ctx, "users/bad"); err == nil {
		t.Error("refused approve created home directory")
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused approve published %d events", n)
	}
}

func TestSetUserApps_AndListUsers(t *testing.T) {
	h := newAdminHarness(t)
	h.addUser(t, "member", authutil.StatusActive, false)

	// Replace another account's apps and leave isAdmin false.
	w := h.putJSON("/api/v0/admin/users/member/apps", map[string]any{"apps": []string{"vault", "files"}})
	if w.Code != http.StatusOK {
		t.Fatalf("PUT member apps = %d: %s", w.Code, w.Body.String())
	}
	var resp struct {
		Apps []string `json:"apps"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if want := []string{"files", "vault"}; !slices.Equal(resp.Apps, want) {
		t.Errorf("PUT member apps = %v, want %v", resp.Apps, want)
	}
	if n := h.drainEvents(); n != 1 {
		t.Errorf("PUT member apps published %d account_changed events, want 1", n)
	}

	// Admin can update their own apps without losing isAdmin.
	w = h.putJSON("/api/v0/admin/users/admin/apps", map[string]any{"apps": []string{"chat"}})
	if w.Code != http.StatusOK {
		t.Fatalf("PUT admin apps = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(resp.Apps, []string{"chat"}) {
		t.Errorf("PUT admin apps = %v, want [chat]", resp.Apps)
	}
	if n := h.drainEvents(); n != 1 {
		t.Errorf("PUT admin apps published %d events, want 1", n)
	}

	// GET /admin/users reports both accounts' updated grants and admin flags.
	listW := h.do(http.MethodGet, "/api/v0/admin/users")
	if listW.Code != http.StatusOK {
		t.Fatalf("list users = %d: %s", listW.Code, listW.Body.String())
	}
	var listed []struct {
		Username string   `json:"username"`
		IsAdmin  bool     `json:"isAdmin"`
		Apps     []string `json:"apps"`
	}
	if err := json.Unmarshal(listW.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	byName := map[string]struct {
		isAdmin bool
		apps    []string
	}{}
	for _, u := range listed {
		if u.Apps == nil {
			t.Errorf("%s apps serialized as nil instead of JSON array", u.Username)
		}
		byName[u.Username] = struct {
			isAdmin bool
			apps    []string
		}{u.IsAdmin, u.Apps}
	}
	if !byName["admin"].isAdmin || !slices.Equal(byName["admin"].apps, []string{"chat"}) {
		t.Errorf("admin summary = %+v, want isAdmin=true apps=[chat]", byName["admin"])
	}
	if byName["member"].isAdmin || !slices.Equal(byName["member"].apps, []string{"files", "vault"}) {
		t.Errorf("member summary = %+v, want isAdmin=false apps=[files vault]", byName["member"])
	}

	// Validation and 404 cases change nothing and emit no events.
	h.drainEvents()
	for _, tc := range []struct {
		name string
		path string
		body any
		want int
	}{
		{"missing apps", "/api/v0/admin/users/member/apps", map[string]any{}, http.StatusBadRequest},
		{"unknown app", "/api/v0/admin/users/member/apps", map[string]any{"apps": []string{"unknown"}}, http.StatusBadRequest},
		{"unknown user", "/api/v0/admin/users/nobody/apps", map[string]any{"apps": []string{"files"}}, http.StatusNotFound},
	} {
		w := h.putJSON(tc.path, tc.body)
		if w.Code != tc.want {
			t.Errorf("%s = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused PUTs published %d events", n)
	}

	// Empty list clears every grantable app.
	w = h.putJSON("/api/v0/admin/users/member/apps", map[string]any{"apps": []string{}})
	if w.Code != http.StatusOK {
		t.Fatalf("PUT empty member apps = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Apps == nil || len(resp.Apps) != 0 {
		t.Errorf("PUT empty member apps = %#v, want non-nil empty slice", resp.Apps)
	}
}

func TestLandingApp_CreateApproveAndSetApps(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	key := dbtest.AuthKey("initial-password")

	// Create with valid landingApp inside apps returns it and persists it.
	w := h.postJSON("/api/v0/admin/users", map[string]any{
		"username":   "gallery",
		"authKey":    key,
		"apps":       []string{"files", "photos"},
		"landingApp": "photos",
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create gallery = %d: %s", w.Code, w.Body.String())
	}
	var created struct {
		LandingApp *string `json:"landingApp"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if created.LandingApp == nil || *created.LandingApp != "photos" {
		t.Errorf("created.LandingApp = %v, want photos", created.LandingApp)
	}

	// Create with empty/null landingApp stores NULL and serializes null.
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username":   "auto",
		"authKey":    key,
		"landingApp": "",
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create auto = %d: %s", w.Code, w.Body.String())
	}
	var rawCreated map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &rawCreated); err != nil {
		t.Fatal(err)
	}
	if val, present := rawCreated["landingApp"]; !present || val != nil {
		t.Errorf("auto raw landingApp = %v (present=%v), want explicit null", val, present)
	}

	// Create with landingApp outside granted apps returns 400 and creates nothing.
	h.drainEvents()
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username":   "bad-landing",
		"authKey":    key,
		"apps":       []string{"files"},
		"landingApp": "chat",
	})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("create disallowed landingApp = %d: %s", w.Code, w.Body.String())
	}
	if _, err := h.database.Queries.GetUserByUsername(ctx, "bad-landing"); err == nil {
		t.Error("refused create inserted user row")
	}
	if _, err := h.files.Stat(ctx, "users/bad-landing"); err == nil {
		t.Error("refused create left home directory")
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused create emitted %d events", n)
	}

	// Approve pending requests with valid, empty, and disallowed landingApp.
	for _, name := range []string{"req-ok", "req-empty", "req-bad"} {
		h.addUser(t, name, authutil.StatusPending, false)
	}
	if w := h.putJSON("/api/v0/admin/approve/req-ok", map[string]any{
		"apps":       []string{"chat", "vault"},
		"landingApp": "vault",
	}); w.Code != http.StatusOK {
		t.Fatalf("approve req-ok = %d: %s", w.Code, w.Body.String())
	}
	reqOkRow, err := h.database.Queries.GetUserByUsername(ctx, "req-ok")
	if err != nil {
		t.Fatal(err)
	}
	if !reqOkRow.LandingApp.Valid || reqOkRow.LandingApp.String != "vault" {
		t.Errorf("req-ok LandingApp = %+v, want vault", reqOkRow.LandingApp)
	}

	if w := h.putJSON("/api/v0/admin/approve/req-empty", map[string]any{
		"apps":       []string{"chat"},
		"landingApp": nil,
	}); w.Code != http.StatusOK {
		t.Fatalf("approve req-empty = %d: %s", w.Code, w.Body.String())
	}
	reqEmptyRow, err := h.database.Queries.GetUserByUsername(ctx, "req-empty")
	if err != nil {
		t.Fatal(err)
	}
	if reqEmptyRow.LandingApp.Valid {
		t.Errorf("req-empty LandingApp = %+v, want NULL", reqEmptyRow.LandingApp)
	}

	h.drainEvents()
	if w := h.putJSON("/api/v0/admin/approve/req-bad", map[string]any{
		"apps":       []string{"chat"},
		"landingApp": "photos",
	}); w.Code != http.StatusBadRequest {
		t.Fatalf("approve req-bad = %d: %s", w.Code, w.Body.String())
	}
	if u, err := h.database.Queries.GetUserByUsername(ctx, "req-bad"); err != nil || u.Status != authutil.StatusPending {
		t.Errorf("req-bad = %+v (%v), want still pending", u, err)
	}
	if _, err := h.files.Stat(ctx, "users/req-bad"); err == nil {
		t.Error("refused approve created home folder")
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused approve emitted %d events", n)
	}

	// PUT /admin/users/:username/apps tri-state behavior:
	// 1. Omitting landingApp leaves stored landingApp intact even when revoked.
	w = h.putJSON("/api/v0/admin/users/gallery/apps", map[string]any{
		"apps": []string{"files"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("revoke photos while omitting landingApp = %d: %s", w.Code, w.Body.String())
	}
	var setResp struct {
		Apps       []string `json:"apps"`
		LandingApp *string  `json:"landingApp"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if setResp.LandingApp == nil || *setResp.LandingApp != "photos" {
		t.Errorf("omitted landingApp after revoke = %v, want photos preserved", setResp.LandingApp)
	}
	// Re-granting photos preserves landingApp = photos automatically.
	w = h.putJSON("/api/v0/admin/users/gallery/apps", map[string]any{
		"apps": []string{"files", "photos"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("re-grant photos = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if setResp.LandingApp == nil || *setResp.LandingApp != "photos" {
		t.Errorf("re-grant landingApp = %v, want photos", setResp.LandingApp)
	}

	// 2. Explicit landingApp inside new apps updates atomically.
	w = h.putJSON("/api/v0/admin/users/gallery/apps", map[string]any{
		"apps":       []string{"files", "chat"},
		"landingApp": "chat",
	})
	if w.Code != http.StatusOK {
		t.Fatalf("explicit landingApp update = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if setResp.LandingApp == nil || *setResp.LandingApp != "chat" {
		t.Errorf("explicit landingApp = %v, want chat", setResp.LandingApp)
	}

	// 3. Explicit landingApp outside new apps returns 400 and changes neither apps nor landingApp.
	h.drainEvents()
	w = h.putJSON("/api/v0/admin/users/gallery/apps", map[string]any{
		"apps":       []string{"files"},
		"landingApp": "chat",
	})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("explicit disallowed landingApp = %d: %s", w.Code, w.Body.String())
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused setApps emitted %d events", n)
	}
	galleryRow, err := h.database.Queries.GetUserByUsername(ctx, "gallery")
	if err != nil {
		t.Fatal(err)
	}
	if !galleryRow.LandingApp.Valid || galleryRow.LandingApp.String != "chat" {
		t.Errorf("gallery LandingApp after 400 = %+v, want chat unchanged", galleryRow.LandingApp)
	}
	if apps, err := authutil.ListUserApps(ctx, h.database.Queries, galleryRow.ID); err != nil || !slices.Equal(apps, []string{"files", "chat"}) {
		t.Errorf("gallery apps after 400 = %v (%v), want [files chat]", apps, err)
	}

	// 4. Explicit null clears landingApp.
	w = h.putJSON("/api/v0/admin/users/gallery/apps", map[string]any{
		"apps":       []string{"files"},
		"landingApp": nil,
	})
	if w.Code != http.StatusOK {
		t.Fatalf("explicit null landingApp = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if setResp.LandingApp != nil {
		t.Errorf("explicit null landingApp = %v, want nil", *setResp.LandingApp)
	}

	// GET /admin/users reports landingApp on every account (string or explicit null).
	listW := h.do(http.MethodGet, "/api/v0/admin/users")
	if listW.Code != http.StatusOK {
		t.Fatalf("list users = %d: %s", listW.Code, listW.Body.String())
	}
	var listed []map[string]any
	if err := json.Unmarshal(listW.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	byName := map[string]map[string]any{}
	for _, u := range listed {
		name, _ := u["username"].(string)
		byName[name] = u
	}
	if val, ok := byName["gallery"]["landingApp"]; !ok || val != nil {
		t.Errorf("listed gallery landingApp = %v (present=%v), want explicit null", val, ok)
	}
	if byName["req-ok"]["landingApp"] != "vault" {
		t.Errorf("listed req-ok landingApp = %v, want vault", byName["req-ok"]["landingApp"])
	}
}

func TestPinnedApps_CreateApproveAndSetApps(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	key := dbtest.AuthKey("initial-password")

	// Create with ordered pinnedApps returns deduplicated pin order and persists it.
	w := h.postJSON("/api/v0/admin/users", map[string]any{
		"username":   "pinner",
		"authKey":    key,
		"apps":       []string{"files", "photos", "chat"},
		"pinnedApps": []string{"chat", "photos", "chat"},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create pinner = %d: %s", w.Code, w.Body.String())
	}
	var created struct {
		PinnedApps []string `json:"pinnedApps"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(created.PinnedApps, []string{"chat", "photos"}) {
		t.Errorf("created.PinnedApps = %v, want [chat photos]", created.PinnedApps)
	}

	// Create with pinnedApps outside granted apps returns 400 and creates nothing.
	h.drainEvents()
	w = h.postJSON("/api/v0/admin/users", map[string]any{
		"username":   "bad-pinner",
		"authKey":    key,
		"apps":       []string{"files"},
		"pinnedApps": []string{"vault"},
	})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("create disallowed pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	if _, err := h.database.Queries.GetUserByUsername(ctx, "bad-pinner"); err == nil {
		t.Error("refused create inserted user row")
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused create emitted %d events", n)
	}

	// Approve pending requests with valid and disallowed pinnedApps.
	for _, name := range []string{"pin-ok", "pin-bad"} {
		h.addUser(t, name, authutil.StatusPending, false)
	}
	if w := h.putJSON("/api/v0/admin/approve/pin-ok", map[string]any{
		"apps":       []string{"chat", "vault"},
		"pinnedApps": []string{"vault", "chat"},
	}); w.Code != http.StatusOK {
		t.Fatalf("approve pin-ok = %d: %s", w.Code, w.Body.String())
	}
	pinOkRow, err := h.database.Queries.GetUserByUsername(ctx, "pin-ok")
	if err != nil {
		t.Fatal(err)
	}
	if pinOkRow.PinnedApps != `["vault","chat"]` {
		t.Errorf("pin-ok PinnedApps = %q, want [vault,chat]", pinOkRow.PinnedApps)
	}

	h.drainEvents()
	if w := h.putJSON("/api/v0/admin/approve/pin-bad", map[string]any{
		"apps":       []string{"chat"},
		"pinnedApps": []string{"photos"},
	}); w.Code != http.StatusBadRequest {
		t.Fatalf("approve pin-bad = %d: %s", w.Code, w.Body.String())
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused approve emitted %d events", n)
	}

	// PUT /admin/users/:username/apps tri-state behavior for pinnedApps:
	// 1. Omitting pinnedApps preserves stored pins across revoke and re-grant.
	w = h.putJSON("/api/v0/admin/users/pinner/apps", map[string]any{
		"apps": []string{"files"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("revoke while omitting pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	var setResp struct {
		Apps       []string `json:"apps"`
		PinnedApps []string `json:"pinnedApps"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(setResp.PinnedApps, []string{"chat", "photos"}) {
		t.Errorf("omitted pinnedApps after revoke = %v, want [chat photos]", setResp.PinnedApps)
	}

	// 2. Explicit pinnedApps updates atomically.
	w = h.putJSON("/api/v0/admin/users/pinner/apps", map[string]any{
		"apps":       []string{"files", "vault"},
		"pinnedApps": []string{"vault", "files"},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("explicit pinnedApps update = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(setResp.PinnedApps, []string{"vault", "files"}) {
		t.Errorf("explicit pinnedApps = %v, want [vault files]", setResp.PinnedApps)
	}

	// 3. Explicit pinnedApps outside new apps returns 400 and changes nothing.
	h.drainEvents()
	w = h.putJSON("/api/v0/admin/users/pinner/apps", map[string]any{
		"apps":       []string{"files"},
		"pinnedApps": []string{"vault"},
	})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("explicit disallowed pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	if n := h.drainEvents(); n != 0 {
		t.Errorf("refused setApps emitted %d events", n)
	}
	pinnerRow, err := h.database.Queries.GetUserByUsername(ctx, "pinner")
	if err != nil {
		t.Fatal(err)
	}
	if pinnerRow.PinnedApps != `["vault","files"]` {
		t.Errorf("pinner PinnedApps after 400 = %q, want [vault,files]", pinnerRow.PinnedApps)
	}

	// 4. Explicit null clears pinnedApps to empty JSON array.
	w = h.putJSON("/api/v0/admin/users/pinner/apps", map[string]any{
		"apps":       []string{"files"},
		"pinnedApps": nil,
	})
	if w.Code != http.StatusOK {
		t.Fatalf("explicit null pinnedApps = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &setResp); err != nil {
		t.Fatal(err)
	}
	if setResp.PinnedApps == nil || len(setResp.PinnedApps) != 0 {
		t.Errorf("explicit null pinnedApps = %#v, want non-nil empty slice", setResp.PinnedApps)
	}

	// GET /admin/users reports pinnedApps as a JSON array on every account.
	listW := h.do(http.MethodGet, "/api/v0/admin/users")
	if listW.Code != http.StatusOK {
		t.Fatalf("list users = %d: %s", listW.Code, listW.Body.String())
	}
	var listed []map[string]any
	if err := json.Unmarshal(listW.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	byName := map[string]map[string]any{}
	for _, u := range listed {
		name, _ := u["username"].(string)
		byName[name] = u
	}
	if got, ok := byName["pin-ok"]["pinnedApps"].([]any); !ok || len(got) != 2 || got[0] != "vault" || got[1] != "chat" {
		t.Errorf("listed pin-ok pinnedApps = %#v, want [vault chat]", byName["pin-ok"]["pinnedApps"])
	}
	if got, ok := byName["pinner"]["pinnedApps"].([]any); !ok || len(got) != 0 {
		t.Errorf("listed pinner pinnedApps = %#v, want []", byName["pinner"]["pinnedApps"])
	}
}

// TestDefaultApps_Endpoints covers #5132 through the admin API: the default
// starts as every app, a new account follows it, PUT changes what followers
// open and leaves a customized account alone, and DELETE on an account's apps
// has it follow again.
func TestDefaultApps_Endpoints(t *testing.T) {
	h := newAdminHarness(t)
	key := dbtest.AuthKey("initial-password")
	type appsBody struct {
		Apps           []string `json:"apps"`
		AppsCustomized bool     `json:"appsCustomized"`
	}
	decode := func(w *httptest.ResponseRecorder) appsBody {
		t.Helper()
		if w.Code != http.StatusOK && w.Code != http.StatusCreated {
			t.Fatalf("status = %d: %s", w.Code, w.Body.String())
		}
		var out appsBody
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
		return out
	}
	listed := func() map[string]appsBody {
		t.Helper()
		var users []struct {
			Username string `json:"username"`
			appsBody
		}
		if err := json.Unmarshal(h.do(http.MethodGet, "/api/v0/admin/users").Body.Bytes(), &users); err != nil {
			t.Fatal(err)
		}
		out := make(map[string]appsBody, len(users))
		for _, u := range users {
			out[u.Username] = u.appsBody
		}
		return out
	}

	if got := decode(h.do(http.MethodGet, "/api/v0/admin/apps/default")); !slices.Equal(got.Apps, authutil.AllApps()) {
		t.Fatalf("fresh default = %v, want every app", got.Apps)
	}
	if got := decode(h.postJSON("/api/v0/admin/users", map[string]any{"username": "follower", "authKey": key})); got.AppsCustomized {
		t.Error("account created without apps is customized")
	}
	if got := decode(h.postJSON("/api/v0/admin/users", map[string]any{"username": "custom", "authKey": key, "apps": []string{"chat"}})); !got.AppsCustomized {
		t.Error("account created with apps follows the default")
	}

	h.drainEvents()
	if got := decode(h.putJSON("/api/v0/admin/apps/default", map[string]any{"apps": []string{"vault", "files"}})); !slices.Equal(got.Apps, []string{"files", "vault"}) {
		t.Errorf("saved default = %v, want [files vault]", got.Apps)
	}
	if n := h.drainEvents(); n != 1 {
		t.Errorf("default change published %d account_changed events, want 1", n)
	}
	users := listed()
	if got := users["follower"]; got.AppsCustomized || !slices.Equal(got.Apps, []string{"files", "vault"}) {
		t.Errorf("follower = %+v, want [files vault] following", got)
	}
	if got := users["custom"]; !got.AppsCustomized || !slices.Equal(got.Apps, []string{"chat"}) {
		t.Errorf("custom = %+v, want [chat] customized", got)
	}

	if got := decode(h.putJSON("/api/v0/admin/users/follower/apps", map[string]any{"apps": []string{"photos"}})); !got.AppsCustomized {
		t.Error("PUT apps left the account following the default")
	}
	if got := decode(h.do(http.MethodDelete, "/api/v0/admin/users/custom/apps")); got.AppsCustomized || !slices.Equal(got.Apps, []string{"files", "vault"}) {
		t.Errorf("reset custom = %+v, want [files vault] following", got)
	}
	if w := h.do(http.MethodDelete, "/api/v0/admin/users/nobody/apps"); w.Code != http.StatusNotFound {
		t.Errorf("reset unknown account = %d, want 404", w.Code)
	}
	if w := h.putJSON("/api/v0/admin/apps/default", map[string]any{"apps": []string{"bogus"}}); w.Code != http.StatusBadRequest {
		t.Errorf("unknown default app = %d, want 400", w.Code)
	}
	if w := h.putJSON("/api/v0/admin/apps/default", map[string]any{}); w.Code != http.StatusBadRequest {
		t.Errorf("missing apps = %d, want 400", w.Code)
	}
}

// TestSetUserApps_WithoutAppsKeepsFollowing: a PUT that leaves out apps changes
// only the landing and pinned apps, so an account that follows the default
// keeps following it (#5132).
func TestSetUserApps_WithoutAppsKeepsFollowing(t *testing.T) {
	h := newAdminHarness(t)
	type appsBody struct {
		Apps           []string `json:"apps"`
		AppsCustomized bool     `json:"appsCustomized"`
		LandingApp     *string  `json:"landingApp"`
		PinnedApps     []string `json:"pinnedApps"`
	}
	if w := h.postJSON("/api/v0/admin/users", map[string]any{"username": "follower", "authKey": dbtest.AuthKey("initial-password")}); w.Code != http.StatusCreated {
		t.Fatalf("create = %d: %s", w.Code, w.Body.String())
	}

	h.drainEvents()
	w := h.putJSON("/api/v0/admin/users/follower/apps", map[string]any{"landingApp": "photos", "pinnedApps": []string{"chat"}})
	if w.Code != http.StatusOK {
		t.Fatalf("landing-only PUT = %d: %s", w.Code, w.Body.String())
	}
	var got appsBody
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.AppsCustomized || !slices.Equal(got.Apps, authutil.AllApps()) ||
		got.LandingApp == nil || *got.LandingApp != "photos" || !slices.Equal(got.PinnedApps, []string{"chat"}) {
		t.Errorf("landing-only PUT = %+v; want every app, following, landing photos, pinned [chat]", got)
	}
	if n := h.drainEvents(); n != 1 {
		t.Errorf("landing-only PUT published %d account_changed events, want 1", n)
	}

	// It still follows: a default change reaches it.
	if w := h.putJSON("/api/v0/admin/apps/default", map[string]any{"apps": []string{"photos"}}); w.Code != http.StatusOK {
		t.Fatalf("set default = %d", w.Code)
	}
	if w := h.putJSON("/api/v0/admin/users/follower/apps", map[string]any{"landingApp": "files"}); w.Code != http.StatusBadRequest {
		t.Errorf("landing app the account cannot open = %d, want 400", w.Code)
	}
	if w := h.putJSON("/api/v0/admin/users/nobody/apps", map[string]any{"landingApp": "files"}); w.Code != http.StatusNotFound {
		t.Errorf("unknown account = %d, want 404", w.Code)
	}
}
