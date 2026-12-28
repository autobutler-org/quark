package files

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func resetPhotoRows(t *testing.T, sqlDB *sql.DB) {
	t.Helper()
	if _, err := sqlDB.Exec(`
		DELETE FROM photo_favorites;
		DELETE FROM photo_album_exclusions;
		DELETE FROM photo_album_items;
		DELETE FROM photo_albums;
		DELETE FROM photo_hashes;
		DELETE FROM photo_rotations;
		DELETE FROM photo_edits;
		DELETE FROM photo_key_frames;
		DELETE FROM photo_backup_uploads;
		DELETE FROM photo_backup_devices;
		DELETE FROM photo_imports;
		DELETE FROM photo_captions;
		DELETE FROM photo_tag_items;
		DELETE FROM photo_tags;`); err != nil {
		t.Fatalf("reset photo rows: %v", err)
	}
}

func writeDiskFiles(t *testing.T, filesDir string, paths ...string) {
	t.Helper()
	for _, p := range paths {
		testkit.WriteFile(t, filesDir, p, []byte("x"))
	}
}

func deleteFilesAndWait(t *testing.T, params DeleteFilesParams) {
	t.Helper()
	var bg sync.WaitGroup
	params.Background = &bg
	t.Cleanup(bg.Wait)
	if err := DeleteFiles(params); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}
	bg.Wait()
}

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

