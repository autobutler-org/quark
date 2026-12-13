package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// onBothEngines runs test against a fresh SQLite database and, under
// DB_BACKEND=postgres, a fresh PostgreSQL schema.
func onBothEngines(t *testing.T, test func(t *testing.T, database *db.DatabaseSqlc)) {
	t.Run("sqlite", func(t *testing.T) {
		test(t, dbtest.NewDB(t))
	})
	t.Run("postgres", func(t *testing.T) {
		database, err := db.ConnectToPostgres(dbtest.PostgresURL(t))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = database.Db.Close() })
		test(t, database)
	})
}

// mergeFixture is a USB drive holding the two copies a.jpg and b.jpg.
type mergeFixture struct {
	serial     string
	mountPoint string
	filesDir   string
}

func newMergeFixture(t *testing.T, files ...string) mergeFixture {
	t.Helper()
	f := mergeFixture{serial: "USB-4185", mountPoint: t.TempDir()}
	f.filesDir = filepath.Join(f.mountPoint, "quark", "data", "files")
	for _, p := range files {
		full := filepath.Join(f.filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

// merge deletes b.jpg into a.jpg, letting every account but stranger read
// a.jpg.
func (f mergeFixture) merge(t *testing.T, database *db.DatabaseSqlc, stranger int64) error {
	t.Helper()
	return f.mergeFrom(t, database, stranger, f.serial)
}

// mergeFrom deletes b.jpg on the device deleteSerial into a.jpg.
func (f mergeFixture) mergeFrom(t *testing.T, database *db.DatabaseSqlc, stranger int64, deleteSerial string) error {
	t.Helper()
	err := MergeDuplicate(MergeDuplicateParams{
		Ctx:          context.Background(),
		Registry:     usbRegistry(t, f.mountPoint, f.serial),
		EventBus:     eventbus.New(),
		Database:     database,
		KeepSerial:   f.serial,
		KeepPath:     "a.jpg",
		DeleteSerial: deleteSerial,
		DeletePath:   "b.jpg",
		ReadableBy: func(userID int64, serial, relPath string) (bool, error) {
			if serial != f.serial || relPath != "a.jpg" {
				t.Errorf("ReadableBy(%d, %q, %q), want the kept copy", userID, serial, relPath)
			}
			return userID != stranger, nil
		},
	})
	return err
}

// waitFor polls until cond holds, for the delete's background cleanup.
func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
}

// TestMergeDuplicateCarriesRowsOntoTheKeptCopy deletes b.jpg into a.jpg: the
// favorite and album membership on b.jpg move to a.jpg for every account that
// can read it, an album holding both copies holds a.jpg once, the kept copy's
// rotation wins, and a stranger's rows go with b.jpg.
func TestMergeDuplicateCarriesRowsOntoTheKeptCopy(t *testing.T) {
	onBothEngines(t, func(t *testing.T, database *db.DatabaseSqlc) {
		ctx := context.Background()
		q := database.Queries
		f := newMergeFixture(t, "a.jpg", "b.jpg")
		owner := photoOwner(t, q, "founder")
		other := photoOwner(t, q, "other")
		stranger := photoOwner(t, q, "stranger")

		favorite(t, q, owner, f.serial, "b.jpg")
		favorite(t, q, other, f.serial, "b.jpg")
		favorite(t, q, stranger, f.serial, "b.jpg")
		trips, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: owner})
		if err != nil {
			t.Fatal(err)
		}
		both, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Both", UserID: owner})
		if err != nil {
			t.Fatal(err)
		}
		private, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Private", UserID: stranger})
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range []db.AddPhotoToAlbumParams{
			{AlbumID: trips.ID, DeviceSerial: f.serial, RelPath: "b.jpg"},
			{AlbumID: both.ID, DeviceSerial: f.serial, RelPath: "a.jpg"},
			{AlbumID: both.ID, DeviceSerial: f.serial, RelPath: "b.jpg"},
			{AlbumID: private.ID, DeviceSerial: f.serial, RelPath: "b.jpg"},
		} {
			if _, err := q.AddPhotoToAlbum(ctx, item); err != nil {
				t.Fatal(err)
			}
		}
		if err := q.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{DeviceSerial: f.serial, RelPath: "b.jpg", RotationQuarters: 1}); err != nil {
			t.Fatal(err)
		}

		if err := f.merge(t, database, stranger); err != nil {
			t.Fatalf("MergeDuplicate: %v", err)
		}

		if _, err := os.Stat(filepath.Join(f.filesDir, "b.jpg")); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("b.jpg is still in place (stat err %v), want it in the trash", err)
		}
		kept := []string{f.serial + "|a.jpg"}
		waitFor(t, func() bool { return len(favoriteKeys(t, q, stranger)) == 0 })
		for _, id := range []int64{owner, other} {
			if got := favoriteKeys(t, q, id); !reflect.DeepEqual(got, kept) {
				t.Errorf("favorites of %d = %v, want %v", id, got, kept)
			}
		}
		if got := favoriteKeys(t, q, stranger); len(got) != 0 {
			t.Errorf("stranger's favorites = %v, want none: they cannot read a.jpg", got)
		}
		for _, album := range []db.PhotoAlbum{trips, both} {
			if got := albumKeys(t, q, album.ID); !reflect.DeepEqual(got, kept) {
				t.Errorf("album %q = %v, want %v", album.Name, got, kept)
			}
		}
		if got := albumKeys(t, q, private.ID); len(got) != 0 {
			t.Errorf("stranger's album = %v, want empty", got)
		}
		if got := mergeRotationOf(t, q, f.serial, "a.jpg"); got != 1 {
			t.Errorf("a.jpg rotation = %d, want b.jpg's 1, since a.jpg had none", got)
		}
	})
}

