// cspell:ignore phototagutil

package autoaddutil_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/autoaddutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// internalDevice is the internal drive at "/".
type internalDevice struct{}

func (internalDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// fixture is an internal drive, a member who may read shared/, and an
// ordinary album of theirs.
type fixture struct {
	mem      *vfstest.MemVFS
	database *db.DatabaseSqlc
	fill     autoaddutil.FillParams
	owner    int64
	album    db.PhotoAlbum
}

func newFixture(t *testing.T, paths ...string) fixture {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "member", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: user.ID, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	created, err := albumutil.CreateAlbum(ctx, albumutil.CreateAlbumParams{Queries: database.Queries, UserID: user.ID, Name: "Garden"})
	if err != nil {
		t.Fatal(err)
	}
	f := fixture{
		mem:      mem,
		database: database,
		fill: autoaddutil.FillParams{
			Ctx: ctx, Database: database, Storage: storageutil.NewStorageService(internalDevice{}), Registry: registry,
		},
		owner: user.ID,
		album: created.Album,
	}
	f.write(t, paths...)
	return f
}

func (f fixture) write(t *testing.T, paths ...string) {
	t.Helper()
	for _, p := range paths {
		if err := f.mem.Write(context.Background(), p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
}

func (f fixture) set(t *testing.T, rule *autoaddutil.Rule, paused bool) {
	t.Helper()
	if _, err := autoaddutil.Set(autoaddutil.SetParams{
		Ctx: context.Background(), Queries: f.database.Queries, UserID: f.owner, AlbumID: f.album.ID, Rule: rule, Paused: paused,
	}); err != nil {
		t.Fatal(err)
	}
}

func (f fixture) runFill(t *testing.T) int {
	t.Helper()
	result, err := autoaddutil.Fill(f.fill)
	if err != nil {
		t.Fatal(err)
	}
	return result.Added
}

// items is the album's items as "path" or "path (auto)".
func (f fixture) items(t *testing.T) []string {
	t.Helper()
	rows, err := f.database.Queries.ListAlbumItems(context.Background(), f.album.ID)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, row := range rows {
		item := row.RelPath
		if row.AutoAdded {
			item += " (auto)"
		}
		out = append(out, item)
	}
	slices.Sort(out)
	return out
}

// TestFill adds what the rule matches and the owner may open and keeps in
// their library, once, marked as the rule's; a removed photo stays out and a
// hand-picked one keeps its mark.
func TestFill(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, "shared/garden/a.jpg", "shared/garden/b.jpg", "shared/garden/hidden.jpg",
		"shared/kitchen/c.jpg", "garden/unreadable.jpg")
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: f.database.Queries, UserID: f.owner, State: visibilityutil.StateArchived, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "shared/garden/hidden.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: f.album.ID, RelPath: "shared/garden/b.jpg"}); err != nil {
		t.Fatal(err)
	}
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "/shared/garden/"}}}, false)

	if added := f.runFill(t); added != 1 {
		t.Errorf("Fill added %d, want 1", added)
	}
	want := []string{"shared/garden/a.jpg (auto)", "shared/garden/b.jpg"}
	if got := f.items(t); !slices.Equal(got, want) {
		t.Fatalf("items = %v, want %v", got, want)
	}
	if added := f.runFill(t); added != 0 {
		t.Errorf("a second Fill added %d, want 0", added)
	}

	// Taking a photo out keeps it out.
	if err := collectionutil.Exclude(collectionutil.ExclusionParams{Ctx: ctx, Queries: f.database.Queries, AlbumID: f.album.ID, RelPath: "shared/garden/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	if err := f.database.Queries.RemovePhotoFromAlbum(ctx, db.RemovePhotoFromAlbumParams{AlbumID: f.album.ID, RelPath: "shared/garden/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	f.write(t, "shared/garden/new.jpg")
	f.runFill(t)
	want = []string{"shared/garden/b.jpg", "shared/garden/new.jpg (auto)"}
	if got := f.items(t); !slices.Equal(got, want) {
		t.Fatalf("after a removal and a new photo, items = %v, want %v", got, want)
	}

	// A paused rule adds nothing; a removed one keeps what it added.
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared"}}}, true)
	if added := f.runFill(t); added != 0 {
		t.Errorf("a paused rule added %d", added)
	}
	f.set(t, nil, false)
	if added := f.runFill(t); added != 0 {
		t.Errorf("a removed rule added %d", added)
	}
	if got := f.items(t); !slices.Equal(got, want) {
		t.Errorf("after removing the rule, items = %v, want %v", got, want)
	}
}

// TestFill_Dates goes by the day a photo arrived when its capture date is
// not known.
func TestFill_Dates(t *testing.T) {
	f := newFixture(t, "shared/a.jpg")
	tomorrow := time.Now().UTC().AddDate(0, 0, 1).Format(collectionutil.DateLayout)
	f.set(t, &autoaddutil.Rule{From: tomorrow}, false)
	if added := f.runFill(t); added != 0 {
		t.Fatalf("a rule starting tomorrow added %d", added)
	}
	f.set(t, &autoaddutil.Rule{From: "2020-01-01"}, false)
	if added := f.runFill(t); added != 1 {
		t.Errorf("a rule that started in 2020 added %d, want 1", added)
	}
}

// TestSet refuses what an album cannot carry.
func TestSet(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t)
	set := func(albumID, userID int64, rule autoaddutil.Rule) error {
		_, err := autoaddutil.Set(autoaddutil.SetParams{Ctx: ctx, Queries: f.database.Queries, UserID: userID, AlbumID: albumID, Rule: &rule})
		return err
	}
	manyTags := make([]string, collectionutil.MaxRuleValues+1)
	for i := range manyTags {
		manyTags[i] = fmt.Sprintf("tag %d", i)
	}
	for name, rule := range map[string]autoaddutil.Rule{
		"empty":            {},
		"not a day":        {From: "yesterday"},
		"backwards":        {From: "2024-02-01", To: "2024-01-01"},
		"blank after trim": {From: "  "},
		"blank tag":        {Tags: []string{"  "}},
		"control in a tag": {Tags: []string{"a\tb"}},
		"too many tags":    {Tags: manyTags},
	} {
		if err := set(f.album.ID, f.owner, rule); !errors.Is(err, autoaddutil.ErrInvalidRule) {
			t.Errorf("%s: Set = %v, want ErrInvalidRule", name, err)
		}
	}
	valid := autoaddutil.Rule{From: "2024-01-01", To: "2024-01-01"}
	if err := set(f.album.ID, f.owner+1, valid); !errors.Is(err, autoaddutil.ErrNotAlbum) {
		t.Errorf("another account's album: Set = %v, want ErrNotAlbum", err)
	}
	collection, err := collectionutil.Create(collectionutil.CreateParams{Ctx: ctx, Queries: f.database.Queries, UserID: f.owner, Preset: collectionutil.PresetScreenshots})
	if err != nil {
		t.Fatal(err)
	}
	if err := set(collection.Album.ID, f.owner, valid); !errors.Is(err, autoaddutil.ErrNotAlbum) {
		t.Errorf("a collection: Set = %v, want ErrNotAlbum", err)
	}
	if err := set(f.album.ID, f.owner, valid); err != nil {
		t.Errorf("a one-day range: Set = %v", err)
	}
	result, err := autoaddutil.Set(autoaddutil.SetParams{
		Ctx: ctx, Queries: f.database.Queries, UserID: f.owner, AlbumID: f.album.ID,
		Rule: &autoaddutil.Rule{Tags: []string{" Garden ", "garden", "Summer"}},
	})
	if err != nil {
		t.Fatalf("a rule of tags alone: Set = %v", err)
	}
	rule, err := autoaddutil.Decode(result.Album.AutoAdd)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"Garden", "Summer"}; !slices.Equal(rule.Tags, want) {
		t.Errorf("stored tags = %v, want %v", rule.Tags, want)
	}
}

