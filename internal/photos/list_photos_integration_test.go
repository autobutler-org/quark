package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestListPhotos_SortAndOrder verifies sort and order query parameters reach
// the service and that sort=taken reports takenAt and pendingDates (#2592).
func TestListPhotos_SortAndOrder(t *testing.T) {
	t.Parallel()
	reg, mem := testkit.NewMemRegistry(t)
	database := dbtest.NewDB(t)
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    database,
			VFSRegistry: reg,
		})),
	)

	ctx := context.Background()
	taken := map[string]time.Time{
		"charlie.jpg": time.Date(2019, 7, 4, 12, 0, 0, 0, time.UTC),
		"alpha.jpg":   time.Date(2023, 1, 1, 12, 0, 0, 0, time.UTC),
	}
	for _, name := range []string{"charlie.jpg", "alpha.jpg"} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
		if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: name, TakenAt: sql.NullTime{Time: taken[name], Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}

	cases := []struct {
		name        string
		query       string
		wantFirst   string
		wantTakenAt int64
	}{
		{"name asc", "?sort=name&order=asc", "alpha.jpg", 0},
		{"taken asc", "?sort=taken&order=asc", "charlie.jpg", taken["charlie.jpg"].Unix()},
		{"taken desc", "?sort=taken&order=desc", "alpha.jpg", taken["alpha.jpg"].Unix()},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos"+tc.query, nil)
			if w.Code != http.StatusOK {
				t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
			}
			var resp photos.PaginatedPhotosResponse
			if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
				t.Fatalf("unmarshal: %v", err)
			}
			if len(resp.Photos) != 2 || resp.Photos[0].FileName != tc.wantFirst {
				t.Fatalf("photos = %+v, want %q first", resp.Photos, tc.wantFirst)
			}
			if resp.Photos[0].TakenAt != tc.wantTakenAt {
				t.Errorf("first takenAt = %d, want %d", resp.Photos[0].TakenAt, tc.wantTakenAt)
			}
			if resp.PendingDates != 0 {
				t.Errorf("pendingDates = %d, want 0", resp.PendingDates)
			}
		})
	}
}

// TestListPhotos_IncludeVideosIsOptIn pins #3428's contract: a plain listing
// is images only, which is all an app installed before videos were listed can
// open, and includeVideos=true adds the videos, each flagged isVideo.
func TestListPhotos_IncludeVideosIsOptIn(t *testing.T) {
	t.Parallel()
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	for name, content := range map[string]string{"a.jpg": "img", "clip.mp4": "vid"} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
	}
	list := func(url string) map[string]bool {
		t.Helper()
		w := doPhotosReq(engine, http.MethodGet, url, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("%s returned %d: %s", url, w.Code, w.Body.String())
		}
		var resp photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatalf("unmarshal: %v", err)
		}
		got := map[string]bool{}
		for _, p := range resp.Photos {
			got[p.FileName] = p.IsVideo
		}
		if resp.Total != len(got) {
			t.Errorf("%s: total %d, listed %d", url, resp.Total, len(got))
		}
		return got
	}

	if got := list("/api/v1/photos"); len(got) != 1 || got["a.jpg"] {
		t.Errorf("plain listing = %v, want only a.jpg as a photo", got)
	}
	got := list("/api/v1/photos?includeVideos=true")
	if len(got) != 2 || got["a.jpg"] || !got["clip.mp4"] {
		t.Errorf("includeVideos listing = %v, want a.jpg as a photo and clip.mp4 as a video", got)
	}
}

// TestListPhotos_SkipsBackups omits backup runs under backups/ while keeping
// photos inside nested user folders named backups (#4372).
func TestListPhotos_SkipsBackups(t *testing.T) {
	t.Parallel()
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	for _, relPath := range []string{
		"/a.jpg",
		"/albums/backups/nested.jpg",
		"/backups/2026-11-09 06.38/Quark/copy.jpg",
	} {
		if err := mem.Write(ctx, relPath, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", relPath, err)
		}
	}

	w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
	}
	var resp photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	got := map[string]bool{}
	for _, p := range resp.Photos {
		got[p.RelPath] = true
	}
	if len(got) != 2 || !got["a.jpg"] || !got["albums/backups/nested.jpg"] {
		t.Fatalf("photos = %v, want a.jpg and albums/backups/nested.jpg only", got)
	}
}

