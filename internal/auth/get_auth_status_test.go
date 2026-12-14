package auth_test

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// TestGetAuthStatus_ReportsCaller checks that GET /auth/status tells an
// authenticated caller who they are and whether they are an admin, and tells
// an anonymous caller nothing beyond whether setup is done. A caller with a
// profile picture also gets its version. shortRecoveryPhrase is false for the
// admin, who has no recovery key, and true for bob, whose key was stored with
// no word count (#3183).
func TestGetAuthStatus_ReportsCaller(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	database := dbtest.NewDB(t)
	ctx := context.Background()
	founderRow, founder := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	createRecoverableUser(t, database.Queries, "bob", "apple-bread-cloud-delta-eagle-flame")
	bob, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("original-password")})
	if err != nil {
		t.Fatalf("login bob: %v", err)
	}

	bobRow, err := database.Queries.GetUserByUsername(ctx, "bob")
	if err != nil {
		t.Fatal(err)
	}
	var picture bytes.Buffer
	if err := png.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	saved, err := avatarutil.Save(avatarutil.SaveParams{DataDir: storageutil.GetDataDir(), UserID: bobRow.ID, Source: &picture})
	if err != nil {
		t.Fatal(err)
	}
	founderID, bobID := float64(founderRow.ID), float64(bobRow.ID)
	bobAvatar := float64(saved.UpdatedAt.UnixMilli())

	engine := testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database: database,
			Settings: settingsutil.NewStore(database.Queries),
		})),
	)

	status := func(t *testing.T, prepare func(*http.Request)) map[string]any {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, "/api/v0/auth/status", nil)
		prepare(req)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /auth/status = %d: %s", w.Code, w.Body.String())
		}
		var body map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatalf("decode body: %v", err)
		}
		return body
	}
	bearer := func(token string) func(*http.Request) {
		return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+token) }
	}

	allApps := make([]any, 0, len(authutil.AllApps()))
	for _, app := range authutil.AllApps() {
		allApps = append(allApps, app)
	}
	cases := []struct {
		name    string
		prepare func(*http.Request)
		want    map[string]any
	}{
		{"anonymous", func(*http.Request) {}, map[string]any{"setup": true, "accessRequestsEnabled": true}},
		{"invalid token", bearer("not-a-session"), map[string]any{"setup": true, "accessRequestsEnabled": true}},
		{"admin", bearer(founder.SessionToken), map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "admin", "userId": founderID, "isAdmin": true, "shortRecoveryPhrase": false, "apps": allApps}},
		{"non-admin", bearer(bob.SessionToken), map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "bob", "userId": bobID, "isAdmin": false, "shortRecoveryPhrase": true, "avatarUpdatedAt": bobAvatar, "apps": []any{}}},
		{"session cookie", func(r *http.Request) {
			r.AddCookie(&http.Cookie{Name: "session", Value: bob.SessionToken})
		}, map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "bob", "userId": bobID, "isAdmin": false, "shortRecoveryPhrase": true, "avatarUpdatedAt": bobAvatar, "apps": []any{}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := status(t, tc.prepare)
			if len(got) != len(tc.want) {
				t.Fatalf("body = %v, want %v", got, tc.want)
			}
			for k, v := range tc.want {
				if !reflect.DeepEqual(got[k], v) {
					t.Errorf("body[%q] = %v, want %v (body %v)", k, got[k], v, got)
				}
			}
		})
	}

	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"vault", "chat"},
	}); err != nil {
		t.Fatalf("SetUserApps: %v", err)
	}
	gotBob := status(t, bearer(bob.SessionToken))
	if want := []any{"chat", "vault"}; !reflect.DeepEqual(gotBob["apps"], want) {
		t.Errorf("updated bob apps = %v, want %v", gotBob["apps"], want)
	}
}
