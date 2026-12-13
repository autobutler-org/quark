// cspell:ignore phototagutil

package albums_test

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/pkg/util/accessutil"

	photospkg "github.com/autobutler-org/quark/internal/photos"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func day(s string) time.Time {
	t, err := time.Parse(albums.DateLayout, s)
	if err != nil {
		panic(err)
	}
	return t
}

// TestMatcher is one case per rule, and the two ways of combining them.
func TestMatcher(t *testing.T) {
	screenshot := albums.Photo{RelPath: "DCIM/Screenshots/IMG_1.PNG", Added: day("2024-03-02")}
	named := albums.Photo{RelPath: "Pictures/Screenshot_20240301.png", Added: day("2024-03-01")}
	holiday := albums.Photo{
		Serial: "USB1", RelPath: "trips/rome/a.jpg", Added: day("2025-01-10"), Taken: day("2024-07-04"), Favorite: true,
		Tags: []int64{3, 7},
	}
	undated := albums.Photo{RelPath: "trips/b.jpg", Added: day("2024-07-05"), Width: 4032, Height: 3024}
	root := albums.Photo{RelPath: "root.jpg", Added: day("2024-06-01"), Tags: []int64{7}}
	screenshot.Width, screenshot.Height = 1170, 2532
	named.Width, named.Height = 1080, 1920
	photos := map[string]albums.Photo{
		"screenshot": screenshot, "named": named, "holiday": holiday, "undated": undated, "root": root,
	}

	tests := []struct {
		name  string
		rules albums.Rules
		want  []string
	}{
		{"no rules match nothing", albums.Rules{}, nil},
		{"taken in July 2024, added standing in for an unknown date",
			albums.Rules{Dates: &albums.DateRule{Field: "taken", From: "2024-07-01", To: "2024-07-31"}},
			[]string{"holiday", "undated"}},
		{"added in 2025",
			albums.Rules{Dates: &albums.DateRule{Field: "added", From: "2025-01-01"}},
			[]string{"holiday"}},
		{"the last day of a range is inside it",
			albums.Rules{Dates: &albums.DateRule{Field: "added", To: "2024-03-01"}},
			[]string{"named"}},
		{"a folder covers what is beneath it, on its own device only",
			albums.Rules{Folders: []photospkg.FolderRule{{Serial: "USB1", Path: "trips"}}},
			[]string{"holiday"}},
		{"a whole device",
			albums.Rules{Folders: []photospkg.FolderRule{{Serial: ""}}},
			[]string{"named", "root", "screenshot", "undated"}},
		{"a folder name at any depth, ignoring case",
			albums.Rules{FolderNames: []string{"screenshots"}},
			[]string{"screenshot"}},
		{"a dot folder name never matches a root-level photo",
			albums.Rules{FolderNames: []string{"."}},
			nil},
		{"favorites", albums.Rules{Favorites: true}, []string{"holiday"}},
		{"file types ignore case",
			albums.Rules{FileTypes: []string{"png"}},
			[]string{"named", "screenshot"}},
		{"a glob over the whole name",
			albums.Rules{NamePatterns: []string{"screenshot*"}},
			[]string{"named"}},
		{"a pattern without a glob character is a substring",
			albums.Rules{NamePatterns: []string{"img_"}},
			[]string{"screenshot"}},
		{"any one of the tags", albums.Rules{Tags: []int64{3, 9}}, []string{"holiday"}},
		{"a tag on two photos", albums.Rules{Tags: []int64{7}}, []string{"holiday", "root"}},
		{"taller than wide at a phone screen's shape, give or take 10%",
			albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 9 / 19.5, AspectTolerance: 0.1}},
			[]string{"screenshot"}},
		{"an exact shape still keeps one a pixel off it",
			albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 9 / 19.5}},
			[]string{"screenshot"}},
		{"a wider tolerance takes a 9:16 screen in too",
			albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 9 / 19.5, AspectTolerance: 0.25}},
			[]string{"named", "screenshot"}},
		{"bounds are inclusive, and an unknown size never matches",
			albums.Rules{Dimensions: &albums.DimensionsRule{MinWidth: 1080, MaxWidth: 1170}},
			[]string{"named", "screenshot"}},
		{"a minimum height alone",
			albums.Rules{Dimensions: &albums.DimensionsRule{MinHeight: 2500}},
			[]string{"screenshot", "undated"}},
		{"a size and a shape together",
			albums.Rules{Dimensions: &albums.DimensionsRule{MinWidth: 2000, Aspect: 4.0 / 3, AspectTolerance: 0.01}},
			[]string{"undated"}},
		{"under any rule, a photo of no known size can match another rule",
			albums.Rules{Match: "any", Favorites: true, Dimensions: &albums.DimensionsRule{MaxWidth: 1080}},
			[]string{"holiday", "named"}},
		{"all rules have to match",
			albums.Rules{FileTypes: []string{"png"}, FolderNames: []string{"Screenshots"}},
			[]string{"screenshot"}},
		{"any rule is enough",
			albums.Rules{Match: "any", Favorites: true, FolderNames: []string{"Screenshots"}},
			[]string{"holiday", "screenshot"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := albums.NewMatcher(tt.rules)
			var got []string
			for name, p := range photos {
				if m.Matches(p) {
					got = append(got, name)
				}
			}
			slices.Sort(got)
			if !slices.Equal(got, tt.want) {
				t.Errorf("matched %v, want %v", got, tt.want)
			}
		})
	}
}