// TestMoveFile_CarriesPhotoRows shares one DB across move scenarios verifying
// that favorites, album items, hashes, rotations, locations, key frames, backup
// records, import records, collection exclusions, and corrected dates follow
// moved files and folders.
func TestMoveFile_CarriesPhotoRows(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries
	founder := photoOwner(t, q, "founder")
	other := photoOwner(t, q, "other")
	alice := photoOwner(t, q, "alice")
	ann := photoOwner(t, q, "ann")

	t.Run("favorites and album items", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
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
		for _, p := range []string{"a.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"} {
			favorite(t, q, founder, "", p)
		}
		// A stale row already sitting at a destination must not block the move.
		favorite(t, q, founder, "", "2024/trip/b.jpg")
		// Moves are keyed by path, so another account's favorite follows too.
		favorite(t, q, other, "", "trip/sub/c.jpg")
		user, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: founder})
		if err != nil {
			t.Fatal(err)
		}
		for _, p := range []string{"trip/b.jpg", "2024/trip/b.jpg"} {
			if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: user.ID, RelPath: p}); err != nil {
				t.Fatal(err)
			}
		}

		for _, m := range [][2]string{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
			if err := MoveFile(MoveFileParams{
				Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
				OldFilePath: m[0], NewFilePath: m[1],
			}); err != nil {
				t.Fatalf("MoveFile(%q, %q): %v", m[0], m[1], err)
			}
		}

		want := []string{"|2024/trip/b.jpg", "|2024/trip/sub/c.jpg", "|renamed.jpg", "|trips/d.jpg"}
		if got := favoriteKeys(t, q, founder); !reflect.DeepEqual(got, want) {
			t.Errorf("favorites = %v, want %v", got, want)
		}
		if got, want := favoriteKeys(t, q, other), []string{"|2024/trip/sub/c.jpg"}; !reflect.DeepEqual(got, want) {
			t.Errorf("other account's favorites = %v, want %v", got, want)
		}
		fav, err := favorites.EnsureFavoritesAlbum(ctx, q, founder)
		if err != nil {
			t.Fatal(err)
		}
		if got := albumKeys(t, q, fav.ID); !reflect.DeepEqual(got, want) {
			t.Errorf("Favorites album = %v, want %v", got, want)
		}
		if got, want := albumKeys(t, q, user.ID), []string{"|2024/trip/b.jpg"}; !reflect.DeepEqual(got, want) {
			t.Errorf("user album = %v, want %v", got, want)
		}
	})

	// MoveFavorites and MoveAlbumItems skip a row whose destination is taken
	// by reading the table they are updating, which is only well defined while
	// moved paths and destinations do not overlap.
	t.Run("into its own subtree leaves photo rows alone", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-2957"
		mountPoint := t.TempDir()
		paths := []string{"trip/b.jpg", "trip/inner/b.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			favorite(t, q, founder, serial, p)
		}

		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			OldFilePath: "trip", NewFilePath: "trip/inner", OldDeviceSerial: serial, NewDeviceSerial: serial,
		}); err == nil {
			t.Fatal("MoveFile(trip, trip/inner) succeeded, want the rename refused")
		}
		want := []string{serial + "|trip/b.jpg", serial + "|trip/inner/b.jpg"}
		if got := favoriteKeys(t, q, founder); !reflect.DeepEqual(got, want) {
			t.Errorf("favorites = %v, want %v", got, want)
		}
	})

	// A moved photo's hashes follow it to the new path so neither duplicates
	// (#1666) nor backup status (#3701) sees the old path or loses the hash.
	t.Run("photo hashes", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
		for _, p := range []string{"a.jpg", "trip/b.jpg", "trips/c.jpg"} {
			if err := fsys.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}
			hashPhoto(t, q, "", p)
		}
		registry := vfs.NewRegistry()
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
			t.Fatal(err)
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
	})

	// Rotation, location edit, and Live Photo key photo follow the file (#4284, #4175, #4159).
	t.Run("photo rotation and location", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const usb = "USB-4284"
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
		rotateAndKey(t, q, alice, "", "a.jpg", 1)
		rotateAndKey(t, q, alice, "", "replaced.jpg", 3)
		rotateAndKey(t, q, alice, "", "trip/c.jpg", 2)
		rotateAndKey(t, q, alice, "", "trip/sub/d.jpg", 3)
		rotateAndKey(t, q, alice, "", "trips/e.jpg", 1)
		rotateAndKey(t, q, alice, "", "far.jpg", 2)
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
			if got := keyFrameOffset(t, q, alice, c.serial, c.path); got != c.want*100 {
				t.Errorf("key photo of %q|%q = %d, want %d", c.serial, c.path, got, c.want*100)
			}
		}
	})

	// Backup records follow moved photos (#3569).
	t.Run("backup records", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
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
		device := backupDevice(t, q, ann, "", "a.jpg", "trip/c.jpg")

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
		for _, p := range []string{"renamed.jpg", "2024/trip"} {
			if err := q.DeletePhotoBackupUploadsUnder(ctx, db.DeletePhotoBackupUploadsUnderParams{RelPath: p}); err != nil {
				t.Fatal(err)
			}
		}
		if got := backupCount(t, q, device); got != 0 {
			t.Errorf("records left at the old paths = %d, want 0", got)
		}
	})

	// Import records stay in an account's To-Do after moves (#978).
	t.Run("import records", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
		registry := vfs.NewRegistry()
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
			t.Fatal(err)
		}
		for _, p := range []string{"a.jpg", "trip/c.jpg"} {
			if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}
			if err := q.AddPhotoImport(ctx, db.AddPhotoImportParams{UserID: ann, RelPath: p}); err != nil {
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
		rows, err := q.ListPhotoImportsSince(ctx, db.ListPhotoImportsSinceParams{UserID: ann})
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
	})

	// Collection exclusions follow moved photos (#3570).
	t.Run("collection exclusions", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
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
		collection := newCollection(t, q, founder, "", "a.jpg", "trip/b.jpg", "trips/d.jpg")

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
	})

	// Corrected capture dates follow moves and drop on delete (#4174).
	t.Run("corrected dates move and delete", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const usb = "USB-4174"
		internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
		drive := vfstest.NewMemVFS(vfs.FilesNamespace(usb))
		registry := vfs.NewRegistry()
		for serial, fsys := range map[string]vfs.VFS{"": internal, usb: drive} {
			if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
				t.Fatal(err)
			}
		}
		for _, p := range []string{"a.jpg", "trip/c.jpg", "trips/e.jpg", "far.jpg", "gone.jpg"} {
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
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			if err := q.SetPhotoDateEdit(ctx, db.SetPhotoDateEditParams{
				DeviceSerial: disk, RelPath: p, TakenAt: sql.NullTime{Time: time.Date(1994, 7, 1, 0, 0, 0, 0, time.UTC), Valid: true},
			}); err != nil {
				t.Fatal(err)
			}
		}
		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, disk), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: disk,
		})
		want := []string{"DISK-4174|keep.jpg", "USB-4174|moved/far.jpg", "|2024/trip/c.jpg", "|gone.jpg", "|renamed.jpg", "|trips/e.jpg"}
		if got := correctedDates(t, q); !reflect.DeepEqual(got, want) {
			t.Errorf("after the delete = %v, want %v", got, want)
		}
	})
}

