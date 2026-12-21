package sharedlibrary_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/sharedlibrary"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

const settingsPath = "/api/v0/settings/shared-library"

// harness is a Quark with ann and bob, each with a home, an admin named root,
// and everyone's group folder. Requests name the account they act as.
type harness struct {
	engine   *gin.Engine
	store    testkit.Storage
	database *db.DatabaseSqlc
	events   <-chan eventbus.Event
	users    map[string]db.User
}

func newHarness(t *testing.T, extra ...storageutil.Device) harness {
	t.Helper()
	store := testkit.NewTempStorage(t, extra...)
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	h := harness{store: store, database: database, events: events, users: map[string]db.User{}}
	for _, name := range []string{"ann", "bob", "root"} {
		h.users[name] = testkit.CreateUser(t, database, name)
		testkit.GrantPathAccess(t, database, h.users[name].ID, authutil.HomeRelPath(name), accessutil.Owner)
		if err := store.Files.MkdirAll(t.Context(), authutil.HomeRelPath(name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := authutil.PromoteToAdmin(t.Context(), database.Queries, "root"); err != nil {
		t.Fatal(err)
	}
	if _, err := admin.RepairGroupFolders(t.Context(), admin.RepairGroupFoldersParams{Database: database, Files: store.Files}); err != nil {
		t.Fatal(err)
	}
	actAs := func(c *gin.Context) {
		name := c.GetHeader("X-Test-User")
		user := h.users[name]
		c = ctxutil.With(c, "principal", accessutil.Principal{UserID: user.ID, IsAdmin: name == "root"})
		c = ctxutil.With(c, "userID", user.ID)
		c = ctxutil.With(c, "username", name)
		c.Next()
	}
	deps := sharedlibrary.Deps{
		Database: database, EventBus: bus, Settings: settingsutil.NewStore(database.Queries),
		Storage: store.Service, VFSRegistry: store.Registry,
	}
	h.engine = testkit.NewTestEngine(
		testkit.WithMiddleware(actAs),
		testkit.WithRouter(
			sharedlibrary.NewRouter(deps),
			sharedlibrary.NewSettingsRouter(deps),
			photos.NewRouter(photos.Deps{Database: database, EventBus: bus, Storage: store.Service, VFSRegistry: store.Registry}),
		),
		testkit.WithAdminRouter(database, sharedlibrary.NewAdminRouter(deps)),
	)
	return h
}

func (h harness) do(user, method, target string, body any) *httptest.ResponseRecorder {
	var req *http.Request
	if body == nil {
		req = httptest.NewRequest(method, target, nil)
	} else {
		req = httptest.NewRequest(method, target, strings.NewReader(body.(string)))
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Test-User", user)
	return testkit.Serve(h.engine, req)
}

func (h harness) enable(t *testing.T, groupID int64) sharedlibrary.Settings {
	t.Helper()
	w := h.do("root", http.MethodPut, settingsPath, fmt.Sprintf(`{"enabled":true,"groupId":%d}`, groupID))
	if w.Code != http.StatusOK {
		t.Fatalf("enable = %d %s", w.Code, w.Body)
	}
	return testkit.DecodeJSON[sharedlibrary.Settings](t, w)
}

func (h harness) settings(t *testing.T, user string) sharedlibrary.Settings {
	t.Helper()
	w := h.do(user, http.MethodGet, settingsPath, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET settings as %s = %d %s", user, w.Code, w.Body)
	}
	return testkit.DecodeJSON[sharedlibrary.Settings](t, w)
}

func (h harness) write(t *testing.T, rel, content string) {
	t.Helper()
	full := filepath.Join(h.store.FilesPath, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	day := time.Date(2024, 3, 15, 12, 0, 0, 0, time.Local)
	if err := os.Chtimes(full, day, day); err != nil {
		t.Fatal(err)
	}
}

func (h harness) content(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(h.store.FilesPath, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func (h harness) move(t *testing.T, user, action string, paths ...string) sharedlibrary.MoveResponse {
	t.Helper()
	refs := make([]string, len(paths))
	for i, p := range paths {
		refs[i] = fmt.Sprintf(`{"serial":"","relPath":%q}`, p)
	}
	w := h.do(user, http.MethodPost, "/api/v0/photos/shared-library",
		fmt.Sprintf(`{"action":%q,"photos":[%s]}`, action, strings.Join(refs, ",")))
	if w.Code != http.StatusOK {
		t.Fatalf("%s as %s = %d %s", action, user, w.Code, w.Body)
	}
	return testkit.DecodeJSON[sharedlibrary.MoveResponse](t, w)
}

// moveOne moves one photo and returns where it went.
func (h harness) moveOne(t *testing.T, user, action, p string) string {
	t.Helper()
	got := h.move(t, user, action, p)
	if len(got.Moved) != 1 || len(got.Skipped) != 0 {
		t.Fatalf("%s %s = %+v, want it moved", action, p, got)
	}
	return got.Moved[0].NewPath
}

func (h harness) list(t *testing.T, user, query string) photos.PaginatedPhotosResponse {
	t.Helper()
	w := h.do(user, http.MethodGet, "/api/v0/photos?sort=name&order=asc&"+query, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list %q as %s = %d %s", query, user, w.Code, w.Body)
	}
	return testkit.DecodeJSON[photos.PaginatedPhotosResponse](t, w)
}

func (h harness) paths(t *testing.T, user, query string) []string {
	t.Helper()
	out := []string{}
	for _, p := range h.list(t, user, query).Photos {
		out = append(out, p.RelPath)
	}
	return out
}

func (h harness) group(t *testing.T, name string, members ...string) int64 {
	t.Helper()
	created, err := admin.CreateGroup(t.Context(), admin.CreateGroupParams{Database: h.database, Files: h.store.Files, Name: name})
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range members {
		if _, err := admin.AddMember(t.Context(), admin.AddMemberParams{Database: h.database, GroupID: created.Group.ID, UserID: h.users[m].ID}); err != nil {
			t.Fatal(err)
		}
	}
	return created.Group.ID
}

func wantPaths(t *testing.T, what string, got []string, want ...string) {
	t.Helper()
	if !slices.Equal(got, append([]string{}, want...)) {
		t.Errorf("%s = %v, want %v", what, got, want)
	}
}

// exifJPEG is a small JPEG whose DateTimeOriginal is taken.
func exifJPEG(t *testing.T, taken string) string {
	t.Helper()
	const ifd0, exifIFD, dateOffset = 8, 26, 44
	value := append([]byte(taken), 0)
	tiff := new(bytes.Buffer)
	for _, v := range []any{
		[]byte("II"), uint16(42), uint32(ifd0),
		uint16(1), uint16(0x8769), uint16(4), uint32(1), uint32(exifIFD), uint32(0),
		uint16(1), uint16(0x9003), uint16(2), uint32(len(value)), uint32(dateOffset), uint32(0),
		value,
	} {
		_ = binary.Write(tiff, binary.LittleEndian, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	segment := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(payload)+2))
	segment = append(segment, payload...)
	var plain bytes.Buffer
	if err := jpeg.Encode(&plain, image.NewGray(image.Rect(0, 0, 8, 8)), nil); err != nil {
		t.Fatal(err)
	}
	b := plain.Bytes()
	return string(slices.Concat(b[:2], segment, b[2:]))
}

func TestSettings_OnOffAndWhoMayChangeThem(t *testing.T) {
	h := newHarness(t)
	if got := h.settings(t, "ann"); got.Enabled {
		t.Fatalf("before an admin turns it on = %+v", got)
	}
	if w := h.do("ann", http.MethodPut, settingsPath, `{"enabled":true}`); w.Code != http.StatusForbidden {
		t.Fatalf("PUT as a non-admin = %d, want 403", w.Code)
	}
	for body, want := range map[string]int{
		`{}`:                               http.StatusBadRequest,
		`{"enabled":true,"groupId":99999}`: http.StatusNotFound,
	} {
		if w := h.do("root", http.MethodPut, settingsPath, body); w.Code != want {
			t.Errorf("PUT %s = %d, want %d", body, w.Code, want)
		}
	}

	on := h.enable(t, 0)
	if !on.Enabled || on.Path != "groups/everyone/Shared library" || on.GroupName != "everyone" || on.GroupID == 0 {
		t.Fatalf("enabled = %+v", on)
	}
	if got := h.settings(t, "ann"); got != on {
		t.Errorf("ann reads %+v, want %+v", got, on)
	}
	if info, err := h.store.Files.Stat(t.Context(), on.Path); err != nil || !info.IsDir {
		t.Errorf("the folder was not made: %v", err)
	}

	w := h.do("root", http.MethodPut, settingsPath, `{"enabled":false}`)
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != `{"enabled":false}` {
		t.Errorf("turn off = %d %s", w.Code, w.Body)
	}
	if got := h.settings(t, "ann"); got.Enabled {
		t.Errorf("after turning it off = %+v", got)
	}
	if _, err := h.store.Files.Stat(t.Context(), on.Path); err != nil {
		t.Errorf("turning it off lost the folder: %v", err)
	}
}

func TestMembersSeeWhatTheOthersAdded(t *testing.T) {
	h := newHarness(t)
	h.enable(t, 0)
	h.write(t, "users/ann/a.jpg", exifJPEG(t, "2023:07:04 10:00:00"))
	h.write(t, "users/ann/private-ann.jpg", "x")
	h.write(t, "users/bob/b.jpg", "b")
	h.write(t, "users/bob/private-bob.jpg", "x")

	a := h.moveOne(t, "ann", "add", "users/ann/a.jpg")
	if a != "groups/everyone/Shared library/2023/07/a.jpg" {
		t.Errorf("a photo with a capture date went to %s", a)
	}
	b := h.moveOne(t, "bob", "add", "users/bob/b.jpg")
	if b != "groups/everyone/Shared library/2024/03/b.jpg" {
		t.Errorf("a photo without one went to %s", b)
	}

	for _, user := range []string{"ann", "bob"} {
		wantPaths(t, user+" under=shared", h.paths(t, user, "under=shared"), a, b)
	}
	wantPaths(t, "bob's library", h.paths(t, "bob", ""), a, b, "users/bob/private-bob.jpg")
	for _, p := range h.list(t, "bob", "").Photos {
		if want := p.RelPath == a || p.RelPath == b; p.InSharedLibrary != want {
			t.Errorf("%s inSharedLibrary = %v, want %v", p.RelPath, p.InSharedLibrary, want)
		}
	}
	wantPaths(t, "a search in it", h.paths(t, "bob", "under=shared&q=b.jpg"), b)
	if page := h.list(t, "bob", "under=shared&limit=1"); len(page.Photos) != 1 || page.Total != 2 {
		t.Errorf("one page = %d of %d, want 1 of 2", len(page.Photos), page.Total)
	}

	w := h.do("bob", http.MethodGet, "/api/v0/photos/timeline?under=shared&sort=added", nil)
	if got := testkit.DecodeJSON[photos.PhotoTimelineResponse](t, w); got.Total != 2 || len(got.Months) != 1 {
		t.Errorf("timeline = %+v, want both photos in one month", got)
	}
	for _, target := range []string{"/photos", "/photos/timeline", "/photos/kinds"} {
		if w := h.do("bob", http.MethodGet, "/api/v0"+target+"?under=elsewhere", nil); w.Code != http.StatusBadRequest {
			t.Errorf("%s with an unknown under = %d, want 400", target, w.Code)
		}
	}

	// Taken out by bob, ann's photo is bob's alone.
	home := h.moveOne(t, "bob", "remove", a)
	if home != "users/bob/Photos/2023/07/a.jpg" {
		t.Errorf("removed to %s", home)
	}
	wantPaths(t, "ann after bob removed it", h.paths(t, "ann", ""), b, "users/ann/private-ann.jpg")
}

func TestNonMemberLearnsNothing(t *testing.T) {
	h := newHarness(t)
	on := h.enable(t, h.group(t, "Parents", "ann"))
	photo := on.Path + "/2024/03/x.jpg"
	h.write(t, photo, "x")
	h.write(t, "users/bob/b.jpg", "b")
	// A photo in it shared with bob on its own does not tell him what it is in.
	testkit.GrantPathAccess(t, h.database, h.users["bob"].ID, photo, accessutil.Read)

	if w := h.do("bob", http.MethodGet, settingsPath, nil); strings.TrimSpace(w.Body.String()) != `{"enabled":false}` {
		t.Errorf("settings for a non-member = %s", w.Body)
	}
	wantPaths(t, "a non-member's under=shared", h.paths(t, "bob", "under=shared"))
	for _, p := range h.list(t, "bob", "").Photos {
		if p.InSharedLibrary {
			t.Errorf("%s is marked for a non-member", p.RelPath)
		}
	}
	for _, action := range []string{"add", "remove"} {
		w := h.do("bob", http.MethodPost, "/api/v0/photos/shared-library",
			fmt.Sprintf(`{"action":%q,"photos":[{"relPath":"users/bob/b.jpg"}]}`, action))
		if w.Code != http.StatusNotFound {
			t.Errorf("%s by a non-member = %d, want 404", action, w.Code)
		}
	}
	wantPaths(t, "ann's under=shared", h.paths(t, "ann", "under=shared"), photo)
}

func TestGroupRenamedThenDeleted(t *testing.T) {
	h := newHarness(t)
	groupID := h.group(t, "Parents", "ann", "bob")
	h.enable(t, groupID)
	h.write(t, "users/ann/a.jpg", "a")
	h.moveOne(t, "ann", "add", "users/ann/a.jpg")

	if _, err := admin.RenameGroup(t.Context(), admin.RenameGroupParams{
		Database: h.database, Registry: h.store.Registry, EventBus: eventbus.New(), GroupID: groupID, Name: "Family",
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.settings(t, "bob"); got.Path != "groups/Family/Shared library" || got.GroupName != "Family" {
		t.Errorf("after a rename = %+v", got)
	}
	wantPaths(t, "after a rename", h.paths(t, "bob", "under=shared"), "groups/Family/Shared library/2024/03/a.jpg")

	if err := admin.DeleteGroup(t.Context(), admin.DeleteGroupParams{Database: h.database, GroupID: groupID}); err != nil {
		t.Fatal(err)
	}
	for _, user := range []string{"ann", "root"} {
		if got := h.settings(t, user); got.Enabled {
			t.Errorf("%s after the group is gone = %+v", user, got)
		}
		wantPaths(t, user+" after the group is gone", h.paths(t, user, "under=shared"))
	}
}

func TestAlbumsAndFavoritesFollowAMoveInAndOut(t *testing.T) {
	h := newHarness(t)
	h.enable(t, 0)
	ctx, q := context.Background(), h.database.Queries
	h.write(t, "users/ann/a.jpg", "a")
	ann := h.users["ann"].ID
	if err := q.AddFavorite(ctx, db.AddFavoriteParams{UserID: ann, RelPath: "users/ann/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	album, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trip", UserID: ann})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.ID, RelPath: "users/ann/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	check := func(at string) {
		t.Helper()
		if fav, err := q.IsFavorite(ctx, db.IsFavoriteParams{UserID: ann, RelPath: at}); err != nil || !fav {
			t.Errorf("%s is not a favorite (%v)", at, err)
		}
		items, err := q.ListAlbumItems(ctx, album.ID)
		if err != nil || len(items) != 1 || items[0].RelPath != at {
			t.Errorf("album items = %+v (%v), want %s", items, err, at)
		}
	}
	in := h.moveOne(t, "ann", "add", "users/ann/a.jpg")
	check(in)
	check(h.moveOne(t, "ann", "remove", in))

	var moves int
	for len(h.events) > 0 {
		if e := <-h.events; e.Kind == eventbus.EventMove {
			moves++
		}
	}
	if moves != 2 {
		t.Errorf("%d move events, want 2", moves)
	}
}

func TestANameClashIsNumberedAndNothingIsReplaced(t *testing.T) {
	h := newHarness(t)
	on := h.enable(t, 0)
	month := on.Path + "/2024/03/"
	for i, dir := range []string{"one", "two", "three"} {
		h.write(t, "users/ann/"+dir+"/a.jpg", fmt.Sprint(i))
	}
	got := h.move(t, "ann", "add", "users/ann/one/a.jpg", "users/ann/two/a.jpg", "users/ann/three/a.jpg")
	if len(got.Moved) != 3 {
		t.Fatalf("moved %+v", got)
	}
	for i, name := range []string{"a.jpg", "a (1).jpg", "a (2).jpg"} {
		if got.Moved[i].NewPath != month+name {
			t.Errorf("photo %d went to %s, want %s", i, got.Moved[i].NewPath, name)
		}
		if c := h.content(t, month+name); c != fmt.Sprint(i) {
			t.Errorf("%s holds %q, want %d", name, c, i)
		}
	}
}

// Several members adding photos of one name at once lose none of them.
func TestConcurrentAddsKeepEveryPhoto(t *testing.T) {
	h := newHarness(t)
	h.enable(t, 0)
	const n = 12
	for i := range n {
		h.write(t, fmt.Sprintf("users/ann/%d/a.jpg", i), fmt.Sprint(i))
	}
	var wg sync.WaitGroup
	for i := range n {
		wg.Go(func() {
			h.do("ann", http.MethodPost, "/api/v0/photos/shared-library",
				fmt.Sprintf(`{"action":"add","photos":[{"relPath":"users/ann/%d/a.jpg"}]}`, i))
		})
	}
	wg.Wait()
	seen := map[string]bool{}
	for _, p := range h.paths(t, "ann", "under=shared") {
		seen[h.content(t, p)] = true
	}
	if len(seen) != n {
		t.Errorf("%d photos survived, want %d", len(seen), n)
	}
}

// Two people adding the same photo at once move it once and leave no empty
// file behind.
func TestConcurrentAddsOfOnePhoto(t *testing.T) {
	h := newHarness(t)
	h.enable(t, 0)
	h.write(t, "users/ann/a.jpg", "a")
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			h.do("ann", http.MethodPost, "/api/v0/photos/shared-library",
				`{"action":"add","photos":[{"relPath":"users/ann/a.jpg"}]}`)
		})
	}
	wg.Wait()
	got := h.paths(t, "ann", "under=shared")
	if len(got) != 1 || h.content(t, got[0]) != "a" {
		t.Errorf("the library holds %v, want the one photo", got)
	}
}

type fakeUsb struct{ storageutil.UsbDevice }

func (fakeUsb) GetSerial() string { return "USB1" }

func TestAPhotoOnAnotherDriveMovesToTheInternalOne(t *testing.T) {
	mount := t.TempDir()
	h := newHarness(t, storageutil.Device{Name: "USB", MountPoint: mount, UsbInfo: fakeUsb{}})
	on := h.enable(t, 0)
	usb := filepath.Join(mount, "quark", "data", "files")
	if err := os.MkdirAll(usb, 0o755); err != nil {
		t.Fatal(err)
	}
	photo := filepath.Join(usb, "a.jpg")
	if err := os.WriteFile(photo, []byte(exifJPEG(t, "2023:07:04 10:00:00")), 0o644); err != nil {
		t.Fatal(err)
	}
	w := h.do("root", http.MethodPost, "/api/v0/photos/shared-library",
		`{"action":"add","photos":[{"serial":"USB1","relPath":"a.jpg"}]}`)
	got := testkit.DecodeJSON[sharedlibrary.MoveResponse](t, w)
	want := sharedlibrary.MovedPhoto{Serial: "USB1", RelPath: "a.jpg", NewPath: on.Path + "/2023/07/a.jpg"}
	if len(got.Moved) != 1 || got.Moved[0] != want {
		t.Fatalf("add = %d %+v, want %+v", w.Code, got, want)
	}
	if h.content(t, want.NewPath) == "" {
		t.Error("the photo arrived empty")
	}
	if _, err := os.Stat(photo); !os.IsNotExist(err) {
		t.Errorf("the photo is still on the other drive: %v", err)
	}
}

func TestSkipReasons(t *testing.T) {
	h := newHarness(t)
	on := h.enable(t, 0)
	inside := on.Path + "/in.jpg"
	h.write(t, inside, "x")
	h.write(t, "users/bob/secret.jpg", "x")
	h.write(t, "users/bob/lent.jpg", "x")
	h.write(t, "users/ann/notes.txt", "x")
	h.write(t, "users/ann/locked.jpg", "x")
	h.write(t, "users/ann/dir.jpg/inner.txt", "x")
	ann := h.users["ann"].ID
	testkit.GrantPathAccess(t, h.database, ann, "users/bob/lent.jpg", accessutil.Read)
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: t.Context(), Queries: h.database.Queries, UserID: ann, State: visibilityutil.StatePrivate, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "users/ann/locked.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}

	want := []sharedlibrary.SkippedPhoto{
		{RelPath: inside, Reason: "already_there"},
		{RelPath: "users/bob/lent.jpg", Reason: "read_only"},
		{RelPath: "users/bob/secret.jpg", Reason: "not_found"},
		{RelPath: "users/bob/missing.jpg", Reason: "not_found"},
		{RelPath: "users/ann/missing.jpg", Reason: "not_found"},
		{RelPath: "users/ann/locked.jpg", Reason: "not_found"},
		{RelPath: "users/ann/notes.txt", Reason: "not_found"},
		{RelPath: "users/ann/dir.jpg", Reason: "not_found"},
		{RelPath: "users/ann/../bob/secret.jpg", Reason: "not_found"},
		{RelPath: "../../secret.jpg", Reason: "not_found"},
	}
	paths := make([]string, len(want))
	for i, s := range want {
		paths[i] = s.RelPath
	}
	got := h.move(t, "ann", "add", paths...)
	if len(got.Moved) != 0 || !slices.Equal(got.Skipped, want) {
		t.Errorf("add = %+v, want skipped %+v", got, want)
	}

	h.write(t, "users/ann/mine.jpg", "x")
	got = h.move(t, "ann", "remove", "users/ann/mine.jpg")
	if len(got.Skipped) != 1 || got.Skipped[0].Reason != "already_there" {
		t.Errorf("remove of a photo outside = %+v", got)
	}
}

func TestRequestsThatAreRefusedWhole(t *testing.T) {
	h := newHarness(t)
	const target = "/api/v0/photos/shared-library"
	one := `{"action":"add","photos":[{"relPath":"users/ann/a.jpg"}]}`
	if w := h.do("ann", http.MethodPost, target, one); w.Code != http.StatusNotFound {
		t.Errorf("while the library is off = %d, want 404", w.Code)
	}
	h.enable(t, 0)
	many := strings.TrimSuffix(strings.Repeat(`{"relPath":"a.jpg"},`, 501), ",")
	for _, body := range []string{
		`{"action":"add","photos":[]}`,
		`{"action":"borrow","photos":[{"relPath":"a.jpg"}]}`,
		`{"action":"add","photos":[` + many + `]}`,
		`nonsense`,
	} {
		if w := h.do("ann", http.MethodPost, target, body); w.Code != http.StatusBadRequest {
			t.Errorf("POST %.60s = %d, want 400", body, w.Code)
		}
	}
}

func TestLivePhotoAndRawPairTravelTogether(t *testing.T) {
	h := newHarness(t)
	on := h.enable(t, 0)
	month := on.Path + "/2024/03/"
	// Another member's unrelated photo has the stem already.
	h.write(t, month+"IMG_1.jpg", "taken")
	for _, name := range []string{"IMG_1.HEIC", "IMG_1.MOV", "IMG_1.txt", "DSC_2.jpg", "DSC_2.nef"} {
		h.write(t, "users/ann/cam/"+name, name)
	}

	got := h.move(t, "ann", "add", "users/ann/cam/IMG_1.HEIC", "users/ann/cam/DSC_2.nef", "users/ann/cam/DSC_2.jpg")
	want := []string{month + "IMG_1 (1).HEIC", month + "DSC_2.nef", month + "DSC_2.jpg"}
	if len(got.Moved) != 3 || len(got.Skipped) != 0 {
		t.Fatalf("add = %+v, want all three moved", got)
	}
	for i, p := range want {
		if got.Moved[i].NewPath != p {
			t.Errorf("photo %d went to %s, want %s", i, got.Moved[i].NewPath, p)
		}
	}
	if c := h.content(t, month+"IMG_1 (1).MOV"); c != "IMG_1.MOV" {
		t.Errorf("the Live Photo's video holds %q", c)
	}
	if c := h.content(t, month+"IMG_1.jpg"); c != "taken" {
		t.Errorf("the photo already there holds %q", c)
	}
	h.content(t, "users/ann/cam/IMG_1.txt")

	h.moveOne(t, "ann", "remove", want[0])
	h.content(t, "users/ann/Photos/2024/03/IMG_1 (1).MOV")
}

// A pair's other file the caller may not change, or has marked private,
// stays behind.
func TestACompanionTheCallerKeptBackStays(t *testing.T) {
	h := newHarness(t)
	h.enable(t, 0)
	h.write(t, "users/bob/a.jpg", "x")
	h.write(t, "users/bob/a.nef", "x")
	h.write(t, "users/ann/b.jpg", "x")
	h.write(t, "users/ann/b.nef", "x")
	ann := h.users["ann"].ID
	testkit.GrantPathAccess(t, h.database, ann, "users/bob/a.jpg", accessutil.Write)
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: t.Context(), Queries: h.database.Queries, UserID: ann, State: visibilityutil.StatePrivate, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "users/ann/b.nef"}},
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.move(t, "ann", "add", "users/bob/a.jpg", "users/ann/b.jpg"); len(got.Moved) != 2 {
		t.Fatalf("add = %+v", got)
	}
	h.content(t, "users/bob/a.nef")
	h.content(t, "users/ann/b.nef")
}

func TestUnderSharedIgnoresThePhotoFolders(t *testing.T) {
	h := newHarness(t)
	on := h.enable(t, 0)
	photo := on.Path + "/a.jpg"
	h.write(t, photo, "x")
	h.write(t, "users/ann/mine.jpg", "x")
	if err := h.database.Queries.SetUserSettings(t.Context(), db.SetUserSettingsParams{
		UserID: h.users["ann"].ID, Settings: `{"photoFolders":{"folders":[{"serial":"","path":"groups"}]}}`,
	}); err != nil {
		t.Fatal(err)
	}
	wantPaths(t, "ann's library", h.paths(t, "ann", ""), "users/ann/mine.jpg")
	page := h.list(t, "ann", "under=shared")
	if len(page.Photos) != 1 || page.Photos[0].RelPath != photo || page.FolderFilter {
		t.Errorf("under=shared = %+v, want %s with no filter", page, photo)
	}
	w := h.do("ann", http.MethodGet, "/api/v0/photos/kinds?"+url.Values{"under": {"shared"}}.Encode(), nil)
	if w.Code != http.StatusOK {
		t.Errorf("kinds under=shared = %d %s", w.Code, w.Body)
	}
}
