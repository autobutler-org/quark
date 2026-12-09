package v0_tags_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_tags "github.com/autobutler-org/quark/internal/server/api/v0/tags"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// systemDevice is the internal drive at "/", whose files directory lives under
// HOME.
type systemDevice struct{}

func (systemDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

type harness struct {
	srv      *httptest.Server
	database *db.DatabaseSqlc
	users    map[string]int64
	events   <-chan eventbus.Event
}

type tagCount struct {
	ID    int64  `json:"id"`
	Name  string `json:"name"`
	Count int64  `json:"count"`
}

type photoTag struct {
	ID    int64  `json:"id"`
	Name  string `json:"name"`
	Owner string `json:"owner"`
	Mine  bool   `json:"mine"`
}

type applied struct {
	Tagged  int `json:"tagged"`
	Skipped int `json:"skipped"`
	Tags    []struct {
		ID   int64  `json:"id"`
		Name string `json:"name"`
	} `json:"tags"`
}

// newHarness serves the tag routes to three accounts: admin, and ann and ben,
// who can read shared/ and their own folder each. ?as= picks the caller.
func newHarness(t *testing.T) harness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	if _, err := storageutil.GetFilesDir(); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	ctx := context.Background()
	users := map[string]int64{}
	for _, name := range []string{"admin", "ann", "ben"} {
		user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		users[name] = user.ID
	}
	for _, grant := range []struct{ user, path string }{{"ann", "shared"}, {"ann", "ann"}, {"ben", "shared"}, {"ben", "ben"}} {
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: grant.path,
			UserID:  sql.NullInt64{Int64: users[grant.user], Valid: true},
			Level:   accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("tags-integration-test")
	t.Cleanup(unsubscribe)
	deps := deputil.NewDependencies().
		WithStorageService(storageutil.NewStorageService(systemDevice{})).
		WithEventBus(bus).
		WithDatabase(database)

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		as := c.Query("as")
		c = ctxutil.With(c, "deps", deps)
		c = ctxutil.With(c, "principal", accessutil.Principal{UserID: users[as], IsAdmin: as == "admin"})
		c.Next()
	})
	serverutil.RegisterRouterWithGroup(engine.Group("/api/v0"), v0_tags.NewRouter())
	srv := httptest.NewServer(engine)
	t.Cleanup(srv.Close)
	return harness{srv: srv, database: database, users: users, events: events}
}

// expect sends a request as an account and fails unless it answers want. A
// non-nil out receives the decoded body.
func (h harness) expect(t *testing.T, want int, method, path, as, body string, out any) {
	t.Helper()
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	req, err := http.NewRequest(method, h.srv.URL+"/api/v0"+path+sep+"as="+as, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = res.Body.Close() }()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		t.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, res.StatusCode, raw, want)
	}
	if out != nil {
		if err := json.Unmarshal(raw, out); err != nil {
			t.Fatalf("%s %s: %v in %s", method, path, err, raw)
		}
	}
}

func (h harness) list(t *testing.T, as string) []tagCount {
	t.Helper()
	var tags []tagCount
	h.expect(t, http.StatusOK, http.MethodGet, "/photos/tags", as, "", &tags)
	return tags
}

func (h harness) create(t *testing.T, as, name string) int64 {
	t.Helper()
	var tag tagCount
	h.expect(t, http.StatusCreated, http.MethodPost, "/photos/tags", as, fmt.Sprintf(`{"name":%q}`, name), &tag)
	return tag.ID
}

func (h harness) onPhoto(t *testing.T, as, relPath string) []photoTag {
	t.Helper()
	var tags []photoTag
	h.expect(t, http.StatusOK, http.MethodGet, "/photos/tags/photo?relPath="+relPath, as, "", &tags)
	return tags
}

// heard drains the events published so far and returns whose tags changed.
func (h harness) heard() []int64 {
	var out []int64
	for {
		select {
		case evt := <-h.events:
			if data, ok := evt.Data.(eventbus.PhotoTagsChanged); ok && evt.Kind == eventbus.EventPhotoTagsChanged {
				out = append(out, data.UserID)
			}
		default:
			return out
		}
	}
}

