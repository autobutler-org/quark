package files

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// photoOwner creates an account to own favorites and albums.
func photoOwner(t *testing.T, q db.Querier, username string) int64 {
	t.Helper()
	user, err := q.CreateUser(context.Background(), db.CreateUserParams{Username: username, PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatalf("CreateUser(%q): %v", username, err)
	}
	return user.ID
}

// favoriteKeys lists an account's favorites as "serial|path", sorted.
func favoriteKeys(t *testing.T, q db.Querier, userID int64) []string {
	t.Helper()
	rows, err := q.ListFavorites(context.Background(), userID)
	if err != nil {
		t.Fatalf("ListFavorites: %v", err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

// albumKeys lists an album's items as "serial|path", sorted.
func albumKeys(t *testing.T, q db.Querier, albumID int64) []string {
	t.Helper()
	rows, err := q.ListAlbumItems(context.Background(), albumID)
	if err != nil {
		t.Fatalf("ListAlbumItems: %v", err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

func favorite(t *testing.T, q db.Querier, userID int64, serial, relPath string) {
	t.Helper()
	if _, err := favorites.ToggleFavorite(context.Background(), q, userID, serial, relPath); err != nil {
		t.Fatalf("ToggleFavorite(%q): %v", relPath, err)
	}
}

// TestMoveFileCarriesFavoritesAndAlbumItems moves a file and a folder and
// checks that favorites and album membership follow, including a destination
// that already had rows and a sibling folder sharing the moved folder's prefix.
func TestMoveFileCarriesFavoritesAndAlbumItems(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, p := range []string{"a.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"} {
		if err := fsys.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	owner := photoOwner(t, q, "founder")

	for _, p := range []string{"a.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"} {
		favorite(t, q, owner, "", p)
	}
	// A stale row already sitting at a destination must not block the move.
	favorite(t, q, owner, "", "2024/trip/b.jpg")
	// Moves are keyed by path, so another account's favorite follows too.
	other := photoOwner(t, q, "other")
	favorite(t, q, other, "", "trip/sub/c.jpg")
	user, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: owner})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"trip/b.jpg", "2024/trip/b.jpg"} {
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: user.ID, RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}

	move := func(oldPath, newPath string) {
		t.Helper()
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldFilePath: oldPath, NewFilePath: newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", oldPath, newPath, err)
		}
	}
	move("a.jpg", "renamed.jpg")
	move("/trip", "2024/trip") // the file routes accept a leading slash

	want := []string{"|2024/trip/b.jpg", "|2024/trip/sub/c.jpg", "|renamed.jpg", "|trips/d.jpg"}
	if got := favoriteKeys(t, q, owner); !reflect.DeepEqual(got, want) {
		t.Errorf("favorites = %v, want %v", got, want)
	}
	if got, want := favoriteKeys(t, q, other), []string{"|2024/trip/sub/c.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("other account's favorites = %v, want %v", got, want)
	}
	fav, err := favorites.EnsureFavoritesAlbum(ctx, q, owner)
	if err != nil {
		t.Fatal(err)
	}
	if got := albumKeys(t, q, fav.ID); !reflect.DeepEqual(got, want) {
		t.Errorf("Favorites album = %v, want %v", got, want)
	}
	if got, want := albumKeys(t, q, user.ID), []string{"|2024/trip/b.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("user album = %v, want %v", got, want)
	}
}

// TestMoveFileIntoItsOwnSubtreeLeavesPhotoRowsAlone: MoveFavorites and
// MoveAlbumItems skip a row whose destination is taken by reading the table
// they are updating, which is only well defined while the moved paths and
// their destinations do not overlap. They overlap when a folder moves into
// itself, and a device refuses that rename before any row is touched.
func TestMoveFileIntoItsOwnSubtreeLeavesPhotoRowsAlone(t *testing.T) {
	const serial = "USB-2957"
	mountPoint := t.TempDir()
	paths := []string{"trip/b.jpg", "trip/inner/b.jpg"}
	for _, p := range paths {
		full := filepath.Join(mountPoint, "quark", "data", "files", p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	owner := photoOwner(t, q, "founder")
	for _, p := range paths {
		favorite(t, q, owner, serial, p)
	}

	if err := MoveFile(MoveFileParams{
		Ctx: context.Background(), Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
		OldFilePath: "trip", NewFilePath: "trip/inner", OldDeviceSerial: serial, NewDeviceSerial: serial,
	}); err == nil {
		t.Fatal("MoveFile(trip, trip/inner) succeeded, want the rename refused")
	}
	want := []string{serial + "|trip/b.jpg", serial + "|trip/inner/b.jpg"}
	if got := favoriteKeys(t, q, owner); !reflect.DeepEqual(got, want) {
		t.Errorf("favorites = %v, want %v", got, want)
	}
}

// TestDeleteFilesForgetsFavoritesAndAlbumItems deletes a file and a folder and
// waits for the background cleanup to drop their favorites and album rows,
// leaving a prefix-sharing sibling and another device's same path alone.
func TestDeleteFilesForgetsFavoritesAndAlbumItems(t *testing.T) {
	const serial = "USB-992"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	for _, p := range []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"} {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	owner := photoOwner(t, q, "founder")
	ctx := context.Background()

	for _, p := range []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"} {
		favorite(t, q, owner, serial, p)
	}
	favorite(t, q, owner, "", "gone.jpg") // same path, other device
	user, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: owner})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: user.ID, DeviceSerial: serial, RelPath: "trip/sub/c.jpg"}); err != nil {
		t.Fatal(err)
	}

	if err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	want := []string{"USB-992|keep.jpg", "USB-992|trips/d.jpg", "|gone.jpg"}
	sort.Strings(want)
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(favoriteKeys(t, q, owner), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := favoriteKeys(t, q, owner); !reflect.DeepEqual(got, want) {
		t.Fatalf("favorites = %v, want %v", got, want)
	}
	// Album cleanup runs just before the favorites cleanup, so it is done too.
	fav, err := favorites.EnsureFavoritesAlbum(ctx, q, owner)
	if err != nil {
		t.Fatal(err)
	}
	if got := albumKeys(t, q, fav.ID); !reflect.DeepEqual(got, want) {
		t.Errorf("Favorites album = %v, want %v", got, want)
	}
	if got := albumKeys(t, q, user.ID); len(got) != 0 {
		t.Errorf("user album = %v, want empty", got)
	}
}

// hashKeys lists every stored photo hash as "serial|path", sorted.
func hashKeys(t *testing.T, q db.Querier) []string {
	t.Helper()
	rows, err := q.ListNearDuplicates(context.Background())
	if err != nil {
		t.Fatalf("ListNearDuplicates: %v", err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

func hashPhoto(t *testing.T, q db.Querier, serial, relPath string) {
	t.Helper()
	if err := q.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
		DeviceSerial: serial,
		RelPath:      relPath,
		Dhash:        sql.NullString{String: "0000000000000000", Valid: true},
	}); err != nil {
		t.Fatalf("UpsertPhotoHash(%q): %v", relPath, err)
	}
}

// TestMoveFileMovesPhotoHashes: a moved photo's hashes follow it to the new
// path so neither duplicates (#1666) nor backup status (#3701) sees the old
// path or loses the moved photo's content hash.
func TestMoveFileMovesPhotoHashes(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, p := range []string{"a.jpg", "trip/b.jpg", "trips/c.jpg"} {
		if err := fsys.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	for _, p := range []string{"a.jpg", "trip/b.jpg", "trips/c.jpg"} {
		hashPhoto(t, q, "", p)
	}

	for _, m := range [][2]string{{"a.jpg", "renamed.jpg"}, {"trip", "2024/trip"}} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldFilePath: m[0], NewFilePath: m[1],
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m[0], m[1], err)
		}
	}

	if got, want := hashKeys(t, q), []string{"|2024/trip/b.jpg", "|renamed.jpg", "|trips/c.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("hashes = %v, want %v", got, want)
	}
}

// TestDeleteFilesDropsPhotoHashes: a deleted photo, or a photo in a deleted
// folder, loses its hashes; its neighbors keep theirs (#1666).
func TestDeleteFilesDropsPhotoHashes(t *testing.T) {
	const serial = "USB-1666"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trips/d.jpg"}
	for _, p := range paths {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	for _, p := range paths {
		hashPhoto(t, q, serial, p)
	}
	hashPhoto(t, q, "", "gone.jpg") // same path, other device

	if err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	want := []string{"USB-1666|keep.jpg", "USB-1666|trips/d.jpg", "|gone.jpg"}
	sort.Strings(want)
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(hashKeys(t, q), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := hashKeys(t, q); !reflect.DeepEqual(got, want) {
		t.Errorf("hashes = %v, want %v", got, want)
	}
}

// usbRegistry registers the namespace of a USB drive mounted at mountPoint,
// the way the server registers every device it finds.
func usbRegistry(t *testing.T, mountPoint, serial string) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{
		Registry: registry,
		Storage:  storageutil.NewStorageService(&usbDetector{mountPoint: mountPoint, serial: serial}),
	}); err != nil {
		t.Fatal(err)
	}
	return registry
}

// rotationOf is the saved rotation at a path, 0 when none is stored.
func rotationOf(t *testing.T, q db.Querier, serial, relPath string) int64 {
	t.Helper()
	quarters, err := q.GetPhotoRotation(context.Background(), db.GetPhotoRotationParams{DeviceSerial: serial, RelPath: relPath})
	if err == sql.ErrNoRows {
		return 0
	}
	if err != nil {
		t.Fatalf("GetPhotoRotation(%q, %q): %v", serial, relPath, err)
	}
	return quarters
}

func rotate(t *testing.T, q db.Querier, serial, relPath string, quarters int64) {
	t.Helper()
	if err := q.UpsertPhotoRotation(context.Background(), db.UpsertPhotoRotationParams{
		DeviceSerial: serial, RelPath: relPath, RotationQuarters: quarters,
	}); err != nil {
		t.Fatalf("UpsertPhotoRotation(%q): %v", relPath, err)
	}
}

// locationOf is the location edit at a path: "lat,lon", "removed" for a
// location taken away, or "" when none is stored.
func locationOf(t *testing.T, q db.Querier, serial, relPath string) string {
	t.Helper()
	row, err := q.GetPhotoLocationEdit(context.Background(), db.GetPhotoLocationEditParams{DeviceSerial: serial, RelPath: relPath})
	if err == sql.ErrNoRows {
		return ""
	}
	if err != nil {
		t.Fatalf("GetPhotoLocationEdit(%q, %q): %v", serial, relPath, err)
	}
	if row.LocationState == "removed" {
		return "removed"
	}
	return fmt.Sprintf("%g,%g", row.Latitude.Float64, row.Longitude.Float64)
}

// relocate stores a location edit at a path; removed stores "no location".
func relocate(t *testing.T, q db.Querier, serial, relPath string, removed bool) {
	t.Helper()
	params := db.SetPhotoLocationEditParams{
		DeviceSerial: serial, RelPath: relPath, LocationState: sql.NullString{String: "removed", Valid: true},
	}
	if !removed {
		params.LocationState.String = "set"
		params.Latitude = sql.NullFloat64{Float64: 48.5, Valid: true}
		params.Longitude = sql.NullFloat64{Float64: 2.25, Valid: true}
	}
	if err := q.SetPhotoLocationEdit(context.Background(), params); err != nil {
		t.Fatalf("SetPhotoLocationEdit(%q): %v", relPath, err)
	}
}

// keyFrameOffset is the offset of the key photo user sees at a path, 0 when
// it shows the camera's still.
func keyFrameOffset(t *testing.T, q db.Querier, user int64, serial, relPath string) int64 {
	t.Helper()
	got, _, err := photos.GetKeyFrame(photos.GetKeyFrameParams{
		Ctx: context.Background(), Queries: q, UserID: user, Serial: serial, RelPath: relPath,
	})
	if err != nil {
		t.Fatalf("GetKeyFrame(%q, %q): %v", serial, relPath, err)
	}
	return got.OffsetMs
}

// rotateAndKey saves a rotation of quarters at a path and, for user, a key
// photo at quarters×100 ms, so a test checks both rows follow the file (#4159).
func rotateAndKey(t *testing.T, q db.Querier, user int64, serial, relPath string, quarters int64) {
	t.Helper()
	rotate(t, q, serial, relPath, quarters)
	if err := q.UpsertPhotoKeyFrame(context.Background(), db.UpsertPhotoKeyFrameParams{
		UserID: user, DeviceSerial: serial, RelPath: relPath,
		OffsetMs: sql.NullInt64{Int64: quarters * 100, Valid: true}, Shared: true, Version: "v", Image: []byte{1},
	}); err != nil {
		t.Fatalf("UpsertPhotoKeyFrame(%q): %v", relPath, err)
	}
}

// TestMoveFileCarriesPhotoRotationAndLocation: a rotated photo stays rotated at its new
// path, whether it is renamed, moved inside a folder, or moved to another
// device (#4284). A rotation already stored at a replaced destination is the
// old file's and goes; a prefix-sharing sibling keeps its own. A Live Photo's
// key photo follows the same way (#4159).
func TestMoveFileCarriesPhotoRotationAndLocation(t *testing.T) {
	const usb = "USB-4284"
	ctx := context.Background()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(usb))
	registry := vfs.NewRegistry()
	for serial, fsys := range map[string]vfs.VFS{"": internal, usb: drive} {
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	for _, p := range []string{"a.jpg", "b.jpg", "replaced.jpg", "trip/c.jpg", "trip/sub/d.jpg", "trips/e.jpg", "far.jpg"} {
		if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	user := photoOwner(t, q, "alice")
	rotateAndKey(t, q, user, "", "a.jpg", 1)
	rotateAndKey(t, q, user, "", "replaced.jpg", 3)
	rotateAndKey(t, q, user, "", "trip/c.jpg", 2)
	rotateAndKey(t, q, user, "", "trip/sub/d.jpg", 3)
	rotateAndKey(t, q, user, "", "trips/e.jpg", 1)
	rotateAndKey(t, q, user, "", "far.jpg", 2)
	// Location edits follow the same rules (#4175).
	relocate(t, q, "", "a.jpg", false)
	relocate(t, q, "", "replaced.jpg", false)
	relocate(t, q, "", "trip/sub/d.jpg", true)
	relocate(t, q, "", "trips/e.jpg", true)
	relocate(t, q, "", "far.jpg", false)

	for _, m := range []struct{ oldSerial, oldPath, newSerial, newPath string }{
		{"", "a.jpg", "", "renamed.jpg"},
		{"", "b.jpg", "", "replaced.jpg"}, // b has no rotation; replaced.jpg's goes with its old content
		{"", "/trip", "", "2024/trip"},
		{"", "far.jpg", usb, "moved/far.jpg"},
	} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldDeviceSerial: m.oldSerial, OldFilePath: m.oldPath, NewDeviceSerial: m.newSerial, NewFilePath: m.newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m.oldPath, m.newPath, err)
		}
	}

	for _, c := range []struct{ serial, path, want string }{
		{"", "renamed.jpg", "48.5,2.25"},
		{"", "a.jpg", ""},
		{"", "replaced.jpg", ""},
		{"", "2024/trip/sub/d.jpg", "removed"},
		{"", "trip/sub/d.jpg", ""},
		{"", "trips/e.jpg", "removed"},
		{usb, "moved/far.jpg", "48.5,2.25"},
		{"", "far.jpg", ""},
	} {
		if got := locationOf(t, q, c.serial, c.path); got != c.want {
			t.Errorf("location of %q|%q = %q, want %q", c.serial, c.path, got, c.want)
		}
	}

	for _, c := range []struct {
		serial, path string
		want         int64
	}{
		{"", "renamed.jpg", 1},
		{"", "a.jpg", 0},
		{"", "replaced.jpg", 0},
		{"", "2024/trip/c.jpg", 2},
		{"", "2024/trip/sub/d.jpg", 3},
		{"", "trip/c.jpg", 0},
		{"", "trip/sub/d.jpg", 0},
		{"", "trips/e.jpg", 1},
		{usb, "moved/far.jpg", 2},
		{"", "far.jpg", 0},
	} {
		if got := rotationOf(t, q, c.serial, c.path); got != c.want {
			t.Errorf("rotation of %q|%q = %d, want %d", c.serial, c.path, got, c.want)
		}
		if got := keyFrameOffset(t, q, user, c.serial, c.path); got != c.want*100 {
			t.Errorf("key photo of %q|%q = %d, want %d", c.serial, c.path, got, c.want*100)
		}
	}
}