// tag puts userID's tag name on each photo on the internal drive.
func (f fixture) tag(t *testing.T, userID int64, name string, paths ...string) {
	t.Helper()
	ctx := context.Background()
	tag, err := f.database.Queries.GetPhotoTagByKey(ctx, db.GetPhotoTagByKeyParams{UserID: userID, NameKey: strings.ToLower(name)})
	if errors.Is(err, sql.ErrNoRows) {
		tag, err = f.database.Queries.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: strings.ToLower(name)})
	}
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range paths {
		if err := f.database.Queries.AddPhotoTagItem(ctx, db.AddPhotoTagItemParams{TagID: tag.ID, RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}
}

// TestFill_Tags adds the photos the owner tagged with any of the rule's tags
// that the owner can open and keeps in their library, never by another
// account's tag, and keeps a photo whose tag is taken off.
func TestFill_Tags(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, "shared/a.jpg", "shared/b.jpg", "shared/c.jpg", "shared/hidden.jpg",
		"shared/theirs.jpg", "garden/unreadable.jpg")
	other, err := f.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "other", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	f.tag(t, f.owner, "Garden", "shared/a.jpg", "shared/hidden.jpg", "garden/unreadable.jpg")
	f.tag(t, f.owner, "Summer", "shared/b.jpg")
	f.tag(t, other.ID, "Garden", "shared/theirs.jpg")
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: f.database.Queries, UserID: f.owner, State: visibilityutil.StateArchived, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "shared/hidden.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}
	f.set(t, &autoaddutil.Rule{Tags: []string{"garden", "SUMMER", "Winter"}}, false)

	if added := f.runFill(t); added != 2 {
		t.Errorf("Fill added %d, want 2", added)
	}
	want := []string{"shared/a.jpg (auto)", "shared/b.jpg (auto)"}
	if got := f.items(t); !slices.Equal(got, want) {
		t.Fatalf("items = %v, want %v", got, want)
	}

	// Taking the tag off keeps the photo in the album.
	tag, err := f.database.Queries.GetPhotoTagByKey(ctx, db.GetPhotoTagByKeyParams{UserID: f.owner, NameKey: "summer"})
	if err != nil {
		t.Fatal(err)
	}
	if err := f.database.Queries.RemovePhotoTagItem(ctx, db.RemovePhotoTagItemParams{TagID: tag.ID, RelPath: "shared/b.jpg"}); err != nil {
		t.Fatal(err)
	}
	if added := f.runFill(t); added != 0 {
		t.Errorf("a Fill after taking the tag off added %d, want 0", added)
	}
	if got := f.items(t); !slices.Equal(got, want) {
		t.Errorf("after taking the tag off, items = %v, want %v", got, want)
	}

	// Tags and a folder together must both match.
	f.tag(t, f.owner, "Garden", "shared/c.jpg")
	f.set(t, &autoaddutil.Rule{Tags: []string{"Garden"}, Folders: []photoutil.FolderRule{{Path: "garden"}}}, false)
	if added := f.runFill(t); added != 0 {
		t.Errorf("a rule of tags and a folder the owner cannot open added %d, want 0", added)
	}
}

