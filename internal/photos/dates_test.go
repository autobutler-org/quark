package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// offsetExifJPEG is photoJPEG with an EXIF segment holding DateTimeOriginal
// and OffsetTimeOriginal, as a phone writes them.
func offsetExifJPEG(t *testing.T, seed int, taken, offset string) []byte {
	t.Helper()
	// TIFF header; IFD0 holding only the pointer to the Exif IFD; the Exif IFD
	// holding DateTimeOriginal and OffsetTimeOriginal (both ASCII); then the
	// two strings.
	const ifd0, exifIFD = 8, 8 + 18
	const dateOffset = exifIFD + 2 + 2*12 + 4
	date := append([]byte(taken), 0)
	zone := append([]byte(offset), 0)
	tiff := new(bytes.Buffer)
	for _, v := range []any{
		[]byte("II"), uint16(42), uint32(ifd0),
		uint16(1), uint16(0x8769), uint16(4), uint32(1), uint32(exifIFD), uint32(0),
		uint16(2),
		uint16(0x9003), uint16(2), uint32(len(date)), uint32(dateOffset),
		uint16(0x9011), uint16(2), uint32(len(zone)), uint32(dateOffset + len(date)),
		uint32(0),
		date, zone,
	} {
		_ = binary.Write(tiff, binary.LittleEndian, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	segment = append(segment, payload...)
	plain := photoJPEG(t, seed)
	return append(append(append([]byte{}, plain[:2]...), segment...), plain[2:]...)
}

// dateLibrary is an internal drive holding files, its registry and a
// database, the way AdjustDates is called.
func dateLibrary(t *testing.T, files map[string][]byte) (vfs.Registry, vfs.VFS, *db.DatabaseSqlc) {
	t.Helper()
	registry := vfs.NewRegistry()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for p, content := range files {
		if err := fsys.Write(context.Background(), p, bytes.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	return registry, fsys, dbtest.NewDB(t)
}

// fileSum is the SHA-256 of a file in fsys.
func fileSum(t *testing.T, fsys vfs.VFS, p string) [32]byte {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		t.Fatal(err)
	}
	var sum [32]byte
	copy(sum[:], h.Sum(nil))
	return sum
}

// takenDate is the date TakenDates gives a photo on the internal drive.
func takenDate(t *testing.T, q db.Querier, p string) (time.Time, bool) {
	t.Helper()
	taken, err := photos.TakenDates(photos.TakenDatesParams{Ctx: context.Background(), Queries: q})
	if err != nil {
		t.Fatal(err)
	}
	at, ok := taken[photos.DuplicatePhoto{RelPath: p}]
	return at, ok
}

// TestAdjustDates_ShiftKeepsGapsAndRevertBringsBackTheCamera: shifting 200
// photos by an hour moves each by exactly an hour, the Taken sort follows,
// the files stay byte for byte the same, Undo puts every date back, and
// Revert to original shows the camera's date again (#4174).
func TestAdjustDates_ShiftKeepsGapsAndRevertBringsBackTheCamera(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	start := time.Date(2024, 5, 14, 13, 0, 0, 0, time.UTC)
	files := map[string][]byte{}
	var refs []photos.PhotoRef
	for i := range 200 {
		p := fmt.Sprintf("Trip/%03d.jpg", i)
		local := start.Add(time.Duration(i) * time.Minute).Format("2006:01:02 15:04:05")
		files[p] = offsetExifJPEG(t, i, local, "+00:00")
		refs = append(refs, photos.PhotoRef{RelPath: p})
	}
	registry, fsys, database := dateLibrary(t, files)
	before := map[string][32]byte{}
	for p := range files {
		before[p] = fileSum(t, fsys, p)
	}

	shifted, err := photos.AdjustDates(photos.AdjustDatesParams{
		Ctx: ctx, Database: database, Registry: registry,
		Action: photos.DateActionShift, Photos: refs, ShiftSeconds: 3600,
	})
	if err != nil {
		t.Fatal(err)
	}
	if shifted.Changed != 200 || len(shifted.Previous) != 200 || len(shifted.Skipped) != 0 {
		t.Fatalf("shift = %d changed, %d previous, %v skipped; want 200, 200, none",
			shifted.Changed, len(shifted.Previous), shifted.Skipped)
	}
	for i, photo := range refs {
		want := start.Add(time.Duration(i)*time.Minute + time.Hour)
		if at, ok := takenDate(t, database.Queries, photo.RelPath); !ok || !at.Equal(want) {
			t.Fatalf("%s after the shift = %v, want %v", photo.RelPath, at, want)
		}
	}
	for p, sum := range before {
		if fileSum(t, fsys, p) != sum {
			t.Fatalf("%s changed on disk", p)
		}
	}

	// Undo: the previous list, sent back, puts every photo as it was.
	undone, err := photos.AdjustDates(photos.AdjustDatesParams{
		Ctx: ctx, Database: database, Registry: registry,
		Action: photos.DateActionRestore, Previous: shifted.Previous,
	})
	if err != nil || undone.Changed != 200 {
		t.Fatalf("restore = %d changed, %v; want 200", undone.Changed, err)
	}
	if _, ok := takenDate(t, database.Queries, refs[0].RelPath); ok {
		t.Fatal("after Undo a correction is still stored")
	}

	// Shift again, then Revert to original.
	if _, err := photos.AdjustDates(photos.AdjustDatesParams{
		Ctx: ctx, Database: database, Registry: registry,
		Action: photos.DateActionShift, Photos: refs[:1], ShiftSeconds: -86400,
	}); err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		RelPath: refs[0].RelPath, TakenAt: sql.NullTime{Time: start, Valid: true}, TakenChecked: true,
	}); err != nil {
		t.Fatal(err)
	}
	if at, _ := takenDate(t, database.Queries, refs[0].RelPath); !at.Equal(start.Add(-24 * time.Hour)) {
		t.Fatalf("the correction does not win over the camera's date: %v", at)
	}
	reverted, err := photos.AdjustDates(photos.AdjustDatesParams{
		Ctx: ctx, Database: database, Registry: registry,
		Action: photos.DateActionRevert, Photos: refs[:2],
	})
	if err != nil || reverted.Changed != 1 {
		t.Fatalf("revert = %d changed, %v; want 1 (the other had no correction)", reverted.Changed, err)
	}
	if at, _ := takenDate(t, database.Queries, refs[0].RelPath); !at.Equal(start) {
		t.Fatalf("after revert = %v, want the camera's %v", at, start)
	}
}

// TestAdjustDates_SetZoneAndNoDate: set gives one date and keeps the chosen
// order a second apart; zone keeps the moment and changes the zone; a photo
// with no date is skipped by a shift.
func TestAdjustDates_SetZoneAndNoDate(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, _, database := dateLibrary(t, map[string][]byte{
		"a.jpg":     offsetExifJPEG(t, 1, "2024:05:14 14:02:00", "+02:00"),
		"scan1.jpg": photoJPEG(t, 2),
		"scan2.jpg": photoJPEG(t, 3),
	})
	adjust := func(params photos.AdjustDatesParams) photos.AdjustDatesResult {
		t.Helper()
		params.Ctx, params.Database, params.Registry = ctx, database, registry
		result, err := photos.AdjustDates(params)
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	scans := []photos.PhotoRef{{RelPath: "scan2.jpg"}, {RelPath: "scan1.jpg"}}

	shifted := adjust(photos.AdjustDatesParams{Action: photos.DateActionShift, Photos: scans, ShiftSeconds: 60})
	if shifted.Changed != 0 || len(shifted.Skipped) != 2 || shifted.Skipped[0].Reason != photos.SkipNoDate {
		t.Fatalf("shifting undated scans = %+v, want both skipped as no_date", shifted)
	}

	summer := time.Date(1994, 7, 1, 12, 0, 0, 0, time.FixedZone("", 2*3600))
	adjust(photos.AdjustDatesParams{Action: photos.DateActionSet, Photos: scans, TakenAt: summer})
	first, _ := takenDate(t, database.Queries, "scan2.jpg")
	second, _ := takenDate(t, database.Queries, "scan1.jpg")
	if !first.Equal(summer) || !second.Equal(summer.Add(time.Second)) {
		t.Fatalf("set = %v, %v; want %v and a second later", first, second, summer)
	}
	if got, err := photos.DateOverride(ctx, database.Queries, "", "scan1.jpg"); err != nil || *got.OffsetMinutes != 120 {
		t.Fatalf("set's zone = %+v, %v; want +120", got, err)
	}

	// The camera said 14:02 at +02:00, 12:02 UTC. Taken at UTC-5 instead,
	// the moment stays and the clock shown reads 07:02.
	adjust(photos.AdjustDatesParams{Action: photos.DateActionZone, Photos: []photos.PhotoRef{{RelPath: "a.jpg"}}, OffsetMinutes: -300})
	got, err := photos.DateOverride(ctx, database.Queries, "", "a.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if want := "2024-05-14T07:02:00-05:00"; photos.FormatPhotoDate(*got) != want {
		t.Fatalf("zone = %s, want %s", photos.FormatPhotoDate(*got), want)
	}
}

// TestAdjustDates_RejectsBadRequests: what can never succeed is
// ErrInvalidDateRequest and changes nothing.
func TestAdjustDates_RejectsBadRequests(t *testing.T) {
	t.Parallel()
	registry, _, database := dateLibrary(t, map[string][]byte{"a.jpg": photoJPEG(t, 1)})
	one := []photos.PhotoRef{{RelPath: "a.jpg"}}
	tooMany := make([]photos.PhotoRef, photos.MaxDatePhotos+1)
	for i := range tooMany {
		tooMany[i] = photos.PhotoRef{RelPath: fmt.Sprintf("%d.jpg", i)}
	}
	for name, params := range map[string]photos.AdjustDatesParams{
		"unknown action": {Action: "move", Photos: one},
		"no photos":      {Action: photos.DateActionRevert},
		"too many":       {Action: photos.DateActionRevert, Photos: tooMany},
		"no shift":       {Action: photos.DateActionShift, Photos: one},
		"no date":        {Action: photos.DateActionSet, Photos: one},
		"zone too far":   {Action: photos.DateActionZone, Photos: one, OffsetMinutes: 15 * 60},
		"no path":        {Action: photos.DateActionRevert, Photos: []photos.PhotoRef{{RelPath: "/"}}},
	} {
		t.Run(name, func(t *testing.T) {
			params.Ctx, params.Database, params.Registry = context.Background(), database, registry
			if _, err := photos.AdjustDates(params); !errors.Is(err, photos.ErrInvalidDateRequest) {
				t.Fatalf("AdjustDates = %v, want ErrInvalidDateRequest", err)
			}
		})
	}
}

// TestDecodeExif_ReadsOffsetTimeOriginal: the zone a phone records beside the
// date is kept, so the info panel can show the photo's own clock (#4174).
func TestDecodeExif_ReadsOffsetTimeOriginal(t *testing.T) {
	t.Parallel()
	data, err := photos.DecodeExif(bytes.NewReader(offsetExifJPEG(t, 1, "2024:05:14 14:02:00", "-04:30")), photos.ImageFormatFromPath("a.jpg"))
	if err != nil || data == nil || data.DateTaken == nil || data.DateTakenOffset == nil {
		t.Fatalf("DecodeExif = %+v, %v", data, err)
	}
	if *data.DateTakenOffset != -270 || !data.DateTaken.Equal(time.Date(2024, 5, 14, 18, 32, 0, 0, time.UTC)) {
		t.Fatalf("date = %v at %d, want 18:32 UTC at -270", data.DateTaken, *data.DateTakenOffset)
	}
}

// TestParseOffset reads the offsets EXIF writes and refuses the rest.
func TestParseOffset(t *testing.T) {
	t.Parallel()
	for in, want := range map[string]*int{
		"+02:00": ptr(120), "-04:30": ptr(-270), "+0545": ptr(345), "Z": ptr(0), "+14:00": ptr(840),
		"+15:00": nil, "02:00": nil, "+2": nil, "+02:61": nil, "": nil, "   ": nil,
	} {
		got := photos.ParseOffset(in)
		if (got == nil) != (want == nil) || (got != nil && *got != *want) {
			t.Errorf("ParseOffset(%q) = %v, want %v", in, got, want)
		}
	}
}

func ptr(v int) *int { return &v }

// TestAdjustDates_ShiftStartsFromATakeoutDate shows a date a Takeout import
// pinned (#4446) is the one a shift moves, not the camera's, and Revert
// brings the pinned date back.
func TestAdjustDates_ShiftStartsFromATakeoutDate(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, _, database := dateLibrary(t, map[string][]byte{
		"t.jpg": offsetExifJPEG(t, 1, "2024:05:14 14:02:00", "+00:00"),
	})
	pinned := time.Date(2003, 8, 9, 10, 0, 0, 0, time.UTC)
	if err := database.Queries.PinPhotoTakenAt(ctx, db.PinPhotoTakenAtParams{
		RelPath: "t.jpg", TakenAt: sql.NullTime{Time: pinned, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	one := []photos.PhotoRef{{RelPath: "t.jpg"}}
	for _, params := range []photos.AdjustDatesParams{
		{Action: photos.DateActionShift, Photos: one, ShiftSeconds: 3600},
		{Action: photos.DateActionRevert, Photos: one},
	} {
		params.Ctx, params.Database, params.Registry = ctx, database, registry
		if _, err := photos.AdjustDates(params); err != nil {
			t.Fatal(err)
		}
		want := pinned
		if params.Action == photos.DateActionShift {
			want = pinned.Add(time.Hour)
		}
		if at, _ := takenDate(t, database.Queries, "t.jpg"); !at.Equal(want) {
			t.Fatalf("after %s the date = %v, want %v", params.Action, at, want)
		}
	}
}

// TestDateAndLocationEditsShareARow shows a photo's date and location edits
// sit on one photo_edits row: reverting either keeps the other (#4174,
// #4175).
func TestDateAndLocationEditsShareARow(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, _, database := dateLibrary(t, map[string][]byte{
		"a.jpg": offsetExifJPEG(t, 1, "2024:05:14 14:02:00", "+00:00"),
	})
	one := []photos.PhotoRef{{RelPath: "a.jpg"}}
	adjust := func(params photos.AdjustDatesParams) {
		t.Helper()
		params.Ctx, params.Database, params.Registry, params.Photos = ctx, database, registry, one
		if _, err := photos.AdjustDates(params); err != nil {
			t.Fatal(err)
		}
	}
	locate := func(action string) {
		t.Helper()
		if _, err := photos.SetLocation(photos.SetLocationParams{
			Ctx: ctx, Queries: database.Queries, Action: action, Latitude: 48.85, Longitude: 2.35,
			Photos: []photos.DuplicatePhoto{{RelPath: "a.jpg"}},
		}); err != nil {
			t.Fatal(err)
		}
	}
	summer := time.Date(1994, 7, 1, 12, 0, 0, 0, time.UTC)

	adjust(photos.AdjustDatesParams{Action: photos.DateActionSet, TakenAt: summer})
	locate(photos.LocationActionSet)
	locate(photos.LocationActionRevert)
	if at, _ := takenDate(t, database.Queries, "a.jpg"); !at.Equal(summer) {
		t.Fatalf("the date after a location revert = %v, want %v", at, summer)
	}

	locate(photos.LocationActionSet)
	adjust(photos.AdjustDatesParams{Action: photos.DateActionRevert})
	if _, err := database.Queries.GetPhotoLocationEdit(ctx, db.GetPhotoLocationEditParams{RelPath: "a.jpg"}); err != nil {
		t.Fatalf("the location edit after a date revert: %v", err)
	}
}

// TestAdjustPhotoDates: only someone who can write to a photo's folder can
// correct its date, a reader sees it with no edit offered, one request
// publishes one event however many photos it changes, and the metadata shows
// the correction and Revert takes it away (#4174).
func TestAdjustPhotoDates(t *testing.T) {
	h := newPhotoHarness(t)
	events, cancel := h.deps.EventBus.Subscribe("date-test")
	defer cancel()
	*h.principal = accessutil.Principal{UserID: h.userID}
	const set = `{"action":"set","takenAt":"1994-07-01T12:00:00+02:00","photos":[{"relPath":"shared/a.jpg"},{"relPath":"shared/sub/b.jpg"}]}`

	if w := h.do(http.MethodPost, "/api/v1/photos/date", set); w.Code != http.StatusNotFound {
		t.Fatalf("no access = %d, want 404: %s", w.Code, w.Body.String())
	}
	h.grant(t, "shared", accessutil.Read)
	if w := h.do(http.MethodPost, "/api/v1/photos/date", set); w.Code != http.StatusForbidden {
		t.Fatalf("read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if meta := h.dateMetadata(t, "shared/a.jpg"); meta.CanEditDate {
		t.Error("a reader is offered the edit")
	}
	mixed := `{"action":"revert","photos":[{"relPath":"shared/a.jpg"},{"relPath":"private/c.jpg"}]}`
	h.grant(t, "shared", accessutil.Write)
	if w := h.do(http.MethodPost, "/api/v1/photos/date", mixed); w.Code != http.StatusNotFound {
		t.Fatalf("one unreadable photo = %d, want 404 for all: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/date", `{"action":"set","takenAt":"1994-07-01","photos":[{"relPath":"shared/a.jpg"}]}`); w.Code != http.StatusBadRequest {
		t.Fatalf("a date with no zone = %d, want 400", w.Code)
	}

	w := h.do(http.MethodPost, "/api/v1/photos/date", set)
	if w.Code != http.StatusOK {
		t.Fatalf("set = %d: %s", w.Code, w.Body.String())
	}
	var resp struct {
		Changed  int               `json:"changed"`
		Previous []json.RawMessage `json:"previous"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil || resp.Changed != 2 || len(resp.Previous) != 2 {
		t.Fatalf("set response = %s, %v; want 2 changed with 2 previous", w.Body.String(), err)
	}
	select {
	case evt := <-events:
		changed, ok := evt.Data.(eventbus.PhotosChanged)
		if evt.Kind != eventbus.EventPhotosChanged || !ok || len(changed.Photos) != 2 {
			t.Fatalf("event = %+v, want one photos_changed naming both photos", evt)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("no event published")
	}
	select {
	case evt := <-events:
		t.Fatalf("a second event: %+v", evt)
	case <-time.After(50 * time.Millisecond):
	}

	meta := h.dateMetadata(t, "shared/a.jpg")
	if !meta.CanEditDate || meta.Date == nil || !meta.Date.Edited || meta.Date.TakenAt != "1994-07-01T12:00:00+02:00" {
		t.Fatalf("metadata after set = %+v, want the correction, editable", meta)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/date", `{"action":"revert","photos":[{"relPath":"shared/a.jpg"}]}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d: %s", w.Code, w.Body.String())
	}
	if meta := h.dateMetadata(t, "shared/a.jpg"); meta.Date != nil {
		t.Fatalf("metadata after revert = %+v, want no date: the file records none", meta.Date)
	}
}

// photoDateMetadata is the part of GET /photos/metadata about the date.
type photoDateMetadata struct {
	CanEditDate bool `json:"canEditDate"`
	Date        *struct {
		TakenAt string `json:"takenAt"`
		Edited  bool   `json:"edited"`
	} `json:"date"`
}

func (h photoHarness) dateMetadata(t *testing.T, rel string) photoDateMetadata {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("metadata %s = %d: %s", rel, w.Code, w.Body.String())
	}
	var resp photoDateMetadata
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	return resp
}