// TestDeleteFiles_DropsPhotoRows shares one DB across delete scenarios
// verifying that background cleanup removes favorites, album items, hashes,
// rotations, locations, key frames, backup records, and collection exclusions.
func TestDeleteFiles_DropsPhotoRows(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries
	founder := photoOwner(t, q, "founder")
	alice := photoOwner(t, q, "alice")
	ann := photoOwner(t, q, "ann")

	t.Run("favorites and album items", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-992"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			favorite(t, q, founder, serial, p)
		}
		favorite(t, q, founder, "", "gone.jpg") // same path, other device
		user, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: founder})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: user.ID, DeviceSerial: serial, RelPath: "trip/sub/c.jpg"}); err != nil {
			t.Fatal(err)
		}

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		want := []string{"USB-992|keep.jpg", "USB-992|trips/d.jpg", "|gone.jpg"}
		sort.Strings(want)
		if got := favoriteKeys(t, q, founder); !reflect.DeepEqual(got, want) {
			t.Fatalf("favorites = %v, want %v", got, want)
		}
		fav, err := favorites.EnsureFavoritesAlbum(ctx, q, founder)
		if err != nil {
			t.Fatal(err)
		}
		if got := albumKeys(t, q, fav.ID); !reflect.DeepEqual(got, want) {
			t.Errorf("Favorites album = %v, want %v", got, want)
		}
		if got := albumKeys(t, q, user.ID); len(got) != 0 {
			t.Errorf("user album = %v, want empty", got)
		}
	})

	t.Run("photo hashes", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-1666"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			hashPhoto(t, q, serial, p)
		}
		hashPhoto(t, q, "", "gone.jpg")

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		want := []string{"USB-1666|keep.jpg", "USB-1666|trips/d.jpg", "|gone.jpg"}
		sort.Strings(want)
		if got := hashKeys(t, q); !reflect.DeepEqual(got, want) {
			t.Errorf("hashes = %v, want %v", got, want)
		}
	})

	t.Run("photo rotation and location", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-4284"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			rotateAndKey(t, q, alice, serial, p, 1)
			relocate(t, q, serial, p, false)
		}
		rotateAndKey(t, q, alice, "", "gone.jpg", 2) // same path, other device
		relocate(t, q, "", "gone.jpg", true)

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		rotations := []int64{
			rotationOf(t, q, serial, "keep.jpg"),
			rotationOf(t, q, serial, "trips/d.jpg"),
			rotationOf(t, q, "", "gone.jpg"),
			rotationOf(t, q, serial, "gone.jpg"),
			rotationOf(t, q, serial, "trip/b.jpg"),
			rotationOf(t, q, serial, "trip/sub/c.jpg"),
		}
		if want := []int64{1, 1, 2, 0, 0, 0}; !reflect.DeepEqual(rotations, want) {
			t.Errorf("rotations (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %v, want %v", rotations, want)
		}
		locations := []string{
			locationOf(t, q, serial, "keep.jpg"),
			locationOf(t, q, serial, "trips/d.jpg"),
			locationOf(t, q, "", "gone.jpg"),
			locationOf(t, q, serial, "gone.jpg"),
			locationOf(t, q, serial, "trip/b.jpg"),
			locationOf(t, q, serial, "trip/sub/c.jpg"),
		}
		if want := []string{"48.5,2.25", "48.5,2.25", "removed", "", "", ""}; !reflect.DeepEqual(locations, want) {
			t.Errorf("location edits (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %q, want %q", locations, want)
		}
		keys := []int64{
			keyFrameOffset(t, q, alice, serial, "keep.jpg"),
			keyFrameOffset(t, q, alice, serial, "trips/d.jpg"),
			keyFrameOffset(t, q, alice, "", "gone.jpg"),
			keyFrameOffset(t, q, alice, serial, "gone.jpg"),
			keyFrameOffset(t, q, alice, serial, "trip/b.jpg"),
			keyFrameOffset(t, q, alice, serial, "trip/sub/c.jpg"),
		}
		if want := []int64{100, 100, 200, 0, 0, 0}; !reflect.DeepEqual(keys, want) {
			t.Errorf("key photos (keep, trips/d, other device's gone, gone, trip/b, trip/sub/c) = %v, want %v", keys, want)
		}
	})

	t.Run("backup records", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-3569"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		device := backupDevice(t, q, ann, serial, paths...)

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		if got := backupCount(t, q, device); got != 2 {
			t.Errorf("records after deleting gone.jpg and trip = %d, want 2 (keep.jpg, trips/d.jpg)", got)
		}
	})

	t.Run("collection exclusions", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-3570"
		mountPoint := t.TempDir()
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), "gone.jpg", "trip/b.jpg", "trips/d.jpg")
		collection := newCollection(t, q, founder, serial, "gone.jpg", "trip/b.jpg", "trips/d.jpg")

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		if want := []string{serial + "|trips/d.jpg"}; !reflect.DeepEqual(exclusionKeys(t, q, collection), want) {
			t.Errorf("exclusions = %v, want %v", exclusionKeys(t, q, collection), want)
		}
	})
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