// TestScreenshotsPreset matches what phones and computers name and file
// screenshots, and nothing else, from the file's name and folder alone.
func TestScreenshotsPreset(t *testing.T) {
	m := albums.NewMatcher(albums.Presets()[0].Rules)
	for path, want := range map[string]bool{
		"DCIM/Screenshots/IMG_0001.PNG":                       true,
		"Pictures/Screenshot_20240301-101010_Chrome.jpg":      true,
		"Desktop/Screen Shot 2020-01-02 at 10.11.12.png":      true,
		"Desktop/Screenshot 2024-05-06 at 07.08.09.png":       true,
		"DCIM/Camera/IMG_20240301_101010.jpg":                 false,
		"Pictures/my-screenshots-are-elsewhere/photo.png":     false,
		"Documents/Receipts/Scan_2024-01-01.jpg":              false,
		"Pictures/Screen Shots/Untitled.png":                  true,
		"Pictures/not a screenshot folder/Screenshot_one.png": true,
	} {
		if got := m.Matches(albums.Photo{RelPath: path}); got != want {
			t.Errorf("%s: matched %v, want %v", path, got, want)
		}
	}
}

func TestValidate(t *testing.T) {
	long := strings.Repeat("x", albums.MaxRuleValueBytes+1)
	tests := []struct {
		name  string
		rules albums.Rules
		ok    bool
	}{
		{"one rule", albums.Rules{Favorites: true}, true},
		{"no rule", albums.Rules{}, false},
		{"a date range with nothing in it is no rule", albums.Rules{Dates: &albums.DateRule{Field: "taken"}}, false},
		{"unknown match", albums.Rules{Match: "some", Favorites: true}, false},
		{"unknown date", albums.Rules{Dates: &albums.DateRule{Field: "edited", From: "2024-01-01"}}, false},
		{"not a day", albums.Rules{Dates: &albums.DateRule{Field: "taken", From: "01/02/2024"}}, false},
		{"one day", albums.Rules{Dates: &albums.DateRule{Field: "taken", From: "2024-01-01", To: "2024-01-01"}}, true},
		{"backwards", albums.Rules{Dates: &albums.DateRule{Field: "taken", From: "2024-01-02", To: "2024-01-01"}}, false},
		{"a folder name with a slash", albums.Rules{FolderNames: []string{"a/b"}}, false},
		{"a folder name that is dot", albums.Rules{FolderNames: []string{"."}}, false},
		{"a folder name that is dot-dot", albums.Rules{FolderNames: []string{".."}}, false},
		{"a file type with a dot is cleaned", albums.Rules{FileTypes: []string{".PNG"}}, true},
		{"a file type that is a name", albums.Rules{FileTypes: []string{"photo.png"}}, false},
		{"a broken glob", albums.Rules{NamePatterns: []string{"[a"}}, false},
		{"a value too long", albums.Rules{NamePatterns: []string{long}}, false},
		{"a tag", albums.Rules{Tags: []int64{4}}, true},
		{"a tag id that is not one is dropped, leaving no rule", albums.Rules{Tags: []int64{0, -2}}, false},
		{"a size", albums.Rules{Dimensions: &albums.DimensionsRule{MinWidth: 100, MaxWidth: 100}}, true},
		{"a shape", albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 0.5, AspectTolerance: 0.2}}, true},
		{"an empty dimensions rule is no rule", albums.Rules{Dimensions: &albums.DimensionsRule{}}, false},
		{"a negative side", albums.Rules{Dimensions: &albums.DimensionsRule{MinHeight: -1}}, false},
		{"a side too large", albums.Rules{Dimensions: &albums.DimensionsRule{MaxWidth: albums.MaxRuleDimension + 1}}, false},
		{"a minimum above the maximum", albums.Rules{Dimensions: &albums.DimensionsRule{MinHeight: 200, MaxHeight: 100}}, false},
		{"a minimum with no maximum", albums.Rules{Dimensions: &albums.DimensionsRule{MinWidth: 200}}, true},
		{"a negative aspect", albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: -1}}, false},
		{"an aspect too wide", albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: albums.MaxRuleAspect * 2}}, false},
		{"a tolerance too wide", albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 1, AspectTolerance: 0.6}}, false},
		{"a tolerance with no aspect", albums.Rules{Dimensions: &albums.DimensionsRule{MinWidth: 1, AspectTolerance: 0.1}}, false},
	}
	many := make([]string, albums.MaxRuleValues+1)
	for i := range many {
		many[i] = "t" + strings.Repeat("x", i)
	}
	tests = append(tests, struct {
		name  string
		rules albums.Rules
		ok    bool
	}{"more values than the cap", albums.Rules{FileTypes: many}, false})
	manyTags := make([]int64, albums.MaxRuleValues+1)
	for i := range manyTags {
		manyTags[i] = int64(i + 1)
	}
	tests = append(tests, struct {
		name  string
		rules albums.Rules
		ok    bool
	}{"more tags than the cap", albums.Rules{Tags: manyTags}, false})
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rules := tt.rules
			rules.Normalize()
			err := rules.Validate()
			if (err == nil) != tt.ok {
				t.Fatalf("Validate() = %v, want ok %v", err, tt.ok)
			}
			if err != nil && !errors.Is(err, albums.ErrInvalidRules) {
				t.Errorf("Validate() = %v, want ErrInvalidRules", err)
			}
		})
	}
}

