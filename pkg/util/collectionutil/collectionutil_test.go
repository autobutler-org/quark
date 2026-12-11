// cspell:ignore phototagutil

package collectionutil_test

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

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func day(s string) time.Time {
	t, err := time.Parse(collectionutil.DateLayout, s)
	if err != nil {
		panic(err)
	}
	return t
}

// TestMatcher is one case per rule, and the two ways of combining them.
func TestMatcher(t *testing.T) {
	screenshot := collectionutil.Photo{RelPath: "DCIM/Screenshots/IMG_1.PNG", Added: day("2024-03-02")}
	named := collectionutil.Photo{RelPath: "Pictures/Screenshot_20240301.png", Added: day("2024-03-01")}
	holiday := collectionutil.Photo{
		Serial: "USB1", RelPath: "trips/rome/a.jpg", Added: day("2025-01-10"), Taken: day("2024-07-04"), Favorite: true,
		Tags: []int64{3, 7},
	}
	undated := collectionutil.Photo{RelPath: "trips/b.jpg", Added: day("2024-07-05")}
	root := collectionutil.Photo{RelPath: "root.jpg", Added: day("2024-06-01"), Tags: []int64{7}}
	photos := map[string]collectionutil.Photo{
		"screenshot": screenshot, "named": named, "holiday": holiday, "undated": undated, "root": root,
	}

	tests := []struct {
		name  string
		rules collectionutil.Rules
		want  []string
	}{
		{"no rules match nothing", collectionutil.Rules{}, nil},
		{"taken in July 2024, added standing in for an unknown date",
			collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "taken", From: "2024-07-01", To: "2024-07-31"}},
			[]string{"holiday", "undated"}},
		{"added in 2025",
			collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "added", From: "2025-01-01"}},
			[]string{"holiday"}},
		{"the last day of a range is inside it",
			collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "added", To: "2024-03-01"}},
			[]string{"named"}},
		{"a folder covers what is beneath it, on its own device only",
			collectionutil.Rules{Folders: []photoutil.FolderRule{{Serial: "USB1", Path: "trips"}}},
			[]string{"holiday"}},
		{"a whole device",
			collectionutil.Rules{Folders: []photoutil.FolderRule{{Serial: ""}}},
			[]string{"named", "root", "screenshot", "undated"}},
		{"a folder name at any depth, ignoring case",
			collectionutil.Rules{FolderNames: []string{"screenshots"}},
			[]string{"screenshot"}},
		{"a dot folder name never matches a root-level photo",
			collectionutil.Rules{FolderNames: []string{"."}},
			nil},
		{"favorites", collectionutil.Rules{Favorites: true}, []string{"holiday"}},
		{"file types ignore case",
			collectionutil.Rules{FileTypes: []string{"png"}},
			[]string{"named", "screenshot"}},
		{"a glob over the whole name",
			collectionutil.Rules{NamePatterns: []string{"screenshot*"}},
			[]string{"named"}},
		{"a pattern without a glob character is a substring",
			collectionutil.Rules{NamePatterns: []string{"img_"}},
			[]string{"screenshot"}},
		{"any one of the tags", collectionutil.Rules{Tags: []int64{3, 9}}, []string{"holiday"}},
		{"a tag on two photos", collectionutil.Rules{Tags: []int64{7}}, []string{"holiday", "root"}},
		{"all rules have to match",
			collectionutil.Rules{FileTypes: []string{"png"}, FolderNames: []string{"Screenshots"}},
			[]string{"screenshot"}},
		{"any rule is enough",
			collectionutil.Rules{Match: "any", Favorites: true, FolderNames: []string{"Screenshots"}},
			[]string{"holiday", "screenshot"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := collectionutil.NewMatcher(tt.rules)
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
	m := collectionutil.NewMatcher(collectionutil.Presets()[0].Rules)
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
		if got := m.Matches(collectionutil.Photo{RelPath: path}); got != want {
			t.Errorf("%s: matched %v, want %v", path, got, want)
		}
	}
}