func captionOf(t *testing.T, q db.Querier, serial, relPath string) string {
	t.Helper()
	caption, err := q.GetPhotoCaption(context.Background(), db.GetPhotoCaptionParams{DeviceSerial: serial, RelPath: relPath})
	if errors.Is(err, sql.ErrNoRows) {
		return ""
	}
	if err != nil {
		t.Fatalf("GetPhotoCaption(%q, %q): %v", serial, relPath, err)
	}
	return caption
}

func caption(t *testing.T, q db.Querier, serial, relPath, text string) {
	t.Helper()
	if err := q.UpsertPhotoCaption(context.Background(), db.UpsertPhotoCaptionParams{
		DeviceSerial: serial, RelPath: relPath, Caption: text,
	}); err != nil {
		t.Fatalf("UpsertPhotoCaption(%q): %v", relPath, err)
	}
}

// TestPhotoCaptions_MoveAndDelete checks that captions travel with moved
// photos and are dropped when their photo or folder is deleted (#4176).
func TestPhotoCaptions_MoveAndDelete(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries

	t.Run("move carries caption", func(t *testing.T) {
		const usb = "USB-4176"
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
		caption(t, q, "", "a.jpg", "Grandma's 90th")
		caption(t, q, "", "replaced.jpg", "Old file")
		caption(t, q, "", "trip/c.jpg", "Harbour")
		caption(t, q, "", "trip/sub/d.jpg", "Lighthouse")
		caption(t, q, "", "trips/e.jpg", "Sibling")
		caption(t, q, "", "far.jpg", "Far away")

		for _, m := range []struct{ oldSerial, oldPath, newSerial, newPath string }{
			{"", "a.jpg", "", "renamed.jpg"},
			{"", "b.jpg", "", "replaced.jpg"},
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
			{"", "renamed.jpg", "Grandma's 90th"},
			{"", "a.jpg", ""},
			{"", "replaced.jpg", ""},
			{"", "2024/trip/c.jpg", "Harbour"},
			{"", "2024/trip/sub/d.jpg", "Lighthouse"},
			{"", "trip/c.jpg", ""},
			{"", "trips/e.jpg", "Sibling"},
			{usb, "moved/far.jpg", "Far away"},
			{"", "far.jpg", ""},
		} {
			if got := captionOf(t, q, c.serial, c.path); got != c.want {
				t.Errorf("caption of %q|%q = %q, want %q", c.serial, c.path, got, c.want)
			}
		}
	})

	t.Run("delete forgets caption", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-4176"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			caption(t, q, serial, p, "on "+p)
		}
		caption(t, q, "", "gone.jpg", "other device")

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		captions := []string{
			captionOf(t, q, serial, "keep.jpg"),
			captionOf(t, q, serial, "trips/d.jpg"),
			captionOf(t, q, "", "gone.jpg"),
			captionOf(t, q, serial, "gone.jpg"),
			captionOf(t, q, serial, "trip/b.jpg"),
			captionOf(t, q, serial, "trip/sub/c.jpg"),
		}
		if want := []string{"on keep.jpg", "on trips/d.jpg", "other device", "", "", ""}; !reflect.DeepEqual(captions, want) {
			t.Errorf("captions = %q, want %q", captions, want)
		}
	})
}

