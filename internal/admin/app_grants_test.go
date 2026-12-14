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