// TestListPhotos_CarriesRotation: each photo carries its saved rotation, the
// half of the thumbnail version a client cannot get from the mtime (#4217).
func TestListPhotos_CarriesRotation(t *testing.T) {
	t.Parallel()
	reg, mem := testkit.NewMemRegistry(t)
	database := dbtest.NewDB(t)
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    database,
			VFSRegistry: reg,
		})),
	)

	ctx := context.Background()
	for _, name := range []string{"plain.jpg", "turned.jpg"} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
	}
	if err := database.Queries.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{
		RelPath: "turned.jpg", RotationQuarters: 3,
	}); err != nil {
		t.Fatal(err)
	}

	w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos?sort=name&order=asc", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
	}
	var resp photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(resp.Photos) != 2 {
		t.Fatalf("got %d photos, want 2: %s", len(resp.Photos), w.Body.String())
	}
	got := map[string]int64{}
	for _, p := range resp.Photos {
		got[p.FileName] = p.RotationQuarters
	}
	if got["plain.jpg"] != 0 || got["turned.jpg"] != 3 {
		t.Errorf("rotations = %v, want plain.jpg 0 and turned.jpg 3", got)
	}
	// The flattened summary still reads as before.
	if !strings.Contains(w.Body.String(), `"fileName":"turned.jpg"`) || !strings.Contains(w.Body.String(), `"rotationQuarters":3`) {
		t.Errorf("body = %s, want fileName and rotationQuarters side by side", w.Body.String())
	}
}

// TestListPhotos_AddedSince: Recently added is the library narrowed to the
// last 30 days by the date the Added sort orders by (#4180). A photo added
// today is listed, and one added 31 days ago is not, nor counted in Total.
func TestListPhotos_AddedSince(t *testing.T) {
	t.Parallel()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	for name, added := range map[string]time.Time{
		"today.jpg":     now,
		"last-week.jpg": now.AddDate(0, 0, -7),
		"old.jpg":       now.AddDate(0, 0, -31),
	} {
		p := filepath.Join(filesDir, name)
		if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, added, added); err != nil {
			t.Fatal(err)
		}
	}
	registry := deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: "USB-RECENT"}))

	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
		Sort: photos.SortAdded, Order: photos.OrderDesc, Limit: 50,
		AddedSince: now.AddDate(0, 0, -30),
	})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, p := range page.Photos {
		got = append(got, p.FileName)
	}
	if page.Total != 2 || len(got) != 2 || got[0] != "today.jpg" || got[1] != "last-week.jpg" {
		t.Fatalf("listed %v (total %d), want [today.jpg last-week.jpg], newest first", got, page.Total)
	}
}

// TestListPhotos_FollowsTheCallersPhotoFolders: an account that excludes a
// folder no longer sees it in Photos and hears that a filter is on, while
// another admin with no rule still sees everything (#4172).
func TestListPhotos_FollowsTheCallersPhotoFolders(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	alice, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.SetUserSettings(ctx, db.SetUserSettingsParams{
		UserID:   alice.ID,
		Settings: `{"themeColor":"","photoFolders":{"folders":[{"serial":"","path":"shared"}]}}`,
	}); err != nil {
		t.Fatal(err)
	}

	list := func() photos.PaginatedPhotosResponse {
		t.Helper()
		w := h.do(http.MethodGet, "/api/v1/photos?sort=name&order=asc", "")
		var page photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
			t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
		}
		return page
	}
	paths := func(page photos.PaginatedPhotosResponse) []string {
		var out []string
		for _, p := range page.Photos {
			out = append(out, p.RelPath)
		}
		slices.Sort(out)
		return out
	}

	*h.principal = accessutil.Principal{UserID: alice.ID, IsAdmin: true}
	page := list()
	if got := paths(page); !slices.Equal(got, []string{"private/c.jpg"}) || !page.FolderFilter {
		t.Errorf("alice listed %v (folderFilter %v), want only private/c.jpg with the filter on", got, page.FolderFilter)
	}

	*h.principal = accessutil.Principal{UserID: h.userID, IsAdmin: true}
	page = list()
	if got := paths(page); len(got) != 3 || page.FolderFilter {
		t.Errorf("bob listed %v (folderFilter %v), want all three with no filter", got, page.FolderFilter)
	}
}