// internalDevice is the internal drive at "/", whose files directory lives
// under HOME.
type internalDevice struct{}

func (internalDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// collectionFullAccess is an admin's access, which filters nothing.
func collectionFullAccess(t *testing.T) accessutil.Access {
	t.Helper()
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	return loaded.Access
}

// library is an internal drive holding paths, and an account.
func library(t *testing.T, paths ...string) (vfs.Registry, db.Querier, *db.DatabaseSqlc, int64) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, p := range paths {
		if err := mem.Write(context.Background(), p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "founder", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	return registry, database.Queries, database, user.ID
}

func paths(photos []photospkg.PhotoSummary) []string {
	var out []string
	for _, p := range photos {
		out = append(out, p.RelPath)
	}
	slices.Sort(out)
	return out
}

// TestList works a collection out of the library, with its exclusions, and
// moves no file and writes no album item.
func TestList(t *testing.T) {
	ctx := context.Background()
	registry, q, _, owner := library(t,
		"DCIM/Screenshots/a.png", "Pictures/Screenshot_1.png", "DCIM/Camera/c.jpg", "notes/readme.txt", "clips/Screenshot_2.mp4")
	created, err := albums.Create(albums.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: albums.PresetScreenshots})
	if err != nil {
		t.Fatal(err)
	}
	if created.Album.Name != "Screenshots" || created.Existed {
		t.Fatalf("Create = %+v, want a new Screenshots collection", created)
	}
	list := func() []string {
		t.Helper()
		got, err := albums.List(albums.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: created.Album, Limit: 50,
		})
		if err != nil {
			t.Fatal(err)
		}
		if got.Total != len(got.Photos) {
			t.Errorf("Total = %d for %d photos", got.Total, len(got.Photos))
		}
		return paths(got.Photos)
	}
	want := []string{"DCIM/Screenshots/a.png", "Pictures/Screenshot_1.png", "clips/Screenshot_2.mp4"}
	if got := list(); !slices.Equal(got, want) {
		t.Fatalf("members = %v, want %v", got, want)
	}

	exclusion := albums.ExclusionParams{Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: "/Pictures/Screenshot_1.png"}
	if err := albums.Exclude(exclusion); err != nil {
		t.Fatal(err)
	}
	if err := albums.Exclude(exclusion); err != nil {
		t.Fatalf("excluding twice: %v", err)
	}
	if got := list(); slices.Contains(got, "Pictures/Screenshot_1.png") {
		t.Errorf("an excluded photo is still listed: %v", got)
	}
	excluded, err := albums.ListExclusions(albums.ListExclusionsParams{Ctx: ctx, Queries: q, Access: collectionFullAccess(t), AlbumID: created.Album.ID})
	if err != nil || len(excluded.Exclusions) != 1 || excluded.Exclusions[0].RelPath != "Pictures/Screenshot_1.png" {
		t.Fatalf("ListExclusions = %+v, %v", excluded, err)
	}
	if err := albums.Restore(exclusion); err != nil {
		t.Fatal(err)
	}
	if got := list(); !slices.Equal(got, want) {
		t.Errorf("after restoring, members = %v, want %v", got, want)
	}
	if n, err := q.CountAlbumItems(ctx, created.Album.ID); err != nil || n != 0 {
		t.Errorf("CountAlbumItems = %d, %v; a collection holds no items", n, err)
	}

	again, err := albums.Create(albums.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: albums.PresetScreenshots})
	if err != nil || !again.Existed || again.Album.ID != created.Album.ID {
		t.Errorf("starting the preset again = %+v, %v; want the one already started", again, err)
	}
}