// TestTags_Lifecycle creates, lists with counts, renames, collides, applies
// and deletes, publishing photo_tags_changed to the owner on every change.
func TestTags_Lifecycle(t *testing.T) {
	h := newHarness(t)
	ann := h.users["ann"]

	garden := h.create(t, "ann", "Garden")
	h.expect(t, http.StatusConflict, http.MethodPost, "/photos/tags", "ann", `{"name":"  garden "}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/photos/tags", "ann", `{"name":"   "}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/photos/tags", "ann", `{"name":`, nil)

	var result applied
	h.expect(t, http.StatusOK, http.MethodPost, "/photos/tags/apply", "ann",
		`{"photos":[{"relPath":"shared/a.jpg"},{"relPath":"ann/b.jpg"},{"relPath":"ben/c.jpg"}],"add":["garden","Trip"]}`, &result)
	if result.Tagged != 2 || result.Skipped != 1 || len(result.Tags) != 2 ||
		result.Tags[0].ID != garden || result.Tags[0].Name != "Garden" || result.Tags[1].Name != "Trip" {
		t.Fatalf("apply = %+v, want 2 tagged, 1 skipped, [Garden Trip]", result)
	}
	trip := result.Tags[1].ID
	if got := h.list(t, "ann"); len(got) != 2 || got[0] != (tagCount{garden, "Garden", 2}) || got[1] != (tagCount{trip, "Trip", 2}) {
		t.Fatalf("list = %+v, want Garden 2 and Trip 2", got)
	}

	h.expect(t, http.StatusOK, http.MethodPost, "/photos/tags/apply", "ann",
		fmt.Sprintf(`{"photos":[{"relPath":"ann/b.jpg"}],"remove":[%d]}`, trip), &result)
	if result.Tagged != 1 || len(result.Tags) != 0 {
		t.Fatalf("remove = %+v, want 1 tagged and no tags", result)
	}

	var renamed tagCount
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/photos/tags/%d", garden), "ann", `{"name":"Yard"}`, &renamed)
	if renamed.ID != garden || renamed.Name != "Yard" {
		t.Fatalf("rename = %+v, want Yard", renamed)
	}
	h.expect(t, http.StatusConflict, http.MethodPatch, fmt.Sprintf("/photos/tags/%d", trip), "ann", `{"name":"yard"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, fmt.Sprintf("/photos/tags/%d", trip), "ann", `{"name":""}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, "/photos/tags/nope", "ann", `{"name":"x"}`, nil)

	h.expect(t, http.StatusNoContent, http.MethodDelete, fmt.Sprintf("/photos/tags/%d", trip), "ann", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, fmt.Sprintf("/photos/tags/%d", trip), "ann", "", nil)
	if got := h.list(t, "ann"); len(got) != 1 || got[0] != (tagCount{garden, "Yard", 2}) {
		t.Fatalf("list after delete = %+v, want Yard 2", got)
	}
	if got := h.onPhoto(t, "ann", "shared/a.jpg"); len(got) != 1 || got[0] != (photoTag{garden, "Yard", "ann", true}) {
		t.Fatalf("tags on shared/a.jpg = %+v, want ann's Yard", got)
	}

	// create, apply, remove, rename, delete: one event each, all ann's.
	if heard := h.heard(); len(heard) != 5 {
		t.Errorf("heard %v, want 5 events", heard)
	} else {
		for _, id := range heard {
			if id != ann {
				t.Errorf("event for account %d, want ann (%d)", id, ann)
			}
		}
	}
}

// TestTags_OtherAccount keeps an account's tags its own: another account gets
// a 404 for its id on every route, cannot remove it from a photo it can read
// though it sees it there read-only, and an admin lists only its own tags.
func TestTags_OtherAccount(t *testing.T) {
	h := newHarness(t)
	garden := h.create(t, "ann", "Garden")
	h.expect(t, http.StatusOK, http.MethodPost, "/photos/tags/apply", "ann",
		`{"photos":[{"relPath":"shared/a.jpg"}],"add":["Garden"]}`, nil)
	id := fmt.Sprintf("/photos/tags/%d", garden)

	for _, as := range []string{"ben", "admin"} {
		h.expect(t, http.StatusNotFound, http.MethodPatch, id, as, `{"name":"Mine now"}`, nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, id, as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, "/photos/tags/apply", as,
			fmt.Sprintf(`{"photos":[{"relPath":"shared/a.jpg"}],"remove":[%d]}`, garden), nil)
		if got := h.list(t, as); len(got) != 0 {
			t.Errorf("%s lists %+v, want none of ann's tags", as, got)
		}
	}

	// Ben's tag of the same name is his own, not a 409.
	benGarden := h.create(t, "ben", "Garden")
	h.expect(t, http.StatusOK, http.MethodPost, "/photos/tags/apply", "ben",
		`{"photos":[{"relPath":"shared/a.jpg"}],"add":["Garden"]}`, nil)
	got := h.onPhoto(t, "ben", "shared/a.jpg")
	want := []photoTag{{garden, "Garden", "ann", false}, {benGarden, "Garden", "ben", true}}
	if len(got) != 2 || !slices.Contains(got, want[0]) || !slices.Contains(got, want[1]) {
		t.Errorf("ben sees %+v on shared/a.jpg, want %+v", got, want)
	}
	if got := h.list(t, "ann"); len(got) != 1 || got[0] != (tagCount{garden, "Garden", 1}) {
		t.Errorf("ann's list after ben's attempts = %+v, want Garden 1", got)
	}

	// Ben cannot read ann/; that photo's tags are a 404 to him, as to a
	// missing photo, and a missing relPath is a 400.
	h.expect(t, http.StatusNotFound, http.MethodGet, "/photos/tags/photo?relPath=ann/b.jpg", "ben", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/photos/tags/photo", "ben", "", nil)

	adminTag := h.create(t, "admin", "Holiday")
	if got := h.list(t, "admin"); len(got) != 1 || got[0].ID != adminTag {
		t.Errorf("admin lists %+v, want only Holiday", got)
	}
}

// TestTags_CountsOnlyReadable leaves out of a count a tagged photo the owner
// can no longer read.
func TestTags_CountsOnlyReadable(t *testing.T) {
	h := newHarness(t)
	garden := h.create(t, "ann", "Garden")
	h.expect(t, http.StatusOK, http.MethodPost, "/photos/tags/apply", "ann",
		`{"photos":[{"relPath":"shared/a.jpg"}],"add":["Garden"]}`, nil)
	// A photo tagged while ann could read it, under a path she cannot read now.
	if err := h.database.Queries.AddPhotoTagItem(context.Background(), db.AddPhotoTagItemParams{
		TagID: garden, DeviceSerial: "", RelPath: "ben/c.jpg",
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "ann"); len(got) != 1 || got[0].Count != 1 {
		t.Errorf("list = %+v, want Garden counting only shared/a.jpg", got)
	}
}