// TestFill_EmptyStoredRule fails closed when an album's stored auto_add JSON
// carries no date, folder or tag, rather than matching the whole library.
func TestFill_EmptyStoredRule(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, "shared/a.jpg", "shared/b.jpg")
	if _, err := f.database.Queries.SetAlbumAutoAdd(ctx, db.SetAlbumAutoAddParams{
		AutoAdd: sql.NullString{String: "{}", Valid: true},
		ID:      f.album.ID,
		UserID:  f.owner,
	}); err != nil {
		t.Fatal(err)
	}
	if added := f.runFill(t); added != 0 {
		t.Errorf("Fill with empty stored rule added %d, want 0", added)
	}
	if got := f.items(t); len(got) != 0 {
		t.Errorf("items = %v, want empty", got)
	}
}

// TestWatch_Tags fills an album when the owner tags a photo.
func TestWatch_Tags(t *testing.T) {
	f := newFixture(t, "shared/a.jpg")
	f.set(t, &autoaddutil.Rule{Tags: []string{"Garden"}}, false)
	ctx, cancel := context.WithCancel(context.Background())
	bus := eventbus.New()
	fill := f.fill
	fill.Ctx = ctx
	done := make(chan struct{})
	go func() {
		autoaddutil.Watch(autoaddutil.WatchParams{Bus: bus, Fill: fill, Delay: 10 * time.Millisecond})
		close(done)
	}()
	defer func() { cancel(); <-done }()

	time.Sleep(50 * time.Millisecond)
	f.tag(t, f.owner, "Garden", "shared/a.jpg")
	bus.Publish(eventbus.Event{Kind: eventbus.EventPhotoTagsChanged, Data: eventbus.PhotoTagsChanged{UserID: f.owner}})
	deadline := time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), []string{"shared/a.jpg (auto)"}) {
		if time.Now().After(deadline) {
			t.Fatalf("items = %v after tagging, want shared/a.jpg", f.items(t))
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// TestWatch fills an album after an upload.
func TestWatch(t *testing.T) {
	f := newFixture(t)
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared"}}}, false)
	ctx, cancel := context.WithCancel(context.Background())
	bus := eventbus.New()
	fill := f.fill
	fill.Ctx = ctx
	done := make(chan struct{})
	go func() {
		autoaddutil.Watch(autoaddutil.WatchParams{Bus: bus, Fill: fill, Delay: 10 * time.Millisecond})
		close(done)
	}()
	defer func() { cancel(); <-done }()

	time.Sleep(50 * time.Millisecond)
	f.write(t, "shared/a.jpg")
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	deadline := time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), []string{"shared/a.jpg (auto)"}) {
		if time.Now().After(deadline) {
			t.Fatalf("items = %v after an upload, want shared/a.jpg", f.items(t))
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// exifJPEG returns a small JPEG carrying an EXIF DateTimeOriginal written as
// "2006:01:02 15:04:05".
func exifJPEG(t *testing.T, taken string) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 2, 2))
	img.Set(0, 0, color.RGBA{R: 120, G: 80, B: 40, A: 255})
	var plain bytes.Buffer
	if err := jpeg.Encode(&plain, img, nil); err != nil {
		t.Fatal(err)
	}
	const ifd0, exifIFD, dateOffset = 8, 8 + 18, 8 + 18 + 18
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
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	segment = append(segment, payload...)
	raw := plain.Bytes()
	return append(append(append([]byte{}, raw[:2]...), segment...), raw[2:]...)
}