// TestList_HidesWhatTheCallerCannotOpen: a member's collection neither lists
// nor counts a photo outside what they may read, nor a private one.
func TestList_HidesWhatTheCallerCannotOpen(t *testing.T) {
	ctx := context.Background()
	registry, q, database, owner := library(t, "shared/a.png", "shared/b.png", "private/c.png")
	if err := q.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: owner, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx: ctx, Database: database, Storage: storageutil.NewStorageService(internalDevice{}), Principal: accessutil.Principal{UserID: owner},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: q, UserID: owner, State: visibilityutil.StateArchived, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "shared/b.png"}},
	}); err != nil {
		t.Fatal(err)
	}
	view, err := visibilityutil.Load(visibilityutil.LoadParams{Ctx: ctx, Queries: q, UserID: owner})
	if err != nil {
		t.Fatal(err)
	}
	created, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "PNGs", Rules: albums.Rules{FileTypes: []string{"png"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := albums.List(albums.ListParams{
		Ctx: ctx, Queries: q, Registry: registry, Access: loaded.Access, Visibility: view.View, Album: created.Album, Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got.Total != 1 || !slices.Equal(paths(got.Photos), []string{"shared/a.png"}) {
		t.Errorf("got %d: %v, want only shared/a.png", got.Total, paths(got.Photos))
	}

	// ListExclusions applies the same access and visibility checks so private,
	// archived, and unreadable exclusions do not leak.
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: q, UserID: owner, State: visibilityutil.StatePrivate, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "shared/secret.png"}},
	}); err != nil {
		t.Fatal(err)
	}
	viewWithPrivate, err := visibilityutil.Load(visibilityutil.LoadParams{Ctx: ctx, Queries: q, UserID: owner})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"shared/a.png", "shared/b.png", "shared/secret.png", "private/c.png"} {
		if err := albums.Exclude(albums.ExclusionParams{
			Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: p,
		}); err != nil {
			t.Fatal(err)
		}
	}
	excluded, err := albums.ListExclusions(albums.ListExclusionsParams{
		Ctx: ctx, Queries: q, Access: loaded.Access, Visibility: viewWithPrivate.View, AlbumID: created.Album.ID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(excluded.Exclusions) != 1 || excluded.Exclusions[0].RelPath != "shared/a.png" {
		t.Errorf("ListExclusions = %+v, want only shared/a.png", excluded.Exclusions)
	}
}

// TestList_Favorites reads the owner's favorites.
func TestList_Favorites(t *testing.T) {
	ctx := context.Background()
	registry, q, _, owner := library(t, "a.jpg", "b.jpg")
	if _, err := favorites.ToggleFavorite(ctx, q, owner, "", "b.jpg"); err != nil {
		t.Fatal(err)
	}
	created, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Starred", Rules: albums.Rules{Favorites: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := albums.List(albums.ListParams{
		Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: created.Album, Limit: 50,
	})
	if err != nil || !slices.Equal(paths(got.Photos), []string{"b.jpg"}) {
		t.Errorf("List = %v, %v; want b.jpg", paths(got.Photos), err)
	}
}