// TestMergeDuplicateCarriesPhotoTags deletes b.jpg into a.jpg: tags of
// accounts that can read a.jpg move onto it, a tag already on both copies stays
// on a.jpg once, and a stranger's tag goes with b.jpg. None of the accounts
// have favorites or albums on b.jpg, so tag ownership alone drives access
// checks.
func TestMergeDuplicateCarriesPhotoTags(t *testing.T) {
	onBothEngines(t, func(t *testing.T, database *db.DatabaseSqlc) {
		ctx := context.Background()
		q := database.Queries
		f := newMergeFixture(t, "a.jpg", "b.jpg")
		owner := photoOwner(t, q, "founder")
		other := photoOwner(t, q, "other")
		stranger := photoOwner(t, q, "stranger")

		tagPhotos(t, q, owner, "garden", f.serial, "b.jpg")
		tagPhotos(t, q, owner, "both", f.serial, "a.jpg", "b.jpg")
		tagPhotos(t, q, other, "trip", f.serial, "b.jpg")
		tagPhotos(t, q, stranger, "private", f.serial, "b.jpg")

		if err := f.merge(t, database, stranger); err != nil {
			t.Fatalf("MergeDuplicate: %v", err)
		}

		kept := f.serial + "|a.jpg"
		waitFor(t, func() bool { return len(taggedKeys(t, q, stranger)) == 0 })

		if got, want := taggedKeys(t, q, owner), []string{kept, kept}; !reflect.DeepEqual(got, want) {
			t.Errorf("owner's tagged photos = %v, want %v", got, want)
		}
		if got, want := taggedKeys(t, q, other), []string{kept}; !reflect.DeepEqual(got, want) {
			t.Errorf("other's tagged photos = %v, want %v", got, want)
		}
		if got := taggedKeys(t, q, stranger); len(got) != 0 {
			t.Errorf("stranger's tagged photos = %v, want none: they cannot read a.jpg", got)
		}

		onKept, err := q.ListPhotoTagsOnPhoto(ctx, db.ListPhotoTagsOnPhotoParams{DeviceSerial: f.serial, RelPath: "a.jpg"})
		if err != nil {
			t.Fatalf("ListPhotoTagsOnPhoto(a.jpg): %v", err)
		}
		gotNames := make([]string, len(onKept))
		for i, tag := range onKept {
			gotNames[i] = tag.Name
		}
		if want := []string{"both", "garden", "trip"}; !reflect.DeepEqual(gotNames, want) {
			t.Errorf("tags on a.jpg = %v, want %v", gotNames, want)
		}

		onDeleted, err := q.ListPhotoTagsOnPhoto(ctx, db.ListPhotoTagsOnPhotoParams{DeviceSerial: f.serial, RelPath: "b.jpg"})
		if err != nil {
			t.Fatalf("ListPhotoTagsOnPhoto(b.jpg): %v", err)
		}
		if len(onDeleted) != 0 {
			t.Errorf("tags left on b.jpg = %+v, want none", onDeleted)
		}
	})
}

