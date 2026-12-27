package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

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
	store := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	users := map[string]int64{}
	for _, name := range []string{"admin", "ann", "ben"} {
		users[name] = testkit.CreateUser(t, database, name).ID
	}
	for _, grant := range []struct{ user, path string }{{"ann", "shared"}, {"ann", "ann"}, {"ben", "shared"}, {"ben", "ben"}} {
		testkit.GrantPathAccess(t, database, users[grant.user], grant.path, accessutil.Read)
	}
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as], IsAdmin: as == "admin"}
		}),
		testkit.WithRouter(photos.NewTagsRouter(photos.TagsDeps{
			Database: database,
			EventBus: bus,
			Storage:  store.Service,
		})),
	)
	return harness{srv: testkit.NewServer(t, engine), database: database, users: users, events: events}
}

// expect sends a request as an account and fails unless it answers want. A
// non-nil out receives the decoded body.
func (h harness) expect(t *testing.T, want int, method, path, as, body string, out any) {
	t.Helper()
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	req, err := http.NewRequest(method, h.srv.URL+"/api/v1"+path+sep+"as="+as, strings.NewReader(body))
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

// tagFilterFixture is bob, who reads shared/ only, with his own tags and
// favorites on photos inside and outside it, and alice's tag beside his.
type tagFilterFixture struct {
	photoHarness
	summer, garden, hers int64
}

func newTagFilterFixture(t *testing.T) tagFilterFixture {
	t.Helper()
	h := newPhotoHarness(t)
	h.writeJPEG(t, "shared/d.jpg")
	// shared/e.jpg carries no tag of bob's and is no favorite of his.
	h.writeJPEG(t, "shared/e.jpg")
	ctx := context.Background()
	q := h.database.Queries
	alice, err := q.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	tag := func(userID int64, name string, paths ...string) int64 {
		t.Helper()
		created, err := q.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: strings.ToLower(name)})
		if err != nil {
			t.Fatal(err)
		}
		for _, p := range paths {
			if err := q.AddPhotoTagItem(ctx, db.AddPhotoTagItemParams{TagID: created.ID, RelPath: p}); err != nil {
				t.Fatal(err)
			}
		}
		return created.ID
	}
	f := tagFilterFixture{photoHarness: h}
	// private/c.jpg carries bob's tag and is his favorite, but he cannot read it.
	f.summer = tag(h.userID, "Summer", "shared/a.jpg", "shared/sub/b.jpg", "private/c.jpg", "shared/d.jpg")
	f.garden = tag(h.userID, "Garden", "shared/a.jpg", "shared/sub/b.jpg")
	f.hers = tag(alice.ID, "Hers", "shared/a.jpg", "shared/d.jpg")
	for _, fav := range []db.AddFavoriteParams{
		{UserID: h.userID, RelPath: "shared/sub/b.jpg"},
		{UserID: h.userID, RelPath: "private/c.jpg"},
		{UserID: alice.ID, RelPath: "shared/d.jpg"},
	} {
		if err := q.AddFavorite(ctx, fav); err != nil {
			t.Fatal(err)
		}
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	return f
}