// TestList_Dimensions reads each photo's size from what the index stored in
// photo_hashes: a photo whose size is not read yet, or was read and not
// found, does not match.
func TestList_Dimensions(t *testing.T) {
	ctx := context.Background()
	registry, q, _, owner := library(t, "tall.png", "wide.jpg", "unread.png", "no-size.png")
	for _, row := range []struct {
		relPath       string
		width, height sql.NullInt64
	}{
		{"tall.png", sql.NullInt64{Int64: 1170, Valid: true}, sql.NullInt64{Int64: 2532, Valid: true}},
		{"wide.jpg", sql.NullInt64{Int64: 4032, Valid: true}, sql.NullInt64{Int64: 3024, Valid: true}},
		{"unread.png", sql.NullInt64{}, sql.NullInt64{}},
		{"no-size.png", sql.NullInt64{Valid: true}, sql.NullInt64{Valid: true}},
	} {
		if err := q.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: row.relPath, Width: row.width, Height: row.height,
		}); err != nil {
			t.Fatal(err)
		}
	}
	created, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Phone screens",
		Rules: albums.Rules{Dimensions: &albums.DimensionsRule{Aspect: 9 / 19.5, AspectTolerance: 0.1}},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := albums.List(albums.ListParams{
		Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: created.Album, Limit: 50,
	})
	if err != nil || !slices.Equal(paths(got.Photos), []string{"tall.png"}) {
		t.Errorf("List = %v, %v; want tall.png", paths(got.Photos), err)
	}
}