// folderLibrary is a Camera folder and a Downloads/icons folder on both the
// internal drive and the USB drive, with a document beside them.
func folderLibrary(t *testing.T) photos.ListPhotosParams {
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
	return photos.ListPhotosParams{
		Ctx: context.Background(), Registry: twoDevices(t, files, files), Access: systemAccess(t),
		Sort: photos.SortName, Order: photos.OrderAsc, Limit: 200,
	}
}

// listed is every photo a listing returns, as serial:path, sorted.
func listed(t *testing.T, params photos.ListPhotosParams) []string {
	t.Helper()
	page, err := photos.ListPhotos(params)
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
	t.Parallel()
	params := folderLibrary(t)
	params.Folders = &photos.FolderFilter{Folders: []photos.FolderRule{{Path: "Downloads/icons"}}}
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
	t.Parallel()
	params := folderLibrary(t)
	params.Folders = &photos.FolderFilter{
		Mode:    photos.FolderModeInclude,
		Folders: []photos.FolderRule{{Serial: usbSerial, Path: "Camera"}},
	}
	want := []string{usbSerial + ":Camera/2024/b.jpg", usbSerial + ":Camera/a.jpg"}
	if got := listed(t, params); !slices.Equal(got, want) {
		t.Errorf("listed %v, want %v", got, want)
	}
}

// TestListPhotos_EmptyFilterListsEverything: an account that picked a mode
// but no folders, in either mode, still sees its whole library.
func TestListPhotos_EmptyFilterListsEverything(t *testing.T) {
	t.Parallel()
	params := folderLibrary(t)
	all := listed(t, params)
	for _, mode := range []string{photos.FolderModeExclude, photos.FolderModeInclude} {
		params.Folders = &photos.FolderFilter{Mode: mode}
		if got := listed(t, params); !slices.Equal(got, all) {
			t.Errorf("mode %s listed %v, want %v", mode, got, all)
		}
	}
}