func TestValidate(t *testing.T) {
	long := strings.Repeat("x", collectionutil.MaxRuleValueBytes+1)
	tests := []struct {
		name  string
		rules collectionutil.Rules
		ok    bool
	}{
		{"one rule", collectionutil.Rules{Favorites: true}, true},
		{"no rule", collectionutil.Rules{}, false},
		{"a date range with nothing in it is no rule", collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "taken"}}, false},
		{"unknown match", collectionutil.Rules{Match: "some", Favorites: true}, false},
		{"unknown date", collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "edited", From: "2024-01-01"}}, false},
		{"not a day", collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "taken", From: "01/02/2024"}}, false},
		{"one day", collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "taken", From: "2024-01-01", To: "2024-01-01"}}, true},
		{"backwards", collectionutil.Rules{Dates: &collectionutil.DateRule{Field: "taken", From: "2024-01-02", To: "2024-01-01"}}, false},
		{"a folder name with a slash", collectionutil.Rules{FolderNames: []string{"a/b"}}, false},
		{"a folder name that is dot", collectionutil.Rules{FolderNames: []string{"."}}, false},
		{"a folder name that is dot-dot", collectionutil.Rules{FolderNames: []string{".."}}, false},
		{"a file type with a dot is cleaned", collectionutil.Rules{FileTypes: []string{".PNG"}}, true},
		{"a file type that is a name", collectionutil.Rules{FileTypes: []string{"photo.png"}}, false},
		{"a broken glob", collectionutil.Rules{NamePatterns: []string{"[a"}}, false},
		{"a value too long", collectionutil.Rules{NamePatterns: []string{long}}, false},
		{"a tag", collectionutil.Rules{Tags: []int64{4}}, true},
		{"a tag id that is not one is dropped, leaving no rule", collectionutil.Rules{Tags: []int64{0, -2}}, false},
	}
	many := make([]string, collectionutil.MaxRuleValues+1)
	for i := range many {
		many[i] = "t" + strings.Repeat("x", i)
	}
	tests = append(tests, struct {
		name  string
		rules collectionutil.Rules
		ok    bool
	}{"more values than the cap", collectionutil.Rules{FileTypes: many}, false})
	manyTags := make([]int64, collectionutil.MaxRuleValues+1)
	for i := range manyTags {
		manyTags[i] = int64(i + 1)
	}
	tests = append(tests, struct {
		name  string
		rules collectionutil.Rules
		ok    bool
	}{"more tags than the cap", collectionutil.Rules{Tags: manyTags}, false})
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rules := tt.rules
			rules.Normalize()
			err := rules.Validate()
			if (err == nil) != tt.ok {
				t.Fatalf("Validate() = %v, want ok %v", err, tt.ok)
			}
			if err != nil && !errors.Is(err, collectionutil.ErrInvalidRules) {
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

// fullAccess is an admin's access, which filters nothing.
func fullAccess(t *testing.T) accessutil.Access {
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

func paths(photos []photoutil.PhotoSummary) []string {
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
	created, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: collectionutil.PresetScreenshots})
	if err != nil {
		t.Fatal(err)
	}
	if created.Album.Name != "Screenshots" || created.Existed {
		t.Fatalf("Create = %+v, want a new Screenshots collection", created)
	}
	list := func() []string {
		t.Helper()
		got, err := collectionutil.List(collectionutil.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: fullAccess(t), Album: created.Album, Limit: 50,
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

	exclusion := collectionutil.ExclusionParams{Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: "/Pictures/Screenshot_1.png"}
	if err := collectionutil.Exclude(exclusion); err != nil {
		t.Fatal(err)
	}
	if err := collectionutil.Exclude(exclusion); err != nil {
		t.Fatalf("excluding twice: %v", err)
	}
	if got := list(); slices.Contains(got, "Pictures/Screenshot_1.png") {
		t.Errorf("an excluded photo is still listed: %v", got)
	}
	excluded, err := collectionutil.ListExclusions(collectionutil.ListExclusionsParams{Ctx: ctx, Queries: q, Access: fullAccess(t), AlbumID: created.Album.ID})
	if err != nil || len(excluded.Exclusions) != 1 || excluded.Exclusions[0].RelPath != "Pictures/Screenshot_1.png" {
		t.Fatalf("ListExclusions = %+v, %v", excluded, err)
	}
	if err := collectionutil.Restore(exclusion); err != nil {
		t.Fatal(err)
	}
	if got := list(); !slices.Equal(got, want) {
		t.Errorf("after restoring, members = %v, want %v", got, want)
	}
	if n, err := q.CountAlbumItems(ctx, created.Album.ID); err != nil || n != 0 {
		t.Errorf("CountAlbumItems = %d, %v; a collection holds no items", n, err)
	}

	again, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: collectionutil.PresetScreenshots})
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
	created, err := collectionutil.Create(collectionutil.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "PNGs", Rules: collectionutil.Rules{FileTypes: []string{"png"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := collectionutil.List(collectionutil.ListParams{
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
		if err := collectionutil.Exclude(collectionutil.ExclusionParams{
			Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: p,
		}); err != nil {
			t.Fatal(err)
		}
	}
	excluded, err := collectionutil.ListExclusions(collectionutil.ListExclusionsParams{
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
	if _, err := favoritesutil.ToggleFavorite(ctx, q, owner, "", "b.jpg"); err != nil {
		t.Fatal(err)
	}
	created, err := collectionutil.Create(collectionutil.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Starred", Rules: collectionutil.Rules{Favorites: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := collectionutil.List(collectionutil.ListParams{
		Ctx: ctx, Queries: q, Registry: registry, Access: fullAccess(t), Album: created.Album, Limit: 50,
	})
	if err != nil || !slices.Equal(paths(got.Photos), []string{"b.jpg"}) {
		t.Errorf("List = %v, %v; want b.jpg", paths(got.Photos), err)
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
		var photos []phototagutil.Photo
		for _, p := range relPaths {
			photos = append(photos, phototagutil.Photo{RelPath: p})
		}
		applied, err := phototagutil.ApplyTags(phototagutil.ApplyTagsParams{
			Ctx: ctx, Database: database, UserID: userID, Access: fullAccess(t), Photos: photos, Add: []string{name},
		})
		if err != nil {
			t.Fatal(err)
		}
		return applied.Added[0]
	}
	garden := tag(owner, "Garden", "a.jpg")
	mom := tag(owner, "Mom", "b.jpg")
	theirs := tag(other.ID, "Garden", "c.jpg")

	created, err := collectionutil.Create(collectionutil.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Family",
		Rules: collectionutil.Rules{Tags: []int64{garden.ID, mom.ID, theirs.ID}},
	})
	if err != nil {
		t.Fatal(err)
	}
	stored, err := collectionutil.Decode(created.Album.Rules)
	if err != nil || !slices.Equal(stored.Tags, []int64{garden.ID, mom.ID}) {
		t.Fatalf("stored tags = %v, %v; want only the owner's %v", stored, err, []int64{garden.ID, mom.ID})
	}
	list := func() []string {
		t.Helper()
		album, err := q.GetAlbum(ctx, db.GetAlbumParams{ID: created.Album.ID, UserID: owner})
		if err != nil {
			t.Fatal(err)
		}
		got, err := collectionutil.List(collectionutil.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: fullAccess(t), Album: album, Limit: 50,
		})
		if err != nil {
			t.Fatal(err)
		}
		return paths(got.Photos)
	}
	if got := list(); !slices.Equal(got, []string{"a.jpg", "b.jpg"}) {
		t.Fatalf("members = %v, want a.jpg and b.jpg", got)
	}
	if _, err := phototagutil.RenameTag(phototagutil.RenameTagParams{
		Ctx: ctx, Database: database, UserID: owner, ID: garden.ID, Name: "Yard",
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := phototagutil.DeleteTag(phototagutil.DeleteTagParams{
		Ctx: ctx, Database: database, UserID: owner, ID: mom.ID,
	}); err != nil {
		t.Fatal(err)
	}
	if got := list(); !slices.Equal(got, []string{"a.jpg"}) {
		t.Errorf("after a rename and a delete, members = %v, want a.jpg", got)
	}

	_, err = collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: created.Album.ID, Rules: collectionutil.Rules{Tags: []int64{theirs.ID}},
	})
	if !errors.Is(err, collectionutil.ErrInvalidRules) {
		t.Errorf("rules naming only another account's tag = %v, want ErrInvalidRules", err)
	}
}

// TestConvert pins a collection's members as album items, and leaves an
// ordinary album that no longer follows its rules.
func TestConvert(t *testing.T) {
	ctx := context.Background()
	registry, q, database, owner := library(t, "Scans/r1.jpg", "Scans/r2.jpg", "DCIM/c.jpg")
	created, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: collectionutil.PresetDocuments})
	if err != nil {
		t.Fatal(err)
	}
	if err := collectionutil.Exclude(collectionutil.ExclusionParams{Ctx: ctx, Queries: q, AlbumID: created.Album.ID, RelPath: "Scans/r2.jpg"}); err != nil {
		t.Fatal(err)
	}
	converted, err := collectionutil.Convert(collectionutil.ConvertParams{
		DB: database.Db,
		ListParams: collectionutil.ListParams{
			Ctx: ctx, Queries: q, Registry: registry, Access: fullAccess(t), Album: created.Album,
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if converted.Pinned != 1 || converted.Album.Rules.Valid || converted.Album.SmartType.Valid {
		t.Fatalf("Convert = %+v, want one photo pinned into an ordinary album", converted)
	}
	items, err := albumutil.ListItems(ctx, albumutil.ListItemsParams{Queries: q, Access: fullAccess(t), AlbumID: created.Album.ID})
	if err != nil || len(items.Items) != 1 || items.Items[0].RelPath != "Scans/r1.jpg" {
		t.Fatalf("items = %+v, %v; want Scans/r1.jpg", items.Items, err)
	}
	if left, _ := q.ListAlbumExclusions(ctx, created.Album.ID); len(left) != 0 {
		t.Errorf("exclusions left after converting: %+v", left)
	}

	// The album is ordinary now: converting again or listing it as a
	// collection is refused, and the preset can be started afresh.
	_, err = collectionutil.Convert(collectionutil.ConvertParams{
		DB:         database.Db,
		ListParams: collectionutil.ListParams{Ctx: ctx, Queries: q, Registry: registry, Access: fullAccess(t), Album: converted.Album, Limit: math.MaxInt},
	})
	if !errors.Is(err, collectionutil.ErrNotCollection) {
		t.Errorf("converting an album = %v, want ErrNotCollection", err)
	}
	if _, err := collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: converted.Album.ID, Rules: collectionutil.Rules{Favorites: true},
	}); !errors.Is(err, collectionutil.ErrNotCollection) {
		t.Errorf("SetRules on an album = %v, want ErrNotCollection", err)
	}
	if _, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: collectionutil.PresetDocuments}); !errors.Is(err, albumutil.ErrNameConflict) {
		t.Errorf("a new Documents preset beside the converted Documents album = %v, want ErrNameConflict", err)
	}
}

