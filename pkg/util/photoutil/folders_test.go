package photoutil_test

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

// folderLibrary is a Camera folder and a Downloads/icons folder on both the
// internal drive and the USB drive, with a document beside them.
func folderLibrary(t *testing.T) photoutil.ListPhotosParams {
	t.Helper()
	files := map[string]string{
		"Camera/a.jpg":              "x",
		"Camera/2024/b.jpg":         "x",
		"Cameras/c.jpg":             "x",
		"Downloads/icons/d.png":     "x",
		"Downloads/photo/e.jpg":     "x",
		"Downloads/icons/notes":     "x",
		"Downloads/icons/sub/f.png": "x",
	}
	return photoutil.ListPhotosParams{
		Ctx: context.Background(), Registry: twoDevices(t, files, files), Access: systemAccess(t),
		Sort: photoutil.SortName, Order: photoutil.OrderAsc, Limit: 200,
	}
}

// listed is every photo a listing returns, as serial:path, sorted.
func listed(t *testing.T, params photoutil.ListPhotosParams) []string {
	t.Helper()
	page, err := photoutil.ListPhotos(params)
	if err != nil {
		t.Fatal(err)
	}
	if page.Total != len(page.Photos) {
		t.Fatalf("total %d, listed %d", page.Total, len(page.Photos))
	}
	var got []string
	for _, p := range page.Photos {
		got = append(got, p.Serial+":"+p.RelPath)
	}
	slices.Sort(got)
	return got
}

// TestListPhotos_ExcludedFolders: excluding Downloads/icons on the internal
// drive drops it and its subfolders from the listing, and from a search,
// and keeps the USB drive's folder of the same name (#4172).
func TestListPhotos_ExcludedFolders(t *testing.T) {
	params := folderLibrary(t)
	params.Folders = &photoutil.FolderFilter{Folders: []photoutil.FolderRule{{Path: "Downloads/icons"}}}
	want := []string{
		":Camera/2024/b.jpg", ":Camera/a.jpg", ":Cameras/c.jpg", ":Downloads/photo/e.jpg",
		usbSerial + ":Camera/2024/b.jpg", usbSerial + ":Camera/a.jpg", usbSerial + ":Cameras/c.jpg",
		usbSerial + ":Downloads/icons/d.png", usbSerial + ":Downloads/icons/sub/f.png", usbSerial + ":Downloads/photo/e.jpg",
	}
	if got := listed(t, params); !slices.Equal(got, want) {
		t.Errorf("listed %v\nwant %v", got, want)
	}

	params.Query = ".png"
	want = []string{usbSerial + ":Downloads/icons/d.png", usbSerial + ":Downloads/icons/sub/f.png"}
	if got := listed(t, params); !slices.Equal(got, want) {
		t.Errorf("search listed %v, want %v", got, want)
	}
}

// TestListPhotos_OnlyFolders: only Camera on the USB drive lists what is in
// that folder and beneath it there, and not Cameras, whose name merely starts
// the same (#4172).
func TestListPhotos_OnlyFolders(t *testing.T) {
	params := folderLibrary(t)
	params.Folders = &photoutil.FolderFilter{
		Mode:    photoutil.FolderModeInclude,
		Folders: []photoutil.FolderRule{{Serial: usbSerial, Path: "Camera"}},
	}
	want := []string{usbSerial + ":Camera/2024/b.jpg", usbSerial + ":Camera/a.jpg"}
	if got := listed(t, params); !slices.Equal(got, want) {
		t.Errorf("listed %v, want %v", got, want)
	}
}

// TestListPhotos_EmptyFilterListsEverything: an account that picked a mode
// but no folders, in either mode, still sees its whole library.
func TestListPhotos_EmptyFilterListsEverything(t *testing.T) {
	params := folderLibrary(t)
	all := listed(t, params)
	for _, mode := range []string{photoutil.FolderModeExclude, photoutil.FolderModeInclude} {
		params.Folders = &photoutil.FolderFilter{Mode: mode}
		if got := listed(t, params); !slices.Equal(got, all) {
			t.Errorf("mode %s listed %v, want %v", mode, got, all)
		}
	}
}

