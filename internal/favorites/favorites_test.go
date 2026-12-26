package favorites_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"

	"github.com/gin-gonic/gin"
)

func newFavoritesEngine(t *testing.T) *gin.Engine {
	t.Helper()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	return testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: founder.ID, IsAdmin: true}),
		testkit.WithRouter(favorites.NewRouter(favorites.Deps{Database: database})),
	)
}

func doFavReq(engine *gin.Engine, method, path string, body []byte) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, method, path, body)
}

func TestFavorites_Refusals(t *testing.T) {
	engine := newFavoritesEngine(t)

	cases := []struct {
		name   string
		method string
		path   string
		body   []byte
	}{
		{"toggle missing relPath", http.MethodPost, "/api/v1/photos/favorite", []byte(`{"deviceSerial":"DEV-001"}`)},
		{"isFavorite missing relPath", http.MethodGet, "/api/v1/photos/favorite", nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := doFavReq(engine, tc.method, tc.path, tc.body)
			if w.Code != http.StatusBadRequest {
				t.Errorf("expected 400, got %d: %s", w.Code, w.Body.String())
			}
		})
	}
}

// TestFavorites_RoundTrip verifies the full HTTP cycle: empty list serializes
// as [], unfavorited photo reports false, toggling adds it, and subsequent
// isFavorite and list requests reflect it.
func TestFavorites_RoundTrip(t *testing.T) {
	engine := newFavoritesEngine(t)

	w := doFavReq(engine, http.MethodGet, "/api/v1/photos/favorites", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/favorites returned %d: %s", w.Code, w.Body.String())
	}
	var empty []any
	if err := json.Unmarshal(w.Body.Bytes(), &empty); err != nil {
		t.Fatalf("unmarshal empty list: %v", err)
	}
	if empty == nil || len(empty) != 0 {
		t.Fatalf("expected empty non-nil slice, got %#v", empty)
	}

	checkURL := "/api/v1/photos/favorite?relPath=photos%2Fbeach.jpg&serial=DEV-002"
	w = doFavReq(engine, http.MethodGet, checkURL, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/favorite returned %d: %s", w.Code, w.Body.String())
	}
	var status struct {
		IsFavorite bool `json:"isFavorite"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
		t.Fatalf("unmarshal status: %v", err)
	}
	if status.IsFavorite {
		t.Fatal("expected isFavorite=false before toggle")
	}

	body, _ := json.Marshal(map[string]string{
		"relPath": "photos/beach.jpg", "deviceSerial": "DEV-002",
	})
	if w := doFavReq(engine, http.MethodPost, "/api/v1/photos/favorite", body); w.Code != http.StatusOK {
		t.Fatalf("POST /photos/favorite returned %d: %s", w.Code, w.Body.String())
	}

	w = doFavReq(engine, http.MethodGet, checkURL, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET after toggle returned %d: %s", w.Code, w.Body.String())
	}
	status.IsFavorite = false
	if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
		t.Fatalf("unmarshal status after toggle: %v", err)
	}
	if !status.IsFavorite {
		t.Error("expected isFavorite=true after toggle")
	}

	w = doFavReq(engine, http.MethodGet, "/api/v1/photos/favorites", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/favorites after toggle returned %d: %s", w.Code, w.Body.String())
	}
	var items []struct {
		RelPath      string `json:"relPath"`
		DeviceSerial string `json:"deviceSerial"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &items); err != nil {
		t.Fatalf("unmarshal list: %v", err)
	}
	if len(items) != 1 || items[0].RelPath != "photos/beach.jpg" || items[0].DeviceSerial != "DEV-002" {
		t.Errorf("list = %+v, want single entry for photos/beach.jpg on DEV-002", items)
	}
}

// TestFavorites_PerUser verifies two accounts star the same photo
// independently: each has its own isFavorite, its own list and its own
// Favorites album. Both are admins, whose access bypass covers files only
// (#1912).
func TestFavorites_PerUser(t *testing.T) {
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	ids := map[string]int64{
		"ann": testkit.CreateUser(t, database, "ann").ID,
		"ben": testkit.CreateUser(t, database, "ben").ID,
	}
	principal := accessutil.Principal{}
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(favorites.NewRouter(favorites.Deps{Database: database})),
	)

	as := func(name string) { principal = accessutil.Principal{UserID: ids[name], IsAdmin: true} }
	toggle := func() {
		t.Helper()
		if w := doFavReq(engine, http.MethodPost, "/api/v1/photos/favorite", []byte(`{"relPath":"beach.jpg"}`)); w.Code != http.StatusOK {
			t.Fatalf("toggle = %d: %s", w.Code, w.Body.String())
		}
	}
	isFavorite := func() bool {
		t.Helper()
		w := doFavReq(engine, http.MethodGet, "/api/v1/photos/favorite?relPath=beach.jpg", nil)
		var resp struct {
			IsFavorite bool `json:"isFavorite"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); w.Code != http.StatusOK || err != nil {
			t.Fatalf("isFavorite = %d %s: %v", w.Code, w.Body.String(), err)
		}
		return resp.IsFavorite
	}
	listed := func() int {
		t.Helper()
		var items []any
		w := doFavReq(engine, http.MethodGet, "/api/v1/photos/favorites", nil)
		if err := json.Unmarshal(w.Body.Bytes(), &items); w.Code != http.StatusOK || err != nil {
			t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
		}
		return len(items)
	}

	as("ann")
	toggle()
	as("ben")
	if isFavorite() || listed() != 0 {
		t.Fatal("ben sees ann's favorite")
	}
	toggle()
	as("ann")
	toggle() // ann removes hers
	if isFavorite() || listed() != 0 {
		t.Error("ann's favorite survived her removing it")
	}
	as("ben")
	if !isFavorite() || listed() != 1 {
		t.Error("ann removing her favorite removed ben's")
	}

	annAlbum, err := favorites.EnsureFavoritesAlbum(ctx, q, ids["ann"])
	if err != nil {
		t.Fatal(err)
	}
	benAlbum, err := favorites.EnsureFavoritesAlbum(ctx, q, ids["ben"])
	if err != nil {
		t.Fatal(err)
	}
	if annAlbum.ID == benAlbum.ID {
		t.Fatalf("ann and ben share Favorites album %d", annAlbum.ID)
	}
	if n, _ := q.CountAlbumItems(ctx, benAlbum.ID); n != 1 {
		t.Errorf("ben's Favorites album holds %d items, want 1", n)
	}
	if n, _ := q.CountAlbumItems(ctx, annAlbum.ID); n != 0 {
		t.Errorf("ann's Favorites album holds %d items, want 0", n)
	}
}