// TestMergeDuplicateKeepsTheKeptRotation leaves a.jpg's own rotation in
// place when b.jpg had another.
func TestMergeDuplicateKeepsTheKeptRotation(t *testing.T) {
	onBothEngines(t, func(t *testing.T, database *db.DatabaseSqlc) {
		ctx := context.Background()
		q := database.Queries
		f := newMergeFixture(t, "a.jpg", "b.jpg")
		for path, quarters := range map[string]int64{"a.jpg": 3, "b.jpg": 1} {
			if err := q.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{DeviceSerial: f.serial, RelPath: path, RotationQuarters: quarters}); err != nil {
				t.Fatal(err)
			}
		}
		if err := f.merge(t, database, 0); err != nil {
			t.Fatalf("MergeDuplicate: %v", err)
		}
		if got := mergeRotationOf(t, q, f.serial, "a.jpg"); got != 3 {
			t.Errorf("a.jpg rotation = %d, want its own 3", got)
		}
	})
}

// TestMergeDuplicateCarriesLocationEdit gives a.jpg b.jpg's location
// edit when it has none of its own, and keeps a.jpg's own when it does
// (#4175).
func TestMergeDuplicateCarriesLocationEdit(t *testing.T) {
	for name, tc := range map[string]struct {
		keptRemoved *bool
		want        string
	}{
		"kept has none": {nil, "48.5,2.25"},
		"kept has one":  {ptr(true), "removed"},
	} {
		t.Run(name, func(t *testing.T) {
			onBothEngines(t, func(t *testing.T, database *db.DatabaseSqlc) {
				q := database.Queries
				f := newMergeFixture(t, "a.jpg", "b.jpg")
				relocate(t, q, f.serial, "b.jpg", false)
				if tc.keptRemoved != nil {
					relocate(t, q, f.serial, "a.jpg", *tc.keptRemoved)
				}
				if err := f.merge(t, database, 0); err != nil {
					t.Fatalf("MergeDuplicate: %v", err)
				}
				if got := locationOf(t, q, f.serial, "a.jpg"); got != tc.want {
					t.Errorf("a.jpg location = %q, want %q", got, tc.want)
				}
			})
		})
	}
}