func TestFolderFilter_Validate(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("a", photos.MaxFolderRulePathBytes+1)
	many := make([]photos.FolderRule, photos.MaxFolderRules+1)
	for i := range many {
		many[i] = photos.FolderRule{Path: strings.Repeat("a", i+1)}
	}
	for name, filter := range map[string]*photos.FolderFilter{
		"unknown mode": {Mode: "some"},
		"too many":     {Folders: many},
		"long path":    {Folders: []photos.FolderRule{{Path: long}}},
		"unclean path": {Folders: []photos.FolderRule{{Path: "/Camera"}}},
		"twice":        {Folders: []photos.FolderRule{{Path: "Camera"}, {Path: "Camera"}}},
	} {
		if err := filter.Validate(); !errors.Is(err, photos.ErrInvalidFolderFilter) {
			t.Errorf("%s: Validate = %v, want ErrInvalidFolderFilter", name, err)
		}
	}
	ok := &photos.FolderFilter{Mode: photos.FolderModeInclude, Folders: []photos.FolderRule{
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
	t.Parallel()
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

	result, err := photos.MoveFolderRules(photos.MoveFolderRulesParams{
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
	var filter photos.FolderFilter
	if err := json.Unmarshal(alice["photoFolders"], &filter); err != nil {
		t.Fatal(err)
	}
	want := []photos.FolderRule{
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

// takenRangeNames lists the photos taken within from and to, oldest first,
// and returns the response and the paths in order.
func takenRangeNames(t *testing.T, h photoHarness, from, to time.Time, extra string) (photos.PaginatedPhotosResponse, []string) {
	t.Helper()
	q := url.Values{
		"sort":      {"taken"},
		"order":     {"asc"},
		"takenFrom": {from.Format(time.RFC3339)},
		"takenTo":   {to.Format(time.RFC3339)},
	}
	w := h.do(http.MethodGet, "/api/v1/photos?"+q.Encode()+extra, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d: %s", w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, p := range page.Photos {
		names = append(names, p.RelPath)
	}
	return page, names
}

// TestListPhotos_TakenRange is #4830's backend: takenFrom and takenTo keep
// the photos the caller can see that were taken in the span, by the dates
// already recorded. A photo they cannot read or archived stays out, and a
// photo never dated is counted as pending without its file being opened.
func TestListPhotos_TakenRange(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	from := time.Date(2025, time.June, 14, 15, 0, 0, 0, time.FixedZone("", -4*3600))
	to := from.Add(2 * time.Hour)
	dated := map[string]time.Time{
		"shared/start.jpg":       from,
		"shared/during.jpg":      from.Add(time.Hour),
		"shared/end.jpg":         to,
		"shared/before.jpg":      from.Add(-time.Minute),
		"shared/archived.jpg":    from.Add(30 * time.Minute),
		"private/not-shared.jpg": from.Add(30 * time.Minute),
	}
	for rel, at := range dated {
		h.writeJPEG(t, rel)
		if err := h.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: rel, TakenAt: sql.NullTime{Time: at.UTC(), Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Never dated: asking about a span never opens a file to read a date.
	h.writeJPEG(t, "shared/undated.jpg")
	// A video counts by its date added.
	video := filepath.Join(h.filesDir, "shared", "clip.mp4")
	if err := os.WriteFile(video, []byte("not really a video"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(video, from.Add(90*time.Minute), from.Add(90*time.Minute)); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPost, "/api/v1/photos/visibility",
		`{"state":"archived","marked":true,"photos":[{"serial":"","relPath":"shared/archived.jpg"}]}`); w.Code != http.StatusOK {
		t.Fatalf("archive = %d: %s", w.Code, w.Body.String())
	}

	page, names := takenRangeNames(t, h, from, to, "")
	if want := []string{"shared/start.jpg", "shared/during.jpg"}; !slices.Equal(names, want) || page.Total != len(want) {
		t.Errorf("span = %v (total %d), want %v", names, page.Total, want)
	}
	if page.Photos[0].TakenAt != from.Unix() {
		t.Errorf("takenAt = %d, want %d", page.Photos[0].TakenAt, from.Unix())
	}
	// shared/a.jpg and shared/sub/b.jpg come with the harness, undated too.
	if page.PendingDates != 3 {
		t.Errorf("pendingDates = %d, want the 3 undated photos the caller can read", page.PendingDates)
	}
	states, err := h.database.Queries.ListPhotoHashStates(ctx)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range states {
		if row.RelPath == "shared/undated.jpg" {
			t.Errorf("the span read %s's date; it should only read recorded dates", row.RelPath)
		}
	}

	if _, names = takenRangeNames(t, h, from, to, "&includeVideos=true"); !slices.Equal(names, []string{"shared/start.jpg", "shared/during.jpg", "shared/clip.mp4"}) {
		t.Errorf("span with videos = %v, want the clip last", names)
	}

	// The archive is its own collection, and the span applies there too.
	if _, names = takenRangeNames(t, h, from, to, "&collection=archived"); !slices.Equal(names, []string{"shared/archived.jpg"}) {
		t.Errorf("archived span = %v, want the archived photo", names)
	}
}

// TestListPhotos_TakenRangeRefusesABadRange: a time that is not RFC 3339, or
// a span that ends before it starts, is a 400.
func TestListPhotos_TakenRangeRefusesABadRange(t *testing.T) {
	h := newPhotoHarness(t)
	for _, q := range []string{
		"takenFrom=yesterday",
		"takenTo=2025-06-14",
		"takenFrom=2025-06-14T12:00:00Z&takenTo=2025-06-14T12:00:00Z",
		"takenFrom=2025-06-14T12:00:00Z&takenTo=2025-06-13T12:00:00Z",
	} {
		if w := h.do(http.MethodGet, "/api/v1/photos?"+q, ""); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", q, w.Code)
		}
	}
	if w := h.do(http.MethodGet, "/api/v1/photos?takenFrom=2025-06-14T12:00:00Z", ""); w.Code != http.StatusOK {
		t.Errorf("open-ended span = %d, want 200", w.Code)
	}
}

// videoFixture is a real three-second H.264 clip from videoutil's corpus, so the
// listing has a duration to read.
const videoFixture = "../videos/testdata/h264-gop12.mp4"

// videoLibrary is the internal drive holding a photo, a Live Photo and its
// companion video, a standalone clip that really parses, and one that does
// not.
func videoLibrary(t *testing.T) vfs.Registry {
	t.Helper()
	registry := twoDevices(t, map[string]string{
		"beach.jpg":    "x",
		"IMG_1.HEIC":   "x",
		"IMG_1.MOV":    "live companion",
		"broken.mp4":   "not a video",
		"cake/cut.png": "x",
	}, nil)
	clip, err := os.Open(videoFixture)
	if err != nil {
		t.Fatal(err)
	}
	defer clip.Close()
	fsys, ok := registry.Get(vfs.FilesNamespace(""))
	if !ok {
		t.Fatal("no internal drive")
	}
	if err := fsys.Write(context.Background(), "party/clip.mp4", clip, vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	return registry
}

// TestListPhotos_IncludesVideos: Photos listed images only, so a video
// uploaded to Quark never showed up there (#3428). A standalone video is
// listed as one, with its duration; a Live Photo's companion video stays
// folded into its photo.
func TestListPhotos_IncludesVideos(t *testing.T) {
	t.Parallel()
	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: videoLibrary(t), Access: systemAccess(t),
		Sort: photos.SortName, Order: photos.OrderAsc, Limit: 50, IncludeVideos: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]photos.PhotoSummary{}
	for _, p := range page.Photos {
		got[p.RelPath] = p
	}
	want := map[string]bool{ // path -> is a video
		"beach.jpg": false, "IMG_1.HEIC": false, "cake/cut.png": false,
		"party/clip.mp4": true, "broken.mp4": true,
	}
	if len(got) != len(want) || page.Total != len(want) {
		t.Fatalf("listed %v (total %d), want %v", keys(got), page.Total, want)
	}
	for p, video := range want {
		if got[p].IsVideo != video {
			t.Errorf("%s: isVideo = %v, want %v", p, got[p].IsVideo, video)
		}
	}
	if !got["IMG_1.HEIC"].HasLiveVideo {
		t.Error("IMG_1.HEIC lost its Live Photo flag")
	}
	if d := got["party/clip.mp4"].DurationMs; d < 2500 || d > 3500 {
		t.Errorf("clip.mp4 durationMs = %d, want about 3000", d)
	}
	// A clip that does not parse is still the user's video, just without a
	// duration to show.
	if d := got["broken.mp4"].DurationMs; d != 0 {
		t.Errorf("broken.mp4 durationMs = %d, want 0", d)
	}
	for p, s := range got {
		if !want[p] && s.DurationMs != 0 {
			t.Errorf("%s: a photo has durationMs %d", p, s.DurationMs)
		}
	}
}

// TestListPhotos_VideosAreOptIn: without IncludeVideos the listing is the
// images it always was, for a client that can only open an image and for the
// hashing backfill, which has nothing to hash in a video.
func TestListPhotos_VideosAreOptIn(t *testing.T) {
	t.Parallel()
	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: videoLibrary(t), Access: systemAccess(t),
		Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range page.Photos {
		if p.IsVideo {
			t.Errorf("listed the video %s without IncludeVideos", p.RelPath)
		}
	}
	if page.Total != 3 {
		t.Errorf("total = %d, want the 3 photos", page.Total)
	}
}

// TestListPhotos_TakenSortDatesVideosByDateAdded: a video has no EXIF, so the
// taken sort places it by its date added and never counts it as pending, which
// would keep a client polling forever.
func TestListPhotos_TakenSortDatesVideosByDateAdded(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: videoLibrary(t), Access: systemAccess(t),
		Sort: photos.SortTaken, Queries: database.Queries, Limit: 50, IncludeVideos: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if page.PendingDates != 0 {
		t.Errorf("pendingDates = %d, want 0", page.PendingDates)
	}
	rows, err := database.Queries.ListPhotoHashStates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range rows {
		if row.RelPath == "party/clip.mp4" || row.RelPath == "broken.mp4" {
			t.Errorf("the taken sort stored a photo row for the video %s", row.RelPath)
		}
	}
}

func keys(m map[string]photos.PhotoSummary) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

// TestListPhotos_EveryRawAndJPEGXL: a Fujifilm, Pentax or Hasselblad RAW was
// typed as an image with no image/ MIME type, so Photos left it out, and a
// JPEG XL was not an image at all (#4200).
func TestListPhotos_EveryRawAndJPEGXL(t *testing.T) {
	t.Parallel()
	want := []string{"a.3fr", "a.jxl", "a.pef", "a.raf"}
	files := map[string]string{"notes.txt": "x"}
	for _, name := range want {
		files[name] = "x"
	}
	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: twoDevices(t, files, nil), Access: systemAccess(t),
		Sort: photos.SortName, Order: photos.OrderAsc, Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, p := range page.Photos {
		got = append(got, p.RelPath)
	}
	if !slices.Equal(got, want) {
		t.Fatalf("listed %v, want %v", got, want)
	}
}

func TestListPhotos_SkipsPicturesOfImportedPresentations(t *testing.T) {
	t.Parallel()
	registry := newPhotoRegistry(t,
		"Talk.qslide",
		"Talk_media/image1.png",
		"Talk_media/image2.jpeg",
		"work/Pitch_(1).qslide",
		"work/Pitch_media/image1.png",
		"work/Deck_(2)_media/image1.png",
		"work/Deck_(2).qslide",
		"Trip_media/beach.jpg",
		"holiday.jpg",
	)

	result, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
		Sort: photos.SortName, Order: photos.OrderAsc, Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	got := []string{}
	for _, p := range result.Photos {
		got = append(got, p.RelPath)
	}
	want := []string{"Trip_media/beach.jpg", "holiday.jpg"}
	slices.Sort(got)
	if !slices.Equal(got, want) || result.Total != len(want) {
		t.Fatalf("photos = %v (total %d), want %v: a presentation's pictures are not photos", got, result.Total, want)
	}
}

// TestListPhotos_AdoptsImportedPicturesByReference: the old name-based filter
// lost a presentation's pictures after the .qslide was renamed, moved or
// deleted. The references in the deck identify its legacy media directory;
// once adopted, that ownership survives the deck disappearing.
func TestListPhotos_AdoptsImportedPicturesByReference(t *testing.T) {
	t.Parallel()
	registry := newPhotoRegistry(t,
		"Talk_media/image1.png",
		"Trip_media/beach.jpg",
	)
	fsys, _ := registry.Get(vfs.FilesNamespace(""))
	deck := `{"schemaVersion":1,"title":"Talk","slides":[{"id":"s","elements":[{"id":"i","type":"image","frame":{"x":0,"y":0,"width":1,"height":1},"source":"Talk_media/image1.png"}]}]}`
	if err := fsys.Write(context.Background(), "archive/Renamed Talk.qslide", strings.NewReader(deck), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	list := func() []string {
		t.Helper()
		result, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
			Sort: photos.SortName, Order: photos.OrderAsc, Limit: 50,
		})
		if err != nil {
			t.Fatal(err)
		}
		got := make([]string, 0, len(result.Photos))
		for _, photo := range result.Photos {
			got = append(got, photo.RelPath)
		}
		return got
	}

	if got, want := list(), []string{"Trip_media/beach.jpg"}; !slices.Equal(got, want) {
		t.Fatalf("with renamed and moved deck: photos = %v, want %v", got, want)
	}
	if err := fsys.Move(context.Background(), "Talk_media", "presentation-assets"); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Delete(context.Background(), "archive/Renamed Talk.qslide", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	if got, want := list(), []string{"Trip_media/beach.jpg"}; !slices.Equal(got, want) {
		t.Fatalf("after media move and deck deletion: photos = %v, want %v", got, want)
	}
}

// TestListDuplicates_SkipsDocumentMedia: rendering a thumbnail used to leave
// an imported picture in duplicate groups even though the grid hid it.
func TestListDuplicates_SkipsDocumentMedia(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry := newPhotoRegistry(t, "Talk_media/a.png", "Talk_media/b.png")
	fsys, _ := registry.Get(vfs.FilesNamespace(""))
	deck := `{"schemaVersion":1,"title":"Talk","slides":[{"elements":[
		{"type":"image","source":"Talk_media/a.png"},
		{"type":"image","source":"Talk_media/b.png"}
	]}]}`
	if err := fsys.Write(ctx, "Renamed.qslide", strings.NewReader(deck), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	seedHashes(t, database.Queries, []hashRow{
		{"", "Talk_media/a.png", "0000000000000000", "same"},
		{"", "Talk_media/b.png", "0000000000000000", "same"},
	})

	got := listGroups(t, photos.ListDuplicatesParams{
		Ctx: ctx, Queries: database.Queries, Threshold: 4, Access: systemAccess(t),
		Exists: photos.ExistsIn(ctx, registry),
	})
	if len(got) != 0 {
		t.Fatalf("duplicate groups = %q, want none", got)
	}
}

// systemAccess is an admin's access, which filters nothing.
func systemAccess(t *testing.T) accessutil.Access {
	t.Helper()
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	return loaded.Access
}

// internalDevice is the internal drive at "/", whose files directory lives
// under HOME.
type internalDevice struct{}

func (internalDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// usbDetector presents a single USB drive with a serial, rooted at a temp dir.
type usbDetector struct {
	mountPoint string
	serial     string
}

func (d usbDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{
		Name:       "USB Disk",
		MountPoint: d.mountPoint,
		UsbInfo:    serialOnlyUsbDevice{serial: d.serial},
	}}, nil
}

// serialOnlyUsbDevice implements only GetSerial; any other call panics on the
// nil embedded interface.
type serialOnlyUsbDevice struct {
	storageutil.UsbDevice
	serial string
}

func (u serialOnlyUsbDevice) GetSerial() string { return u.serial }

// deviceRegistry is a registry holding a namespace for every device svc
// manages, the way the server builds one.
func deviceRegistry(t *testing.T, svc *storageutil.StorageService) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}
	return registry
}

// TestListPhotos_VFSCarriesTheSerial checks a photo listed through the VFS
// reports the drive it is on. Without the serial, thumbnails, metadata,
// favorites, albums and video actions for a USB photo resolve against the
// internal drive, and a non-admin's access to it is checked there too.
func TestListPhotos_VFSCarriesTheSerial(t *testing.T) {
	t.Parallel()
	const serial = "USB-PHOTOS"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filepath.Join(filesDir, "trip"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "trip", "beach.jpg"), []byte("jpg"), 0o644); err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		DeviceSerial: serial,
		RelPath:      "trip",
		UserID:       sql.NullInt64{Int64: user.ID, Valid: true},
		Level:        accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	member, err := accessutil.Load(accessutil.LoadParams{
		Ctx: ctx, Database: database, Storage: svc, Principal: accessutil.Principal{UserID: user.ID},
	})
	if err != nil {
		t.Fatal(err)
	}

	for name, access := range map[string]accessutil.Access{"admin": systemAccess(t), "member": member.Access} {
		t.Run(name, func(t *testing.T) {
			page, err := photos.ListPhotos(photos.ListPhotosParams{Ctx: ctx, Registry: registry, Access: access, Offset: 0, Limit: 10})
			if err != nil {
				t.Fatal(err)
			}
			if len(page.Photos) != 1 {
				t.Fatalf("photos = %+v, want the one on the USB drive", page.Photos)
			}
			p := page.Photos[0]
			if p.Serial != serial {
				t.Errorf("Serial = %q, want %q", p.Serial, serial)
			}
			if !access.Check(p.Serial, p.RelPath, accessutil.Read).Readable {
				t.Errorf("the listed serial %q and path %q are not readable together", p.Serial, p.RelPath)
			}
		})
	}
}

// userAccess is the access of a non-admin granted read on each of paths, on
// the internal drive.
func userAccess(t *testing.T, database *db.DatabaseSqlc, paths ...string) accessutil.Access {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range paths {
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: p,
			UserID:  sql.NullInt64{Int64: user.ID, Valid: true},
			Level:   accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   storageutil.NewStorageService(internalDevice{}),
		Principal: accessutil.Principal{UserID: user.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	return loaded.Access
}

// TestListPhotos_FiltersBeforePaging drops unreadable photos before the page is
// cut, so a page stays full and Total counts only what the caller can see.
func TestListPhotos_FiltersBeforePaging(t *testing.T) {
	registry := newPhotoRegistry(t, "shared/a.jpg", "shared/b.jpg", "private/c.jpg", "private/d.jpg")
	access := userAccess(t, dbtest.NewDB(t), "shared")

	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: access, Offset: 0, Limit: 2,
	})
	if err != nil {
		t.Fatal(err)
	}
	got := make([]string, 0, len(page.Photos))
	for _, p := range page.Photos {
		got = append(got, p.RelPath)
	}
	slices.Sort(got)
	if page.Total != 2 || !slices.Equal(got, []string{"shared/a.jpg", "shared/b.jpg"}) {
		t.Errorf("got total %d and %v, want 2 and the two shared photos", page.Total, got)
	}
}

// TestListDuplicates_Filtered drops unreadable photos from every group and any
// group left with fewer than two, while an admin sees every group whole.
func TestListDuplicates_Filtered(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	for _, row := range []struct{ path, dhash, content string }{
		{"shared/a.jpg", "", "h1"},
		{"shared/b.jpg", "", "h1"},
		{"private/c.jpg", "", "h1"},
		{"shared/d.jpg", "", "h2"},
		{"private/e.jpg", "", "h2"},
		{"shared/n1.jpg", "0f0f0f0f0f0f0f0f", ""},
		{"private/n2.jpg", "0f0f0f0f0f0f0f0f", ""},
		{"shared/n3.jpg", "0f0f0f0f0f0f0f0e", ""},
	} {
		if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath:     row.path,
			Dhash:       sql.NullString{String: row.dhash, Valid: row.dhash != ""},
			ContentHash: sql.NullString{String: row.content, Valid: row.content != ""},
		}); err != nil {
			t.Fatal(err)
		}
	}
	sizes := func(access accessutil.Access) map[string][]string {
		t.Helper()
		result, err := photos.ListDuplicates(photos.ListDuplicatesParams{
			Ctx: ctx, Queries: database.Queries, Threshold: 10, Access: access,
		})
		if err != nil {
			t.Fatal(err)
		}
		groups := map[string][]string{}
		for _, g := range result {
			paths := make([]string, 0, len(g.Photos))
			for _, p := range g.Photos {
				paths = append(paths, p.RelPath)
			}
			slices.Sort(paths)
			groups[paths[0]] = paths
		}
		return groups
	}

	if got := sizes(systemAccess(t)); len(got) != 3 || len(got["private/c.jpg"]) != 3 || len(got["private/n2.jpg"]) != 3 {
		t.Errorf("admin groups = %v, want h1 and the near group whole, plus h2", got)
	}
	got := sizes(userAccess(t, database, "shared"))
	want := map[string][]string{
		"shared/a.jpg":  {"shared/a.jpg", "shared/b.jpg"},
		"shared/n1.jpg": {"shared/n1.jpg", "shared/n3.jpg"},
	}
	if len(got) != len(want) || !slices.Equal(got["shared/a.jpg"], want["shared/a.jpg"]) || !slices.Equal(got["shared/n1.jpg"], want["shared/n1.jpg"]) {
		t.Errorf("user groups = %v, want %v", got, want)
	}
}