func (f fixture) writeBytes(t *testing.T, relPath string, data []byte) {
	t.Helper()
	if err := f.mem.Write(context.Background(), relPath, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

// TestFill_DatesReadsAllUnreadPhotos checks that a date rule reads EXIF beyond
// the per-list cap of 200 photos so unread older photos are never falsely
// matched by their modification time.
func TestFill_DatesReadsAllUnreadPhotos(t *testing.T) {
	f := newFixture(t)
	jpg := exifJPEG(t, "2020:06:15 12:00:00")
	const total = 205
	for i := range total {
		f.writeBytes(t, fmt.Sprintf("shared/p%03d.jpg", i), jpg)
	}

	// All 205 photos were taken in 2020 even though their file mtime is today.
	f.set(t, &autoaddutil.Rule{From: "2025-01-01"}, false)
	if added := f.runFill(t); added != 0 {
		t.Fatalf("rule starting 2025-01-01 added %d of %d 2020 photos, want 0", added, total)
	}

	f.set(t, &autoaddutil.Rule{From: "2020-06-01", To: "2020-06-30"}, false)
	if added := f.runFill(t); added != total {
		t.Fatalf("rule matching June 2020 added %d, want %d", added, total)
	}
}

// TestFill_FolderOnlySkipsExif checks that a folder-only rule reads no EXIF
// headers, and a folder+date rule only reads EXIF for photos inside its folders.
func TestFill_FolderOnlySkipsExif(t *testing.T) {
	f := newFixture(t)
	jpg := exifJPEG(t, "2020:06:15 12:00:00")
	f.writeBytes(t, "shared/garden/a.jpg", jpg)
	f.writeBytes(t, "shared/other/b.jpg", jpg)

	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared/garden"}}}, false)
	if added := f.runFill(t); added != 1 {
		t.Fatalf("folder-only Fill added %d, want 1", added)
	}
	states, err := f.database.Queries.ListPhotoHashStates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(states) != 0 {
		t.Fatalf("folder-only Fill read EXIF for %d photos, want 0", len(states))
	}

	// Adding a date range scopes EXIF reads to shared/garden only.
	f.set(t, &autoaddutil.Rule{
		From:    "2020-06-01",
		To:      "2020-06-30",
		Folders: []photoutil.FolderRule{{Path: "shared/garden"}},
	}, false)
	f.runFill(t)
	states, err = f.database.Queries.ListPhotoHashStates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(states) != 1 || states[0].RelPath != "shared/garden/a.jpg" {
		t.Fatalf("date+folder Fill read EXIF for %+v, want only shared/garden/a.jpg", states)
	}
}

// TestSet_RemoveClearsExclusions verifies that removing an auto-add rule drops
// its exclusions so a new rule later can match previously excluded photos.
func TestSet_RemoveClearsExclusions(t *testing.T) {
	ctx := context.Background()
	f := newFixture(t, "shared/garden/a.jpg")
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared/garden"}}}, false)
	if added := f.runFill(t); added != 1 {
		t.Fatalf("initial Fill added %d, want 1", added)
	}
	if err := collectionutil.Exclude(collectionutil.ExclusionParams{
		Ctx: ctx, Queries: f.database.Queries, AlbumID: f.album.ID, RelPath: "shared/garden/a.jpg",
	}); err != nil {
		t.Fatal(err)
	}
	if err := f.database.Queries.RemovePhotoFromAlbum(ctx, db.RemovePhotoFromAlbumParams{
		AlbumID: f.album.ID, RelPath: "shared/garden/a.jpg",
	}); err != nil {
		t.Fatal(err)
	}

	// Remove the rule: exclusions must be cleared.
	f.set(t, nil, false)
	exclusions, err := f.database.Queries.ListAlbumExclusions(ctx, f.album.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(exclusions) != 0 {
		t.Fatalf("exclusions after removing rule = %+v, want empty", exclusions)
	}

	// Setting a new rule matches a.jpg again.
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared/garden"}}}, false)
	if added := f.runFill(t); added != 1 {
		t.Fatalf("Fill after new rule added %d, want 1", added)
	}
}

// TestWatch_OnDevicesChanged verifies that a device change (such as plugging in
// a USB drive) triggers a fill without needing a file event on the bus.
func TestWatch_OnDevicesChanged(t *testing.T) {
	f := newFixture(t, "shared/initial.jpg")
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared"}}}, false)
	ctx, cancel := context.WithCancel(context.Background())
	bus := eventbus.New()
	fill := f.fill
	fill.Ctx = ctx
	done := make(chan struct{})
	go func() {
		autoaddutil.Watch(autoaddutil.WatchParams{Bus: bus, Fill: fill, Delay: 10 * time.Millisecond})
		close(done)
	}()
	defer func() { cancel(); <-done }()

	// Wait for the startup fill.
	deadline := time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), []string{"shared/initial.jpg (auto)"}) {
		if time.Now().After(deadline) {
			t.Fatalf("startup items = %v, want shared/initial.jpg (auto)", f.items(t))
		}
		time.Sleep(10 * time.Millisecond)
	}

	// Write a photo without publishing on the event bus, then signal a device change.
	f.write(t, "shared/from-drive.jpg")
	f.fill.Storage.InvalidateDeviceCache()

	want := []string{"shared/from-drive.jpg (auto)", "shared/initial.jpg (auto)"}
	deadline = time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), want) {
		if time.Now().After(deadline) {
			t.Fatalf("items after OnDevicesChanged = %v, want %v", f.items(t), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// TestWatch_DebouncesPendingEvent checks that an event arriving while a timer
// is already pending resets the debounce window instead of being dropped, so a
// late upload whose file index update lags slightly is still picked up.
func TestWatch_DebouncesPendingEvent(t *testing.T) {
	f := newFixture(t, "shared/seed.jpg")
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared"}}}, false)
	ctx, cancel := context.WithCancel(context.Background())
	bus := eventbus.New()
	fill := f.fill
	fill.Ctx = ctx
	done := make(chan struct{})
	go func() {
		autoaddutil.Watch(autoaddutil.WatchParams{Bus: bus, Fill: fill, Delay: 80 * time.Millisecond})
		close(done)
	}()
	defer func() { cancel(); <-done }()

	deadline := time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), []string{"shared/seed.jpg (auto)"}) {
		if time.Now().After(deadline) {
			t.Fatalf("startup items = %v, want shared/seed.jpg (auto)", f.items(t))
		}
		time.Sleep(10 * time.Millisecond)
	}

	// Trigger the first window, then send a second event halfway through.
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	time.Sleep(40 * time.Millisecond)
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})

	// The file becomes visible past the original 80ms deadline (at ~95ms) but
	// before the debounced deadline (~120ms).
	time.Sleep(55 * time.Millisecond)
	f.write(t, "shared/late.jpg")

	want := []string{"shared/late.jpg (auto)", "shared/seed.jpg (auto)"}
	deadline = time.Now().Add(2 * time.Second)
	for !slices.Equal(f.items(t), want) {
		if time.Now().After(deadline) {
			t.Fatalf("items after late-window event = %v, want %v", f.items(t), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

type hookVFS struct {
	vfs.VFS
	mu        sync.Mutex
	pauseNext bool
	entered   chan struct{}
	release   chan struct{}
}

func (h *hookVFS) List(ctx context.Context, path string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	infos, err := h.VFS.List(ctx, path, filter)
	h.mu.Lock()
	pause := h.pauseNext
	if pause {
		h.pauseNext = false
	}
	h.mu.Unlock()
	if pause {
		close(h.entered)
		<-h.release
	}
	return infos, err
}

// TestWatch_EventDuringFill checks that an event arriving while Fill is running
// triggers a follow-up fill pass.
func TestWatch_EventDuringFill(t *testing.T) {
	f := newFixture(t, "shared/seed.jpg")
	hook := &hookVFS{
		VFS:     f.mem,
		entered: make(chan struct{}),
		release: make(chan struct{}),
	}
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, hook); err != nil {
		t.Fatal(err)
	}
	f.fill.Registry = reg
	f.set(t, &autoaddutil.Rule{Folders: []photoutil.FolderRule{{Path: "shared"}}}, false)

	ctx, cancel := context.WithCancel(context.Background())
	bus := eventbus.New()
	fill := f.fill
	fill.Ctx = ctx
	done := make(chan struct{})
	go func() {
		autoaddutil.Watch(autoaddutil.WatchParams{Bus: bus, Fill: fill, Delay: 10 * time.Millisecond})
		close(done)
	}()
	defer func() { cancel(); <-done }()

	deadline := time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), []string{"shared/seed.jpg (auto)"}) {
		if time.Now().After(deadline) {
			t.Fatalf("startup items = %v", f.items(t))
		}
		time.Sleep(10 * time.Millisecond)
	}

	// Arm the hook so the next Fill pauses right after reading the old listing.
	hook.mu.Lock()
	hook.pauseNext = true
	hook.mu.Unlock()

	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	<-hook.entered

	// While Fill is mid-flight, a new photo arrives and publishes an upload event.
	f.write(t, "shared/during.jpg")
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	close(hook.release)

	want := []string{"shared/during.jpg (auto)", "shared/seed.jpg (auto)"}
	deadline = time.Now().Add(5 * time.Second)
	for !slices.Equal(f.items(t), want) {
		if time.Now().After(deadline) {
			t.Fatalf("items after event during fill = %v, want %v", f.items(t), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}