// TestMergeDuplicateFailureLeavesTheRows fails the trash, b.jpg's drive being
// unplugged, and finds the rows on b.jpg as they were and none carried.
func TestMergeDuplicateFailureLeavesTheRows(t *testing.T) {
	onBothEngines(t, func(t *testing.T, database *db.DatabaseSqlc) {
		const gone = "USB-UNPLUGGED"
		ctx := context.Background()
		q := database.Queries
		f := newMergeFixture(t, "a.jpg")
		owner := photoOwner(t, q, "founder")
		favorite(t, q, owner, gone, "b.jpg")
		trips, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: owner})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: trips.ID, DeviceSerial: gone, RelPath: "b.jpg"}); err != nil {
			t.Fatal(err)
		}
		if err := q.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{DeviceSerial: gone, RelPath: "b.jpg", RotationQuarters: 2}); err != nil {
			t.Fatal(err)
		}
		tagPhotos(t, q, owner, "garden", gone, "b.jpg")

		err = f.mergeFrom(t, database, 0, gone)
		var notFound *MergeNotFoundError
		if !errors.As(err, &notFound) {
			t.Fatalf("MergeDuplicate from an unplugged drive = %v, want a MergeNotFoundError", err)
		}

		left := []string{gone + "|b.jpg"}
		if got := favoriteKeys(t, q, owner); !reflect.DeepEqual(got, left) {
			t.Errorf("favorites = %v, want %v", got, left)
		}
		if got := albumKeys(t, q, trips.ID); !reflect.DeepEqual(got, left) {
			t.Errorf("album = %v, want %v", got, left)
		}
		if got := taggedKeys(t, q, owner); !reflect.DeepEqual(got, left) {
			t.Errorf("tagged photos = %v, want %v", got, left)
		}
		if got := mergeRotationOf(t, q, f.serial, "a.jpg"); got != 0 {
			t.Errorf("a.jpg rotation = %d, want none carried", got)
		}
		if got := mergeRotationOf(t, q, gone, "b.jpg"); got != 2 {
			t.Errorf("b.jpg rotation = %d, want 2 left in place", got)
		}
	})
}

// TestMergeDuplicateRefusesMergingACopyIntoItself refuses a.jpg into a.jpg,
// which would trash the only copy.
func TestMergeDuplicateRefusesMergingACopyIntoItself(t *testing.T) {
	err := MergeDuplicate(MergeDuplicateParams{
		Ctx: context.Background(), Database: dbtest.NewDB(t),
		KeepPath: "a.jpg", DeletePath: "/a.jpg",
	})
	var invalid *MergeInvalidRequestError
	if !errors.As(err, &invalid) {
		t.Fatalf("MergeDuplicate(a.jpg into itself) = %v, want an MergeInvalidRequestError", err)
	}
}

// TestMergeDuplicateRefusesWhenTheKeptCopyIsGone leaves b.jpg alone when a.jpg
// went away meanwhile: trashing b.jpg would lose the last copy.
func TestMergeDuplicateRefusesWhenTheKeptCopyIsGone(t *testing.T) {
	f := newMergeFixture(t, "b.jpg")
	err := f.merge(t, dbtest.NewDB(t), 0)
	var notFound *MergeNotFoundError
	if !errors.As(err, &notFound) {
		t.Fatalf("MergeDuplicate into a missing copy = %v, want a MergeNotFoundError", err)
	}
	if _, err := os.Stat(filepath.Join(f.filesDir, "b.jpg")); err != nil {
		t.Errorf("b.jpg = %v, want it left in place", err)
	}
}

type mergeUSBDetector struct {
	mountPoint string
	serial     string
}

type mergeSerialUSB struct {
	storageutil.UsbDevice
	serial string
}

func (u *mergeSerialUSB) GetSerial() string { return u.serial }

func (d *mergeUSBDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "usb", MountPoint: d.mountPoint, IsInternal: false, UsbInfo: &mergeSerialUSB{serial: d.serial}}}, nil
}

func usbRegistry(t *testing.T, mountPoint, serial string) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{
		Registry: registry,
		Storage:  storageutil.NewStorageService(&mergeUSBDetector{mountPoint: mountPoint, serial: serial}),
	}); err != nil {
		t.Fatal(err)
	}
	return registry
}

func mergeRotationOf(t *testing.T, q db.Querier, serial, relPath string) int64 {
	t.Helper()
	quarters, err := q.GetPhotoRotation(context.Background(), db.GetPhotoRotationParams{DeviceSerial: serial, RelPath: relPath})
	if err != nil {
		return 0
	}
	return quarters
}

func photoOwner(t *testing.T, q db.Querier, username string) int64 {
	t.Helper()
	user, err := q.CreateUser(context.Background(), db.CreateUserParams{Username: username, PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatalf("CreateUser(%q): %v", username, err)
	}
	return user.ID
}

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

// ptr returns a pointer to v.
func ptr[T any](v T) *T { return &v }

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