// TestList_Tags reads the owner's own tags by id: a renamed tag still
// matches, a deleted one matches nothing, and another account's tag on the
// same photo, or its id in the rules, never counts.
func TestList_Tags(t *testing.T) {
	ctx := context.Background()
	registry, q, database, owner := library(t, "a.jpg", "b.jpg", "c.jpg")
	other, err := q.CreateUser(ctx, db.CreateUserParams{Username: "guest", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	tag := func(userID int64, name string, relPaths ...string) db.PhotoTag {
		t.Helper()
		var photos []photospkg.TaggedPhoto
		for _, p := range relPaths {
			photos = append(photos, photospkg.TaggedPhoto{RelPath: p})
		}
		applied, err := photospkg.ApplyTags(photospkg.ApplyTagsParams{
			Ctx: ctx, Database: database, UserID: userID, Access: collectionFullAccess(t), Photos: photos, Add: []string{name},
		})
		if err != nil {
			t.Fatal(err)
		}
		return applied.Added[0]
	}
	garden := tag(owner, "Garden", "a.jpg")
	mom := tag(owner, "Mom", "b.jpg")
	theirs := tag(other.ID, "Garden", "c.jpg")

	created, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Family",
		Rules: albums.Rules{Tags: []int64{garden.ID, mom.ID, theirs.ID}},
	})
	if err != nil {
		t.Fatal(err)
	}
	stored, err := albums.Decode(created.Album.Rules)
	if err != nil || !slices.Equal(stored.Tags, []int64{garden.ID, mom.ID}) {
		t.Fatalf("stored tags = %v, %v; want only the owner's %v", stored, err, []int64{garden.ID, mom.ID})
	}
	list := func() []string {
		t.Helper()
		album, err := q.GetAlbum(ctx, db.GetAlbumParams{ID: created.Album.ID, UserID: owner})
		if err != nil {
			t.Fatal(err)
		}
		got, err := albums.List(albums.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: album, Limit: 50,
		})
		if err != nil {
			t.Fatal(err)
		}
		return paths(got.Photos)
	}
	if got := list(); !slices.Equal(got, []string{"a.jpg", "b.jpg"}) {
		t.Fatalf("members = %v, want a.jpg and b.jpg", got)
	}
	if _, err := photospkg.RenameTag(photospkg.RenameTagParams{
		Ctx: ctx, Database: database, UserID: owner, ID: garden.ID, Name: "Yard",
	}); err != nil {
		t.Fatal(err)
	}
	if err := photospkg.DeleteTag(photospkg.DeleteTagParams{
		Ctx: ctx, Database: database, UserID: owner, ID: mom.ID,
	}); err != nil {
		t.Fatal(err)
	}
	if got := list(); !slices.Equal(got, []string{"a.jpg"}) {
		t.Errorf("after a rename and a delete, members = %v, want a.jpg", got)
	}

	_, err = albums.SetRules(albums.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: created.Album.ID, Rules: albums.Rules{Tags: []int64{theirs.ID}},
	})
	if !errors.Is(err, albums.ErrInvalidRules) {
		t.Errorf("rules naming only another account's tag = %v, want ErrInvalidRules", err)
	}
}

// TestConvert pins a collection's members as album items, and leaves an
// ordinary album that no longer follows its rules.
func TestConvert(t *testing.T) {
	ctx := context.Background()
	registry, q, database, owner := library(t, "Scans/r1.jpg", "Scans/r2.jpg", "DCIM/c.jpg")
	created, err := albums.Create(albums.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: albums.PresetDocuments})
	if err != nil {
		t.Fatal(err)
	}
	if err := albums.Exclude(albums.ExclusionParams{Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: "Scans/r2.jpg"}); err != nil {
		t.Fatal(err)
	}
	converted, err := albums.Convert(albums.ConvertParams{
		DB: database.Db,
		ListParams: albums.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: created.Album,
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if converted.Pinned != 1 || converted.Album.Rules.Valid || converted.Album.SmartType.Valid {
		t.Fatalf("Convert = %+v, want one photo pinned into an ordinary album", converted)
	}
	items, err := albums.ListItems(ctx, albums.ListItemsParams{Queries: q, Access: collectionFullAccess(t), AlbumID: created.Album.ID})
	if err != nil || len(items.Items) != 1 || items.Items[0].RelPath != "Scans/r1.jpg" {
		t.Fatalf("items = %+v, %v; want Scans/r1.jpg", items.Items, err)
	}
	if left, _ := q.ListAlbumExclusions(ctx, created.Album.ID); len(left) != 0 {
		t.Errorf("exclusions left after converting: %+v", left)
	}

	// The album is ordinary now: converting again or listing it as a
	// collection is refused, and the preset can be started afresh.
	_, err = albums.Convert(albums.ConvertParams{
		DB:         database.Db,
		ListParams: albums.ListParams{Ctx: ctx, Queries: q, Registry: registry, Access: collectionFullAccess(t), Album: converted.Album, Limit: math.MaxInt},
	})
	if !errors.Is(err, albums.ErrNotCollection) {
		t.Errorf("converting an album = %v, want ErrNotCollection", err)
	}
	if _, err := albums.SetRules(albums.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: converted.Album.ID, Rules: albums.Rules{Favorites: true},
	}); !errors.Is(err, albums.ErrNotCollection) {
		t.Errorf("SetRules on an album = %v, want ErrNotCollection", err)
	}
	if _, err := albums.Create(albums.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: albums.PresetDocuments}); !errors.Is(err, albums.ErrNameConflict) {
		t.Errorf("a new Documents preset beside the converted Documents album = %v, want ErrNameConflict", err)
	}
}