// list answers GET /photos with query, as file names in the order listed.
func (f tagFilterFixture) list(t *testing.T, query string) ([]string, int) {
	t.Helper()
	w := f.do(http.MethodGet, "/api/v1/photos?"+query, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos?%s = %d %s", query, w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	names := make([]string, 0, len(page.Photos))
	for _, photo := range page.Photos {
		names = append(names, photo.FileName)
	}
	return names, page.Total
}

func tagQuery(ids ...int64) string {
	parts := make([]string, 0, len(ids))
	for _, id := range ids {
		parts = append(parts, "tag="+strconv.FormatInt(id, 10))
	}
	return strings.Join(parts, "&")
}

// TestListPhotos_TagAndFavoriteFilters: each filter keeps only the caller's
// own matches among the photos they can read, under every sort and order, in
// the order the unfiltered listing has them, and total counts the matches
// (#4551).
func TestListPhotos_TagAndFavoriteFilters(t *testing.T) {
	f := newTagFilterFixture(t)
	cases := []struct {
		name   string
		filter string
		want   []string
	}{
		{"tag", tagQuery(f.summer), []string{"a.jpg", "b.jpg", "d.jpg"}},
		{"two tags", tagQuery(f.summer, f.garden), []string{"a.jpg", "b.jpg"}},
		{"favorite", "favorite=true", []string{"b.jpg"}},
		{"q and a tag", "q=D.JPG&" + tagQuery(f.summer), []string{"d.jpg"}},
		// q matches the caller's own tags as well as names (#4176); another
		// account's tag never matches.
		{"q matching an own tag", "q=gard", []string{"a.jpg", "b.jpg"}},
		{"q matching another account's tag", "q=hers", []string{}},
		{"tag and favorite", tagQuery(f.garden) + "&favorite=true", []string{"b.jpg"}},
	}
	for _, sort := range []string{"added", "taken", "name", "size"} {
		for _, order := range []string{"asc", "desc"} {
			base := "sort=" + sort + "&order=" + order
			all, _ := f.list(t, base)
			for _, tc := range cases {
				got, total := f.list(t, base+"&"+tc.filter)
				want := slices.DeleteFunc(slices.Clone(all), func(name string) bool { return !slices.Contains(tc.want, name) })
				if !slices.Equal(got, want) || total != len(tc.want) {
					t.Errorf("%s under %s: got %v (total %d), want %v (total %d)", tc.name, base, got, total, want, len(tc.want))
				}
			}
		}
	}
}

func TestListPhotos_TagFilterPages(t *testing.T) {
	f := newTagFilterFixture(t)
	base := "sort=name&order=asc&" + tagQuery(f.summer)
	for _, tc := range []struct {
		page string
		want []string
	}{
		{"offset=0&limit=2", []string{"a.jpg", "b.jpg"}},
		{"offset=2&limit=2", []string{"d.jpg"}},
		{"offset=3&limit=2", []string{}},
	} {
		got, total := f.list(t, base+"&"+tc.page)
		if !slices.Equal(got, tc.want) || total != 3 {
			t.Errorf("%s: got %v of %d, want %v of 3", tc.page, got, total, tc.want)
		}
	}
	w := f.do(http.MethodGet, "/api/v1/photos/timeline?"+tagQuery(f.summer), "")
	var timeline photos.PhotoTimelineResponse
	if err := json.Unmarshal(w.Body.Bytes(), &timeline); err != nil || timeline.Total != 3 {
		t.Errorf("timeline with a tag = %d %s, want a total of 3", w.Code, w.Body.String())
	}
}

// TestListPhotos_TagFavoriteAndTakenRange: a tag, favorites and a capture-date
// range (#4830) AND together, on the listing and its timeline (#3707). Every
// photo but b.jpg fails exactly one test: a.jpg is no favorite, d.jpg was taken
// outside the range, e.jpg has no tag, and private/c.jpg is not bob's to read.
func TestListPhotos_TagFavoriteAndTakenRange(t *testing.T) {
	f := newTagFilterFixture(t)
	ctx := context.Background()
	from := time.Date(2025, time.March, 1, 0, 0, 0, 0, time.UTC)
	to := from.AddDate(0, 1, 0)
	for rel, at := range map[string]time.Time{
		"shared/a.jpg":     from.Add(time.Hour),
		"shared/sub/b.jpg": from.Add(time.Hour),
		"private/c.jpg":    from.Add(time.Hour),
		"shared/d.jpg":     to.Add(time.Hour),
		"shared/e.jpg":     from.Add(time.Hour),
	} {
		if err := f.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: rel, TakenAt: sql.NullTime{Time: at, Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	for _, rel := range []string{"shared/d.jpg", "shared/e.jpg"} {
		if err := f.database.Queries.AddFavorite(ctx, db.AddFavoriteParams{UserID: f.userID, RelPath: rel}); err != nil {
			t.Fatal(err)
		}
	}
	query := tagQuery(f.summer) + "&favorite=true&takenFrom=" + from.Format(time.RFC3339) + "&takenTo=" + to.Format(time.RFC3339)
	if got, total := f.list(t, query); !slices.Equal(got, []string{"b.jpg"}) || total != 1 {
		t.Errorf("got %v of %d, want [b.jpg] of 1", got, total)
	}
	w := f.do(http.MethodGet, "/api/v1/photos/timeline?"+query, "")
	var timeline photos.PhotoTimelineResponse
	if err := json.Unmarshal(w.Body.Bytes(), &timeline); err != nil || timeline.Total != 1 {
		t.Errorf("timeline = %d %s, want a total of 1", w.Code, w.Body.String())
	}
}

// TestListPhotos_TagFilterRefusals: a tag id that is not the caller's, or not
// an id at all, is a 404 on the listing and its timeline.
func TestListPhotos_TagFilterRefusals(t *testing.T) {
	f := newTagFilterFixture(t)
	for _, query := range []string{tagQuery(f.hers), tagQuery(f.summer, f.hers), tagQuery(999999), "tag=abc"} {
		for _, path := range []string{"/api/v1/photos?", "/api/v1/photos/timeline?"} {
			if w := f.do(http.MethodGet, path+query, ""); w.Code != http.StatusNotFound {
				t.Errorf("GET %s%s = %d, want 404", path, query, w.Code)
			}
		}
	}
}
