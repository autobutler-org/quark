package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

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
