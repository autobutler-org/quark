package fileutil

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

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

// TestMoveFileCarriesPhotoTags renames a tagged file and moves a tagged
// folder, with a destination that already carries the tag and a sibling
// folder sharing the moved folder's prefix. Another account's tags follow
// too, since a move is keyed by path.
func TestMoveFileCarriesPhotoTags(t *testing.T) {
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
	owner, other := photoOwner(t, q, "founder"), photoOwner(t, q, "other")
	// 2024/trip/b.jpg is a stale row at a destination: it must not block the move.
	tagPhotos(t, q, owner, "garden", "", "a.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg", "2024/trip/b.jpg")
	tagPhotos(t, q, other, "garden", "", "trip/sub/c.jpg")

	for _, m := range [][2]string{{"a.jpg", "renamed.jpg"}, {"/trip", "2024/trip"}} {
		if _, err := MoveFile(MoveFileParams{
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
}

// TestDeleteFilesDropsPhotoTags deletes a tagged file and a tagged folder:
// their tag rows go, while the tag itself, a prefix-sharing sibling and the
// same path on another device stay.
func TestDeleteFilesDropsPhotoTags(t *testing.T) {
	const serial = "USB-992"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	paths := []string{"gone.jpg", "trip/b.jpg", "trips/d.jpg"}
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
	owner := photoOwner(t, q, "founder")
	tagPhotos(t, q, owner, "garden", serial, paths...)
	tagPhotos(t, q, owner, "school", "", "gone.jpg")

	if _, err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	// The cleanup runs after the delete answers.
	want := []string{"USB-992|trips/d.jpg", "|gone.jpg"}
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(taggedKeys(t, q, owner), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := taggedKeys(t, q, owner); !reflect.DeepEqual(got, want) {
		t.Errorf("tagged photos = %v, want %v", got, want)
	}
	if tags, err := q.ListPhotoTags(context.Background(), owner); err != nil || len(tags) != 2 {
		t.Errorf("ListPhotoTags = %v, %v, want both tags kept", tags, err)
	}
}