// tagPhotos creates a tag for an account and puts it on each path.
func tagPhotos(t *testing.T, q db.Querier, userID int64, name, serial string, relPaths ...string) {
	t.Helper()
	ctx := context.Background()
	tag, err := q.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: name})
	if err != nil {
		t.Fatalf("CreatePhotoTag(%q): %v", name, err)
	}
	for _, p := range relPaths {
		if err := q.AddPhotoTagItem(ctx, db.AddPhotoTagItemParams{TagID: tag.ID, DeviceSerial: serial, RelPath: p}); err != nil {
			t.Fatalf("AddPhotoTagItem(%q): %v", p, err)
		}
	}
}

// taggedKeys lists the photos an account has tagged as "serial|path", sorted.
func taggedKeys(t *testing.T, q db.Querier, userID int64) []string {
	t.Helper()
	rows, err := q.ListPhotoTagItems(context.Background(), userID)
	if err != nil {
		t.Fatalf("ListPhotoTagItems: %v", err)
	}
	keys := []string{}
	for _, r := range rows {
		keys = append(keys, r.DeviceSerial+"|"+r.RelPath)
	}
	sort.Strings(keys)
	return keys
}

// TestPhotoTags_MoveAndDelete checks that photo tags travel with moved files
// and folders and drop their item rows on delete while keeping the tag itself.
func TestPhotoTags_MoveAndDelete(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries
	owner, other := photoOwner(t, q, "founder"), photoOwner(t, q, "other")

	t.Run("move carries photo tags", func(t *testing.T) {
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
		// 2024/trip/b.jpg is a stale row at a destination: it must not block the move.
		tagPhotos(t, q, owner, "garden", "", "a.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg", "2024/trip/b.jpg")
		tagPhotos(t, q, other, "garden", "", "trip/sub/c.jpg")

		for _, m := range [][2]string{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
			if err := MoveFile(MoveFileParams{
				Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
				OldFilePath: m[0], NewFilePath: m[1],
			}); err != nil {
				t.Fatalf("MoveFile(%q, %q): %v", m[0], m[1], err)
			}
		}

		want := []string{"|2024/trip/b.jpg", "|2024/trip/sub/c.jpg", "|renamed.jpg", "|trips/d.jpg"}
		if got := taggedKeys(t, q, owner); !reflect.DeepEqual(got, want) {
			t.Errorf("tagged photos = %v, want %v", got, want)
		}
		if got, want := taggedKeys(t, q, other), []string{"|2024/trip/sub/c.jpg"}; !reflect.DeepEqual(got, want) {
			t.Errorf("other account's tagged photos = %v, want %v", got, want)
		}
	})

	t.Run("delete drops photo tags", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-992"
		mountPoint := t.TempDir()
		paths := []string{"gone.jpg", "trip/b.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		tagPhotos(t, q, owner, "garden", serial, paths...)
		tagPhotos(t, q, owner, "school", "", "gone.jpg")

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		if want := []string{"USB-992|trips/d.jpg", "|gone.jpg"}; !reflect.DeepEqual(taggedKeys(t, q, owner), want) {
			t.Errorf("tagged photos = %v, want %v", taggedKeys(t, q, owner), want)
		}
		if tags, err := q.ListPhotoTags(ctx, owner); err != nil || len(tags) != 2 {
			t.Errorf("ListPhotoTags = %v, %v, want both tags kept", tags, err)
		}
	})
}