// TestSetRules replaces the rules after checking them.
func TestSetRules(t *testing.T) {
	ctx := context.Background()
	_, q, _, owner := library(t)
	created, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Mine", Rules: albums.Rules{FileTypes: []string{".PNG", "png"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, err := albums.Decode(created.Album.Rules)
	if err != nil || !slices.Equal(rules.FileTypes, []string{"png"}) {
		t.Fatalf("stored rules = %+v, %v; want them normalized", rules, err)
	}
	if _, err := albums.SetRules(albums.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: created.Album.ID, Rules: albums.Rules{},
	}); !errors.Is(err, albums.ErrInvalidRules) {
		t.Errorf("SetRules with no rule = %v, want ErrInvalidRules", err)
	}
	set, err := albums.SetRules(albums.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner + 1, AlbumID: created.Album.ID, Rules: albums.Rules{Favorites: true},
	})
	if !errors.Is(err, albums.ErrNotCollection) {
		t.Errorf("another account's SetRules = %+v, %v; want ErrNotCollection", set, err)
	}
	if _, err := albums.Create(albums.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: "faces"}); !errors.Is(err, albums.ErrUnknownPreset) {
		t.Errorf("an unknown preset = %v, want ErrUnknownPreset", err)
	}
}

type racingQuerier struct {
	db.Querier
	once sync.Once
	race func()
}

func (r *racingQuerier) CreateCollection(ctx context.Context, arg db.CreateCollectionParams) (db.PhotoAlbum, error) {
	r.once.Do(r.race)
	return r.Querier.CreateCollection(ctx, arg)
}

// TestCreate_PresetRaceReturnsExisting verifies that when two requests start
// the same preset concurrently and the second hits a unique-constraint
// conflict on insert, it recovers and returns the existing preset.
func TestCreate_PresetRaceReturnsExisting(t *testing.T) {
	ctx := context.Background()
	_, q, _, owner := library(t)
	var winner db.PhotoAlbum
	racer := &racingQuerier{
		Querier: q,
		race: func() {
			created, err := albums.Create(albums.CreateParams{
				Ctx: ctx, Queries: q, UserID: owner, Preset: albums.PresetScreenshots,
			})
			if err != nil {
				t.Errorf("winning preset create failed: %v", err)
				return
			}
			winner = created.Album
		},
	}
	got, err := albums.Create(albums.CreateParams{
		Ctx: ctx, Queries: racer, UserID: owner, Preset: albums.PresetScreenshots,
	})
	if err != nil {
		t.Fatalf("losing preset create = %v, want existing preset", err)
	}
	if !got.Existed || got.Album.ID != winner.ID {
		t.Errorf("losing preset create = %+v, want Existed=true and album %d", got, winner.ID)
	}
}