// TestSetRules replaces the rules after checking them.
func TestSetRules(t *testing.T) {
	ctx := context.Background()
	_, q, _, owner := library(t)
	created, err := collectionutil.Create(collectionutil.CreateParams{
		Ctx: ctx, Queries: q, UserID: owner, Name: "Mine", Rules: collectionutil.Rules{FileTypes: []string{".PNG", "png"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, err := collectionutil.Decode(created.Album.Rules)
	if err != nil || !slices.Equal(rules.FileTypes, []string{"png"}) {
		t.Fatalf("stored rules = %+v, %v; want them normalized", rules, err)
	}
	if _, err := collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner, AlbumID: created.Album.ID, Rules: collectionutil.Rules{},
	}); !errors.Is(err, collectionutil.ErrInvalidRules) {
		t.Errorf("SetRules with no rule = %v, want ErrInvalidRules", err)
	}
	set, err := collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx: ctx, Queries: q, UserID: owner + 1, AlbumID: created.Album.ID, Rules: collectionutil.Rules{Favorites: true},
	})
	if !errors.Is(err, collectionutil.ErrNotCollection) {
		t.Errorf("another account's SetRules = %+v, %v; want ErrNotCollection", set, err)
	}
	if _, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: q, UserID: owner, Preset: "faces"}); !errors.Is(err, collectionutil.ErrUnknownPreset) {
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
			created, err := collectionutil.Create(collectionutil.CreateParams{
				Ctx: ctx, Queries: q, UserID: owner, Preset: collectionutil.PresetScreenshots,
			})
			if err != nil {
				t.Errorf("winning preset create failed: %v", err)
				return
			}
			winner = created.Album
		},
	}
	got, err := collectionutil.Create(collectionutil.CreateParams{
		Ctx: ctx, Queries: racer, UserID: owner, Preset: collectionutil.PresetScreenshots,
	})
	if err != nil {
		t.Fatalf("losing preset create = %v, want existing preset", err)
	}
	if !got.Existed || got.Album.ID != winner.ID {
		t.Errorf("losing preset create = %+v, want Existed=true and album %d", got, winner.ID)
	}
}