func TestFolderFilter_Validate(t *testing.T) {
	long := strings.Repeat("a", photoutil.MaxFolderRulePathBytes+1)
	many := make([]photoutil.FolderRule, photoutil.MaxFolderRules+1)
	for i := range many {
		many[i] = photoutil.FolderRule{Path: strings.Repeat("a", i+1)}
	}
	for name, filter := range map[string]*photoutil.FolderFilter{
		"unknown mode": {Mode: "some"},
		"too many":     {Folders: many},
		"long path":    {Folders: []photoutil.FolderRule{{Path: long}}},
		"unclean path": {Folders: []photoutil.FolderRule{{Path: "/Camera"}}},
		"twice":        {Folders: []photoutil.FolderRule{{Path: "Camera"}, {Path: "Camera"}}},
	} {
		if err := filter.Validate(); !errors.Is(err, photoutil.ErrInvalidFolderFilter) {
			t.Errorf("%s: Validate = %v, want ErrInvalidFolderFilter", name, err)
		}
	}
	ok := &photoutil.FolderFilter{Mode: photoutil.FolderModeInclude, Folders: []photoutil.FolderRule{
		{Path: "Camera"}, {Serial: usbSerial, Path: "Camera"}, {Serial: usbSerial},
	}}
	if err := ok.Validate(); err != nil {
		t.Errorf("Validate = %v", err)
	}
}

// TestMoveFolderRules_FollowsTheFolder: renaming or moving a folder in Files
// keeps every account's rule on it and beneath it pointed at it, onto
// another drive too, and leaves the rest of each account's settings as they
// were stored (#4172).
func TestMoveFolderRules_FollowsTheFolder(t *testing.T) {
	ctx := context.Background()
	queries := dbtest.NewDB(t).Queries
	stored := map[string]string{
		"alice": `{"themeColor":"teal","futureField":1,"photoFolders":{"folders":[` +
			`{"serial":"","path":"Downloads/icons"},{"serial":"","path":"Downloads/icons/sub"},` +
			`{"serial":"","path":"Downloads/icons2"},{"serial":"` + usbSerial + `","path":"Downloads/icons"}]}}`,
		"bob":   `{"themeColor":"","photoFolders":{"mode":"include","folders":[{"serial":"","path":"Camera"}]}}`,
		"carol": `{"themeColor":""}`,
	}
	ids := map[string]int64{}
	for name, settings := range stored {
		user, err := queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		ids[name] = user.ID
		if err := queries.SetUserSettings(ctx, db.SetUserSettingsParams{UserID: user.ID, Settings: settings}); err != nil {
			t.Fatal(err)
		}
	}

	result, err := photoutil.MoveFolderRules(photoutil.MoveFolderRulesParams{
		Ctx: ctx, Queries: queries, OldPath: "/Downloads/icons", NewSerial: usbSerial, NewPath: "Archive/icons",
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.Accounts != 1 {
		t.Errorf("Accounts = %d, want 1", result.Accounts)
	}

	read := func(name string) map[string]json.RawMessage {
		t.Helper()
		raw, err := queries.GetUserSettings(ctx, ids[name])
		if err != nil {
			t.Fatal(err)
		}
		var fields map[string]json.RawMessage
		if err := json.Unmarshal([]byte(raw), &fields); err != nil {
			t.Fatal(err)
		}
		return fields
	}
	alice := read("alice")
	var filter photoutil.FolderFilter
	if err := json.Unmarshal(alice["photoFolders"], &filter); err != nil {
		t.Fatal(err)
	}
	want := []photoutil.FolderRule{
		{Serial: usbSerial, Path: "Archive/icons"}, {Serial: usbSerial, Path: "Archive/icons/sub"},
		{Path: "Downloads/icons2"}, {Serial: usbSerial, Path: "Downloads/icons"},
	}
	if !slices.Equal(filter.Folders, want) {
		t.Errorf("alice's folders = %v, want %v", filter.Folders, want)
	}
	if string(alice["futureField"]) != "1" || string(alice["themeColor"]) != `"teal"` {
		t.Errorf("alice's other settings changed: %v", alice)
	}
	for _, name := range []string{"bob", "carol"} {
		raw, err := queries.GetUserSettings(ctx, ids[name])
		if err != nil {
			t.Fatal(err)
		}
		if raw != stored[name] {
			t.Errorf("%s's settings were rewritten: %s", name, raw)
		}
	}
}