// TestDeleteFilesForgetsPhotoRotationAndLocation: a deleted photo, or a photo in a
// deleted folder, loses its saved rotation; a prefix-sharing sibling and the
// same path on another device keep theirs. A Live Photo's key photo goes the
// same way (#4159).
func TestDeleteFilesForgetsPhotoRotationAndLocation(t *testing.T) {
	const serial = "USB-4284"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
	for _, p := range paths {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	user := photoOwner(t, q, "alice")
	for _, p := range paths {
		rotateAndKey(t, q, user, serial, p, 1)
	}
	rotateAndKey(t, q, user, "", "gone.jpg", 2) // same path, other device
	for _, p := range paths {
		relocate(t, q, serial, p, false)
	}
	relocate(t, q, "", "gone.jpg", true)

	if err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	rotations := func() []int64 {
		return []int64{
			rotationOf(t, q, serial, "keep.jpg"),
			rotationOf(t, q, serial, "trips/d.jpg"),
			rotationOf(t, q, "", "gone.jpg"),
			rotationOf(t, q, serial, "gone.jpg"),
			rotationOf(t, q, serial, "trip/b.jpg"),
			rotationOf(t, q, serial, "trip/sub/c.jpg"),
		}
	}
	want := []int64{1, 1, 2, 0, 0, 0}
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(rotations(), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := rotations(); !reflect.DeepEqual(got, want) {
		t.Errorf("rotations (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %v, want %v", got, want)
	}
	locations := func() []string {
		return []string{
			locationOf(t, q, serial, "keep.jpg"),
			locationOf(t, q, serial, "trips/d.jpg"),
			locationOf(t, q, "", "gone.jpg"),
			locationOf(t, q, serial, "gone.jpg"),
			locationOf(t, q, serial, "trip/b.jpg"),
			locationOf(t, q, serial, "trip/sub/c.jpg"),
		}
	}
	wantLocations := []string{"48.5,2.25", "48.5,2.25", "removed", "", "", ""}
	for !reflect.DeepEqual(locations(), wantLocations) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := locations(); !reflect.DeepEqual(got, wantLocations) {
		t.Errorf("location edits (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %q, want %q", got, wantLocations)
	}
	keys := func() []int64 {
		return []int64{
			keyFrameOffset(t, q, user, serial, "keep.jpg"),
			keyFrameOffset(t, q, user, serial, "trips/d.jpg"),
			keyFrameOffset(t, q, user, "", "gone.jpg"),
			keyFrameOffset(t, q, user, serial, "gone.jpg"),
			keyFrameOffset(t, q, user, serial, "trip/b.jpg"),
			keyFrameOffset(t, q, user, serial, "trip/sub/c.jpg"),
		}
	}
	wantKeys := []int64{100, 100, 200, 0, 0, 0}
	for !reflect.DeepEqual(keys(), wantKeys) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := keys(); !reflect.DeepEqual(got, wantKeys) {
		t.Errorf("key photos (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %v, want %v", got, wantKeys)
	}
}

// backupDevice registers a device for the account and records that it copied
// the photos at paths on the device with serial.
func backupDevice(t *testing.T, q db.Querier, userID int64, serial string, paths ...string) int64 {
	t.Helper()
	device, err := q.RegisterPhotoBackupDevice(context.Background(), db.RegisterPhotoBackupDeviceParams{
		UserID: userID, ClientID: "device-3569", Platform: "ios",
	})
	if err != nil {
		t.Fatalf("RegisterPhotoBackupDevice: %v", err)
	}
	for _, p := range paths {
		if _, err := q.AddPhotoBackupUpload(context.Background(), db.AddPhotoBackupUploadParams{
			BackupDeviceID: device.ID, DeviceSerial: serial, RelPath: p,
		}); err != nil {
			t.Fatalf("AddPhotoBackupUpload(%q): %v", p, err)
		}
	}
	return device.ID
}

func backupCount(t *testing.T, q db.Querier, deviceID int64) int64 {
	t.Helper()
	count, err := q.CountPhotoBackupUploads(context.Background(), deviceID)
	if err != nil {
		t.Fatalf("CountPhotoBackupUploads: %v", err)
	}
	return count
}

// TestMoveFileCarriesBackupRecords: a photo a phone copied is still on the
// Quark after it is renamed or its folder is moved, so its backup record
// follows it to the new path (#3569).
func TestMoveFileCarriesBackupRecords(t *testing.T) {
	ctx := context.Background()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"a.jpg", "trip/c.jpg"} {
		if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	device := backupDevice(t, q, photoOwner(t, q, "ann"), "", "a.jpg", "trip/c.jpg")

	for _, m := range []struct{ oldPath, newPath string }{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldFilePath: m.oldPath, NewFilePath: m.newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m.oldPath, m.newPath, err)
		}
	}
	if got := backupCount(t, q, device); got != 2 {
		t.Fatalf("records after the moves = %d, want 2", got)
	}
	// The records are at the new paths: dropping each new path drops one.
	for _, p := range []string{"renamed.jpg", "2024/trip"} {
		if err := q.DeletePhotoBackupUploadsUnder(ctx, db.DeletePhotoBackupUploadsUnderParams{RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}
	if got := backupCount(t, q, device); got != 0 {
		t.Errorf("records left at the old paths = %d, want 0", got)
	}
}

// TestMoveFileCarriesImportRecords: a photo waiting in an account's To-Do
// (#978) stays there after it is renamed or its folder is moved.
func TestMoveFileCarriesImportRecords(t *testing.T) {
	ctx := context.Background()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"a.jpg", "trip/c.jpg"} {
		if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	owner := photoOwner(t, q, "ann")
	for _, p := range []string{"a.jpg", "trip/c.jpg"} {
		if err := q.AddPhotoImport(ctx, db.AddPhotoImportParams{UserID: owner, RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}
	for _, m := range []struct{ oldPath, newPath string }{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldFilePath: m.oldPath, NewFilePath: m.newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m.oldPath, m.newPath, err)
		}
	}
	rows, err := q.ListPhotoImportsSince(ctx, db.ListPhotoImportsSinceParams{UserID: owner})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, row := range rows {
		got = append(got, row.RelPath)
	}
	slices.Sort(got)
	if want := []string{"2024/trip/c.jpg", "renamed.jpg"}; !slices.Equal(got, want) {
		t.Errorf("imports after the moves = %v, want %v", got, want)
	}
}

// TestDeleteFilesForgetsBackupRecords: a deleted photo is no longer safely on
// the Quark, so it stops counting toward what its device copied (#3569).
func TestDeleteFilesForgetsBackupRecords(t *testing.T) {
	const serial = "USB-3569"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trips/d.jpg"}
	for _, p := range paths {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	device := backupDevice(t, q, photoOwner(t, q, "ann"), serial, paths...)

	if err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	deadline := time.Now().Add(5 * time.Second)
	for backupCount(t, q, device) != 2 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := backupCount(t, q, device); got != 2 {
		t.Errorf("records after deleting gone.jpg and trip = %d, want 2 (keep.jpg, trips/d.jpg)", got)
	}
}

// exclusionKeys lists a collection's exclusions as "serial|path", sorted.
func exclusionKeys(t *testing.T, q db.Querier, albumID int64) []string {
	t.Helper()
	rows, err := q.ListAlbumExclusions(context.Background(), albumID)
	if err != nil {
		t.Fatalf("ListAlbumExclusions: %v", err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

// newCollection makes a rule-based collection owned by userID, holding the
// exclusions given (#3570).
func newCollection(t *testing.T, q db.Querier, userID int64, serial string, excluded ...string) int64 {
	t.Helper()
	ctx := context.Background()
	album, err := q.CreateCollection(ctx, db.CreateCollectionParams{
		Name: "Screens", UserID: userID, Rules: sql.NullString{String: `{"fileTypes":["jpg"]}`, Valid: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range excluded {
		if err := q.AddAlbumExclusion(ctx, db.AddAlbumExclusionParams{AlbumID: album.ID, DeviceSerial: serial, RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}
	return album.ID
}

// TestMoveFileCarriesCollectionExclusions: a photo taken out of a collection
// stays out when it, or its folder, is moved or renamed (#3570).
func TestMoveFileCarriesCollectionExclusions(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, p := range []string{"a.jpg", "trip/b.jpg", "trips/d.jpg"} {
		if err := fsys.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	collection := newCollection(t, q, photoOwner(t, q, "founder"), "", "a.jpg", "trip/b.jpg", "trips/d.jpg")

	for _, move := range [][2]string{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldFilePath: move[0], NewFilePath: move[1],
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", move[0], move[1], err)
		}
	}

	want := []string{"|2024/trip/b.jpg", "|renamed.jpg", "|trips/d.jpg"}
	if got := exclusionKeys(t, q, collection); !reflect.DeepEqual(got, want) {
		t.Errorf("exclusions = %v, want %v", got, want)
	}
}

// TestDeleteFilesForgetsCollectionExclusions: deleting a file or folder drops
// its exclusions, and leaves a prefix-sharing sibling's alone.
func TestDeleteFilesForgetsCollectionExclusions(t *testing.T) {
	const serial = "USB-3570"
	mountPoint := t.TempDir()
	for _, p := range []string{"gone.jpg", "trip/b.jpg", "trips/d.jpg"} {
		full := filepath.Join(mountPoint, "quark", "data", "files", p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	collection := newCollection(t, q, photoOwner(t, q, "founder"), serial, "gone.jpg", "trip/b.jpg", "trips/d.jpg")

	if err := DeleteFiles(DeleteFilesParams{
		Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
		RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	want := []string{serial + "|trips/d.jpg"}
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(exclusionKeys(t, q, collection), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := exclusionKeys(t, q, collection); !reflect.DeepEqual(got, want) {
		t.Errorf("exclusions = %v, want %v", got, want)
	}
}

// correctedDates lists the stored date corrections as "serial|path", sorted.
func correctedDates(t *testing.T, q db.Querier) []string {
	t.Helper()
	rows, err := q.ListPhotoDateEdits(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

// TestMoveAndDeleteCarryCorrectedDates: a photo's corrected capture date
// follows it through a rename, a folder move and a move to another device,
// and goes when the photo or its folder is deleted (#4174).
func TestMoveAndDeleteCarryCorrectedDates(t *testing.T) {
	const usb = "USB-4174"
	ctx := context.Background()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(usb))
	registry := vfs.NewRegistry()
	for serial, fsys := range map[string]vfs.VFS{"": internal, usb: drive} {
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	paths := []string{"a.jpg", "trip/c.jpg", "trips/e.jpg", "far.jpg", "gone.jpg"}
	database := dbtest.NewDB(t)
	q := database.Queries
	for _, p := range paths {
		if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
		if err := q.SetPhotoDateEdit(ctx, db.SetPhotoDateEditParams{
			RelPath: p, TakenAt: sql.NullTime{Time: time.Date(1994, 7, 1, 0, 0, 0, 0, time.UTC), Valid: true},
		}); err != nil {
			t.Fatal(err)
		}
	}
	for _, m := range []struct{ oldSerial, oldPath, newSerial, newPath string }{
		{"", "a.jpg", "", "renamed.jpg"},
		{"", "/trip", "", "2024/trip"},
		{"", "far.jpg", usb, "moved/far.jpg"},
	} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldDeviceSerial: m.oldSerial, OldFilePath: m.oldPath, NewDeviceSerial: m.newSerial, NewFilePath: m.newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m.oldPath, m.newPath, err)
		}
	}
	if got, want := correctedDates(t, q), []string{
		"USB-4174|moved/far.jpg", "|2024/trip/c.jpg", "|gone.jpg", "|renamed.jpg", "|trips/e.jpg",
	}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after the moves = %v, want %v", got, want)
	}

	// The mem VFS keeps no trash, so the delete runs on a drive on disk.
	const disk = "DISK-4174"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	for _, p := range []string{"keep.jpg", "gone.jpg", "trip/b.jpg"} {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := q.SetPhotoDateEdit(ctx, db.SetPhotoDateEditParams{
			DeviceSerial: disk, RelPath: p, TakenAt: sql.NullTime{Time: time.Date(1994, 7, 1, 0, 0, 0, 0, time.UTC), Valid: true},
		}); err != nil {
			t.Fatal(err)
		}
	}
	if err := DeleteFiles(DeleteFilesParams{
		Registry: usbRegistry(t, mountPoint, disk), EventBus: eventbus.New(), Database: database,
		RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: disk,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}
	want := []string{"DISK-4174|keep.jpg", "USB-4174|moved/far.jpg", "|2024/trip/c.jpg", "|gone.jpg", "|renamed.jpg", "|trips/e.jpg"}
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(correctedDates(t, q), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := correctedDates(t, q); !reflect.DeepEqual(got, want) {
		t.Errorf("after the delete = %v, want %v", got, want)
	}
}
