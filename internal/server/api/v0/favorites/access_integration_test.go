package v0_favorites_test

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_favorites "github.com/autobutler-org/quark/internal/server/api/v0/favorites"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/gin-gonic/gin"
)

// TestFavorites_Access lists, checks and toggles only the favorites a
// non-admin can read, while an admin sees every one of their own (#1904).
// Favorites belong to each account (#1912); what shows up in them is filtered.
func TestFavorites_Access(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	ctx := context.Background()
	user := testkit.CreateUser(t, database, "bob")
	founder := testkit.CreateUser(t, database, "founder")
	for _, owner := range []int64{founder.ID, user.ID} {
		for _, rel := range []string{"shared/a.jpg", "private/b.jpg"} {
			if _, err := favoritesutil.ToggleFavorite(ctx, database.Queries, owner, "", rel); err != nil {
				t.Fatal(err)
			}
		}
	}
	principal := accessutil.Principal{UserID: founder.ID, IsAdmin: true}
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(v0_favorites.NewRouter(v0_favorites.Deps{
			Database: database,
			Storage:  store.Service,
		})),
	)

	list := func() []string {
		t.Helper()
		w := doFavReq(engine, http.MethodGet, "/api/v0/photos/favorites", nil)
		var items []struct {
			RelPath string `json:"relPath"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &items); w.Code != http.StatusOK || err != nil {
			t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
		}
		paths := make([]string, 0, len(items))
		for _, item := range items {
			paths = append(paths, item.RelPath)
		}
		slices.Sort(paths)
		return paths
	}
	status := func(method, path string, body []byte) int {
		return doFavReq(engine, method, path, body).Code
	}

	if got := list(); len(got) != 2 {
		t.Errorf("admin favorites = %v, want both", got)
	}

	principal = accessutil.Principal{UserID: user.ID}
	if got := list(); len(got) != 0 {
		t.Errorf("favorites with no rows = %v, want none", got)
	}
	testkit.GrantPathAccess(t, database, user.ID, "shared", accessutil.Read)
	if got := list(); !slices.Equal(got, []string{"shared/a.jpg"}) {
		t.Errorf("favorites with a read share = %v, want [shared/a.jpg]", got)
	}
	for path, want := range map[string]int{
		"/api/v0/photos/favorite?relPath=shared/a.jpg":  http.StatusOK,
		"/api/v0/photos/favorite?relPath=private/b.jpg": http.StatusNotFound,
	} {
		if got := status(http.MethodGet, path, nil); got != want {
			t.Errorf("GET %s = %d, want %d", path, got, want)
		}
	}
	if got := status(http.MethodPost, "/api/v0/photos/favorite", []byte(`{"relPath":"private/b.jpg"}`)); got != http.StatusNotFound {
		t.Errorf("toggle an unreadable photo = %d, want 404", got)
	}
	if got := status(http.MethodPost, "/api/v0/photos/favorite", []byte(`{"relPath":"shared/a.jpg"}`)); got != http.StatusOK {
		t.Errorf("toggle a readable photo = %d, want 200", got)
	}
	if got := list(); len(got) != 0 {
		t.Errorf("favorites after removing the readable one = %v, want none", got)
	}
	principal = accessutil.Principal{UserID: founder.ID, IsAdmin: true}
	if got := list(); len(got) != 2 {
		t.Errorf("admin favorites after the user removed theirs = %v, want both", got)
	}
}
