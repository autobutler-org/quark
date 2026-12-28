package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// gpsJPEG is photoJPEG with an EXIF segment holding only a GPS IFD, at lat
// and lon in whole degrees, minutes and hundredths of a second.
func gpsJPEG(t *testing.T, seed int, lat, lon float64) []byte {
	t.Helper()
	// TIFF header; IFD0 holding only the GPS IFD pointer; the GPS IFD with
	// the two refs inline and the two triples of rationals after it.
	const ifd0, gpsIFD = 8, 8 + 18
	const latOffset = gpsIFD + 2 + 4*12 + 4
	const lonOffset = latOffset + 24
	ref := func(v float64, pos, neg byte) uint32 {
		if v < 0 {
			return uint32(neg)
		}
		return uint32(pos)
	}
	dms := func(v float64) []uint32 {
		v = math.Abs(v)
		d := math.Floor(v)
		m := math.Floor((v - d) * 60)
		s := math.Round(((v-d)*60 - m) * 60 * 100)
		return []uint32{uint32(d), 1, uint32(m), 1, uint32(s), 100}
	}
	tiff := new(bytes.Buffer)
	le := binary.LittleEndian
	for _, v := range []any{
		[]byte("II"), uint16(42), uint32(ifd0),
		uint16(1), uint16(0x8825), uint16(4), uint32(1), uint32(gpsIFD), uint32(0),
		uint16(4),
		uint16(1), uint16(2), uint32(2), ref(lat, 'N', 'S'),
		uint16(2), uint16(5), uint32(3), uint32(latOffset),
		uint16(3), uint16(2), uint32(2), ref(lon, 'E', 'W'),
		uint16(4), uint16(5), uint32(3), uint32(lonOffset),
		uint32(0),
		dms(lat), dms(lon),
	} {
		_ = binary.Write(tiff, le, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	segment = append(segment, payload...)
	plain := photoJPEG(t, seed)
	return append(append(append([]byte{}, plain[:2]...), segment...), plain[2:]...)
}

// TestStorePhotoHashes_RecordsLocation: storing a photo from its file records
// the GPS position in its EXIF (#3557), and a photo with none, or a 0,0 one,
// is stored as read with no position.
func TestStorePhotoHashes_RecordsLocation(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	for relPath, source := range map[string][]byte{
		"edinburgh.jpg":   gpsJPEG(t, 1, 55.9533, -3.1883),
		"sydney.jpg":      gpsJPEG(t, 2, -33.8568, 151.2153),
		"null-island.jpg": gpsJPEG(t, 3, 0, 0),
		"plain.jpg":       photoJPEG(t, 4),
	} {
		if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
			Ctx: ctx, Queries: database.Queries, Serial: "", RelPath: relPath, Source: bytes.NewReader(source),
		}); err != nil {
			t.Fatal(err)
		}
	}
	rows, err := database.Queries.ListPhotoLocations(ctx)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string][2]float64{}
	for _, r := range rows {
		got[r.RelPath] = [2]float64{r.Latitude.Float64, r.Longitude.Float64}
	}
	near := func(a, b float64) bool { return math.Abs(a-b) < 1e-4 }
	if len(got) != 2 {
		t.Fatalf("stored positions = %v, want edinburgh and sydney only", got)
	}
	if p := got["edinburgh.jpg"]; !near(p[0], 55.9533) || !near(p[1], -3.1883) {
		t.Errorf("edinburgh = %v", p)
	}
	if p := got["sydney.jpg"]; !near(p[0], -33.8568) || !near(p[1], 151.2153) {
		t.Errorf("sydney = %v", p)
	}
}

// TestValidPosition keeps a map off a photo with no fix, a 0,0 fix, or one
// outside the globe.
func TestValidPosition(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name string
		data *photos.ExifData
		ok   bool
	}{
		{"nil", nil, false},
		{"no gps", &photos.ExifData{Latitude: 10, Longitude: 10}, false},
		{"zero zero", &photos.ExifData{HasGPS: true}, false},
		{"lat out of range", &photos.ExifData{HasGPS: true, Latitude: 91, Longitude: 3}, false},
		{"lon out of range", &photos.ExifData{HasGPS: true, Latitude: 1, Longitude: -181}, false},
		{"nan", &photos.ExifData{HasGPS: true, Latitude: math.NaN(), Longitude: 3}, false},
		{"inf", &photos.ExifData{HasGPS: true, Latitude: 3, Longitude: math.Inf(1)}, false},
		{"pole", &photos.ExifData{HasGPS: true, Latitude: 90, Longitude: 0}, true},
		{"antimeridian", &photos.ExifData{HasGPS: true, Latitude: -17, Longitude: 180}, true},
		{"edinburgh", &photos.ExifData{HasGPS: true, Latitude: 55.9533, Longitude: -3.1883}, true},
	} {
		if _, _, ok := photos.ValidPosition(tc.data); ok != tc.ok {
			t.Errorf("%s: ok = %v, want %v", tc.name, ok, tc.ok)
		}
	}
}

// seedLocation stores a read row for relPath at lat,lon, or a read row with
// no position when valid is false.
func seedLocation(t *testing.T, q db.Querier, relPath string, lat, lon float64, valid bool, taken time.Time) {
	t.Helper()
	if err := q.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
		RelPath:      relPath,
		TakenAt:      sql.NullTime{Time: taken, Valid: !taken.IsZero()},
		Latitude:     sql.NullFloat64{Float64: lat, Valid: valid},
		Longitude:    sql.NullFloat64{Float64: lon, Valid: valid},
		TakenChecked: true,
	}); err != nil {
		t.Fatal(err)
	}
}

// TestLocations_CountsAndOrder places the photos with a position, newest
// first, and counts the rest as having none, the unread among them pending.
// A stored 0,0 or out-of-range row is never placed.
func TestLocations_CountsAndOrder(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	registry := newPhotoRegistry(t, "a.jpg", "b.jpg", "c.jpg", "none.jpg", "zero.jpg", "bad.jpg", "unread.jpg")
	q := database.Queries
	seedLocation(t, q, "a.jpg", 55.95, -3.19, true, time.Date(2024, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "b.jpg", 55.96, -3.18, true, time.Date(2026, 8, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "c.jpg", 55.97, -3.17, true, time.Date(2024, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "none.jpg", 0, 0, false, time.Time{})
	seedLocation(t, q, "zero.jpg", 0, 0, true, time.Time{})
	seedLocation(t, q, "bad.jpg", 123, 456, true, time.Time{})

	got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Queries: q,
	}})
	if err != nil {
		t.Fatal(err)
	}
	paths := make([]string, 0, len(got.Points))
	for _, p := range got.Points {
		paths = append(paths, p.RelPath)
	}
	// b is newest; a and c tie on date and go by path.
	if want := []string{"b.jpg", "a.jpg", "c.jpg"}; !slices.Equal(paths, want) {
		t.Errorf("points = %v, want %v", paths, want)
	}
	if got.Total != 7 || got.Located != 3 || got.Unlocated != 4 || got.Pending != 1 {
		t.Errorf("counts = total %d located %d unlocated %d pending %d, want 7/3/4/1",
			got.Total, got.Located, got.Unlocated, got.Pending)
	}
}

// TestLocations_Filtered: a photo another account keeps private is neither
// placed nor counted for an account that cannot read it, while an admin
// sees every one.
func TestLocations_Filtered(t *testing.T) {
	database := dbtest.NewDB(t)
	registry := newPhotoRegistry(t, "shared/a.jpg", "private/b.jpg", "private/c.jpg")
	q := database.Queries
	for _, p := range []string{"shared/a.jpg", "private/b.jpg", "private/c.jpg"} {
		seedLocation(t, q, p, 48.85, 2.35, true, time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC))
	}
	locate := func(access accessutil.Access) photos.LocationsResult {
		t.Helper()
		got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: access, Queries: q,
		}})
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	if got := locate(systemAccess(t)); got.Located != 3 || got.Total != 3 {
		t.Errorf("admin: located %d of %d, want 3 of 3", got.Located, got.Total)
	}
	got := locate(userAccess(t, database, "shared"))
	if got.Located != 1 || got.Total != 1 || got.Unlocated != 0 || got.Points[0].RelPath != "shared/a.jpg" {
		t.Errorf("member: %+v, want only shared/a.jpg", got)
	}
}

// openTrackingVFS records every path opened on the wrapped VFS.
type openTrackingVFS struct {
	vfs.VFS
	opened []string
}

func (o *openTrackingVFS) Open(ctx context.Context, p string) (vfs.File, error) {
	o.opened = append(o.opened, p)
	return o.VFS.Open(ctx, p)
}

// TestLocations_IgnoresVideos: only photos carry EXIF positions, so Locations
// ignores videos even when a caller sets IncludeVideos and Stacks, without
// counting or probing them.
func TestLocations_IgnoresVideos(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	base := videoLibrary(t)
	inner, ok := base.Get(vfs.FilesNamespace(""))
	if !ok {
		t.Fatal("no internal drive")
	}
	tracker := &openTrackingVFS{VFS: inner}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, tracker); err != nil {
		t.Fatal(err)
	}
	q := database.Queries
	seedLocation(t, q, "beach.jpg", 55.95, -3.19, true, time.Date(2025, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "cake/cut.png", 0, 0, false, time.Time{})

	got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Queries: q,
		IncludeVideos: true, Stacks: true,
	}})
	if err != nil {
		t.Fatal(err)
	}
	if got.Total != 3 || got.Located != 1 || got.Unlocated != 2 || got.Pending != 1 {
		t.Errorf("counts = total %d located %d unlocated %d pending %d, want 3/1/2/1",
			got.Total, got.Located, got.Unlocated, got.Pending)
	}
	for _, p := range tracker.opened {
		lower := strings.ToLower(p)
		if strings.HasSuffix(lower, ".mp4") || strings.HasSuffix(lower, ".mov") {
			t.Errorf("Locations opened video %q", p)
		}
	}
}

// TestLocations_NilQueries: without Queries, Locations returns no points and
// reports every readable photo as unlocated and pending instead of panicking.
func TestLocations_NilQueries(t *testing.T) {
	t.Parallel()
	registry := newPhotoRegistry(t, "a.jpg", "b.jpg", ".trash/1-c/c.jpg")
	got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
	}})
	if err != nil {
		t.Fatal(err)
	}
	if got.Points == nil || len(got.Points) != 0 {
		t.Errorf("points = %#v, want empty non-nil slice", got.Points)
	}
	if got.Total != 2 || got.Located != 0 || got.Unlocated != 2 || got.Pending != 2 {
		t.Errorf("counts = total %d located %d unlocated %d pending %d, want 2/0/2/2",
			got.Total, got.Located, got.Unlocated, got.Pending)
	}
}

// TestBackfillHashes_ReadsLocationForHashedPhoto: migration 061 resets
// taken_checked on rows stored before GPS coordinates were recorded (#3557).
// BackfillHashes reads the photo's EXIF for its position without rehashing it,
// and skips it on a second run.
func TestBackfillHashes_ReadsLocationForHashedPhoto(t *testing.T) {
	t.Parallel()
	const serial = "USB-PHOTOS"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "edinburgh.jpg"), gpsJPEG(t, 1, 55.9533, -3.1883), 0o644); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	database := dbtest.NewDB(t)
	if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		DeviceSerial:     serial,
		RelPath:          "edinburgh.jpg",
		Dhash:            sql.NullString{String: "00000000000000aa", Valid: true},
		ContentHash:      sql.NullString{String: "kept", Valid: true},
		MotionVideoBytes: sql.NullInt64{Int64: 0, Valid: true},
		TakenChecked:     false,
	}); err != nil {
		t.Fatal(err)
	}

	params := photos.BackfillHashesParams{
		Ctx:      ctx,
		Queries:  database.Queries,
		Registry: deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial})),
	}
	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if res != (photos.BackfillHashesResult{Scanned: 1, Dated: 1}) {
		t.Fatalf("result = %+v, want 1 scanned and 1 dated", res)
	}
	if got := hashRows(t, database.Queries)["edinburgh.jpg"]; got.Dhash.String != "00000000000000aa" || got.ContentHash.String != "kept" {
		t.Errorf("edinburgh.jpg was rehashed: %+v", got)
	}
	rows, err := database.Queries.ListPhotoLocations(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 1 || rows[0].RelPath != "edinburgh.jpg" ||
		math.Abs(rows[0].Latitude.Float64-55.9533) >= 1e-4 ||
		math.Abs(rows[0].Longitude.Float64-(-3.1883)) >= 1e-4 {
		t.Fatalf("locations = %+v, want edinburgh.jpg at 55.9533, -3.1883", rows)
	}
	again, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if again != (photos.BackfillHashesResult{Scanned: 1}) {
		t.Errorf("second run = %+v, want nothing read", again)
	}
}

// locations lists GET /photos/locations as whoever the harness acts as.
func (h photoHarness) locations(t *testing.T) photos.LocationsResult {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/locations", "")
	var got photos.LocationsResult
	if w.Code != http.StatusOK {
		t.Fatalf("locations = %d %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

// TestListLocations_AccessChecked: a photo the account cannot read never
// shows up as a point, in the counts, or as a cover; an admin sees every
// placed photo (#3557).
func TestListLocations_AccessChecked(t *testing.T) {
	h := newPhotoHarness(t)
	for _, rel := range []string{"shared/a.jpg", "private/c.jpg"} {
		if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath:      rel,
			Latitude:     sql.NullFloat64{Float64: 55.9533, Valid: true},
			Longitude:    sql.NullFloat64{Float64: -3.1883, Valid: true},
			TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}

	admin := h.locations(t)
	if admin.Total != 3 || admin.Located != 2 || admin.Unlocated != 1 || admin.Pending != 1 {
		t.Errorf("admin = %+v, want 3 total, 2 located, 1 pending", admin)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	h.grant(t, "shared", accessutil.Read)
	member := h.locations(t)
	if member.Total != 2 || member.Located != 1 || len(member.Points) != 1 || member.Points[0].RelPath != "shared/a.jpg" {
		t.Errorf("member = %+v, want only shared/a.jpg placed of 2", member)
	}
	for _, p := range member.Points {
		if p.RelPath == "private/c.jpg" {
			t.Errorf("member sees private/c.jpg on the map")
		}
	}
}

// TestGetMapTile serves a tile of the offline pack, and 404s a tile the pack
// lacks or a path that names no tile.
func TestGetMapTile(t *testing.T) {
	h := newPhotoHarness(t)
	dir := filepath.Join(photos.MapTilesDir(), "3", "4", "2.png")
	if err := os.MkdirAll(filepath.Dir(dir), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dir, []byte("\x89PNG tile"), 0o644); err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodGet, "/api/v1/photos/map-tiles/3/4/2", "")
	if w.Code != http.StatusOK || w.Body.String() != "\x89PNG tile" || w.Header().Get("Content-Type") != "image/png" {
		t.Errorf("tile = %d %q %q", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
	for _, path := range []string{"3/4/3", "3/8/0", "-1/0/0", "3/..%2F..%2F/2", "20/0/0"} {
		if w := h.do(http.MethodGet, "/api/v1/photos/map-tiles/"+path, ""); w.Code != http.StatusNotFound {
			t.Errorf("%s = %d, want 404", path, w.Code)
		}
	}
}

// TestListLocations_LeavesOutArchivedAndPrivate: the map is the everyday
// library, so a photo bob archived or made private is neither placed nor
// counted for bob, while the admin, who marked nothing, still sees all three
// (#3499, #3557).
func TestListLocations_LeavesOutArchivedAndPrivate(t *testing.T) {
	h, admin, bob := newVisibilityHarness(t)
	for _, rel := range []string{"shared/a.jpg", "shared/b.jpg", "shared/c.jpg"} {
		if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath:      rel,
			Latitude:     sql.NullFloat64{Float64: 55.9533, Valid: true},
			Longitude:    sql.NullFloat64{Float64: -3.1883, Valid: true},
			TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	h.as(&bob)
	h.mark(t, "archived", true, "shared/a.jpg", http.StatusOK)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)

	got := h.locations(t)
	if got.Total != 1 || got.Located != 1 || len(got.Points) != 1 || got.Points[0].RelPath != "shared/c.jpg" {
		t.Errorf("bob's map = %+v, want only shared/c.jpg", got)
	}
	h.as(&admin)
	if got := h.locations(t); got.Located != 3 {
		t.Errorf("admin's map = %+v, want all three placed", got)
	}
}

// TestListLocations_OffWithPhotoMap: an account that turned its photo
// locations off is handed no position and no count, as it is handed no trips
// (#3572). Counts are left out too: "2 of 3 photos have a location" says
// something about the photos on its own.
func TestListLocations_OffWithPhotoMap(t *testing.T) {
	h := newPhotoHarness(t)
	if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
		RelPath:      "shared/a.jpg",
		Latitude:     sql.NullFloat64{Float64: 55.9533, Valid: true},
		Longitude:    sql.NullFloat64{Float64: -3.1883, Valid: true},
		TakenChecked: true,
	}); err != nil {
		t.Fatal(err)
	}
	*h.principal = accessutil.Principal{UserID: h.userID}
	h.grant(t, "shared", accessutil.Read)
	if on := h.locations(t); on.Located != 1 {
		t.Fatalf("on = %+v, want shared/a.jpg placed", on)
	}

	off := false
	h.saveSettings(t, usersettingsutil.Settings{PhotoMapEnabled: &off})
	got := h.locations(t)
	if got.Points == nil || len(got.Points) != 0 || got.Total != 0 || got.Located != 0 || got.Unlocated != 0 || got.Pending != 0 {
		t.Errorf("off = %+v, want no points and no counts", got)
	}
}

// setLocation runs [photos.SetLocation] on the internal drive's paths.
func setLocation(t *testing.T, params photos.SetLocationParams, paths ...string) {
	t.Helper()
	params.Ctx = context.Background()
	for _, p := range paths {
		params.Photos = append(params.Photos, photos.DuplicatePhoto{RelPath: p})
	}
	if _, err := photos.SetLocation(params); err != nil {
		t.Fatalf("SetLocation(%s, %v): %v", params.Action, paths, err)
	}
}

// TestSetLocation_Refuses an unknown action, a position no map can place,
// and an empty or oversized batch, and changes nothing.
func TestSetLocation_Refuses(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	one := []photos.DuplicatePhoto{{RelPath: "a.jpg"}}
	for _, tc := range []struct {
		name   string
		params photos.SetLocationParams
		want   error
	}{
		{"unknown action", photos.SetLocationParams{Action: "move", Photos: one}, photos.ErrUnknownLocationAction},
		{"latitude out of range", photos.SetLocationParams{Action: photos.LocationActionSet, Latitude: 91, Longitude: 1, Photos: one}, photos.ErrInvalidLocation},
		{"zero zero", photos.SetLocationParams{Action: photos.LocationActionSet, Photos: one}, photos.ErrInvalidLocation},
		{"no photos", photos.SetLocationParams{Action: photos.LocationActionRemove}, photos.ErrLocationPhotoCount},
		{"too many photos", photos.SetLocationParams{
			Action: photos.LocationActionRemove, Photos: make([]photos.DuplicatePhoto, photos.MaxLocationPhotos+1),
		}, photos.ErrLocationPhotoCount},
	} {
		t.Run(tc.name, func(t *testing.T) {
			tc.params.Ctx, tc.params.Queries = context.Background(), database.Queries
			if _, err := photos.SetLocation(tc.params); !errors.Is(err, tc.want) {
				t.Fatalf("SetLocation = %v, want %v", err, tc.want)
			}
		})
	}
	if rows, err := database.Queries.ListPhotoLocationEdits(context.Background()); err != nil || len(rows) != 0 {
		t.Fatalf("edits after refused calls = %+v, %v, want none", rows, err)
	}
}

// TestMetadata_LocationEdit: the info panel shows a location set by hand
// in place of the file's, nothing once it is removed though the file still
// holds GPS, and the file's own again after a revert. The file is never
// written.
func TestMetadata_LocationEdit(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	source := gpsJPEG(t, 1, 55.9533, -3.1883)
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	if err := mem.Write(ctx, "trip/a.jpg", bytes.NewReader(source), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	metadata := func() photos.MetadataResult {
		t.Helper()
		result, err := photos.Metadata(photos.MetadataParams{Ctx: ctx, Queries: q, Registry: registry, RelPath: "/trip/a.jpg"})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	position := func(r photos.MetadataResult) []float64 {
		if r.Exif == nil || r.Exif.Latitude == nil || r.Exif.Longitude == nil {
			return nil
		}
		return []float64{*r.Exif.Latitude, *r.Exif.Longitude}
	}

	if got := metadata(); got.LocationOverridden || !slices.Equal(position(got), []float64{55.9533, -3.1883}) {
		t.Fatalf("before any edit: overridden %v at %v, want the file's own", got.LocationOverridden, position(got))
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionSet, Latitude: 48.8566123, Longitude: 2.3522}, "trip/a.jpg")
	got := metadata()
	if !got.LocationOverridden || !slices.Equal(position(got), []float64{48.856612, 2.3522}) {
		t.Errorf("after set: overridden %v at %v, want 48.856612, 2.3522", got.LocationOverridden, position(got))
	}
	if got.Exif.Place == nil || *got.Exif.Place == "" {
		t.Errorf("after set: no place named for the new position")
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRemove}, "trip/a.jpg")
	if got := metadata(); !got.LocationOverridden || position(got) != nil || got.Exif.Place != nil {
		t.Errorf("after remove: overridden %v at %v, place %v, want no location", got.LocationOverridden, position(got), got.Exif.Place)
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRevert}, "trip/a.jpg")
	if got := metadata(); got.LocationOverridden || !slices.Equal(position(got), []float64{55.9533, -3.1883}) {
		t.Errorf("after revert: overridden %v at %v, want the file's own", got.LocationOverridden, position(got))
	}

	f, err := mem.Open(ctx, "trip/a.jpg")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	onDisk := new(bytes.Buffer)
	if _, err := onDisk.ReadFrom(f); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(onDisk.Bytes(), source) {
		t.Error("the file changed on disk")
	}
}

// TestLocations_Edits: a removed location takes a photo off the map and
// out of pending, a pin places a photo the file left unplaced and moves one
// it placed, and a revert puts the file's own position back.
func TestLocations_Edits(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	registry := newPhotoRegistry(t, "gone.jpg", "moved.jpg", "pinned.jpg", "unread.jpg")
	q := database.Queries
	seedLocation(t, q, "gone.jpg", 55.95, -3.19, true, time.Date(2024, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "moved.jpg", 55.96, -3.18, true, time.Date(2025, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "pinned.jpg", 0, 0, false, time.Date(2026, 6, 1, 0, 0, 0, 0, time.UTC))

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRemove}, "gone.jpg", "unread.jpg")
	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionSet, Latitude: 48.85, Longitude: 2.35}, "moved.jpg", "/pinned.jpg")

	locate := func() photos.LocationsResult {
		t.Helper()
		got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Queries: q,
		}})
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	got := locate()
	if len(got.Points) != 2 || got.Points[0].RelPath != "pinned.jpg" || got.Points[1].RelPath != "moved.jpg" {
		t.Fatalf("points = %+v, want pinned.jpg (newest) then moved.jpg", got.Points)
	}
	if p := got.Points[0]; p.Lat != 48.85 || p.Lon != 2.35 || p.TakenAt != time.Date(2026, 6, 1, 0, 0, 0, 0, time.UTC).Unix() {
		t.Errorf("pinned.jpg = %+v, want 48.85, 2.35 with its capture date", p)
	}
	if got.Located != 2 || got.Unlocated != 2 || got.Pending != 0 {
		t.Errorf("counts = located %d unlocated %d pending %d, want 2/2/0", got.Located, got.Unlocated, got.Pending)
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRevert}, "gone.jpg", "moved.jpg")
	got = locate()
	positions := map[string][2]float64{}
	for _, p := range got.Points {
		positions[p.RelPath] = [2]float64{p.Lat, p.Lon}
	}
	if positions["gone.jpg"] != [2]float64{55.95, -3.19} || positions["moved.jpg"] != [2]float64{55.96, -3.18} || len(positions) != 3 {
		t.Errorf("after revert = %v, want gone.jpg and moved.jpg back at their EXIF positions", positions)
	}
}

// metadataOf is GET /photos/metadata for rel, as the harness's caller.
func (h photoHarness) metadataOf(t *testing.T, rel string) photos.PhotoMetadataJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+rel, "")
	var got photos.PhotoMetadataJSON
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &got) != nil {
		t.Fatalf("metadata %s = %d %s", rel, w.Code, w.Body.String())
	}
	return got
}

// TestSetPhotoLocation_Access: changing a location needs write on every
// photo named, and a refused batch changes none of them (#4175). The
// metadata says who may change it.
func TestSetPhotoLocation_Access(t *testing.T) {
	h := newPhotoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}
	h.grant(t, "shared", accessutil.Read)
	remove := `{"action":"remove","photos":[{"relPath":"shared/a.jpg"},{"relPath":"shared/sub/b.jpg"}]}`

	if got := h.metadataOf(t, "shared/a.jpg"); got.CanEditLocation {
		t.Error("a read-only caller is offered the location controls")
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/location", remove); w.Code != http.StatusForbidden {
		t.Errorf("read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/location", `{"action":"remove","photos":[{"relPath":"private/c.jpg"}]}`); w.Code != http.StatusNotFound {
		t.Errorf("unreadable = %d, want 404: %s", w.Code, w.Body.String())
	}

	h.grant(t, "shared/sub", accessutil.Write)
	if w := h.do(http.MethodPost, "/api/v1/photos/location", remove); w.Code != http.StatusForbidden {
		t.Errorf("one photo read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if got := h.metadataOf(t, "shared/sub/b.jpg"); got.LocationOverridden || !got.CanEditLocation {
		t.Errorf("b.jpg after a refused batch: overridden %v, can edit %v; want untouched and editable", got.LocationOverridden, got.CanEditLocation)
	}
}

// TestSetPhotoLocation_SetRemoveRevert drives a batch through set, remove and
// revert, checks each answer in the metadata, refuses bad requests, and
// publishes one event per request naming every photo.
func TestSetPhotoLocation_SetRemoveRevert(t *testing.T) {
	h := newPhotoHarness(t)
	events, cancel := h.deps.EventBus.Subscribe("location-test")
	defer cancel()

	for _, tc := range []struct{ name, body string }{
		{"unknown action", `{"action":"move","photos":[{"relPath":"shared/a.jpg"}]}`},
		{"no photos", `{"action":"remove","photos":[]}`},
		{"bad position", `{"action":"set","latitude":95,"longitude":2,"photos":[{"relPath":"shared/a.jpg"}]}`},
		{"not a photo", `{"action":"remove","photos":[{"relPath":"shared/notes.txt"}]}`},
	} {
		if w := h.do(http.MethodPost, "/api/v1/photos/location", tc.body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400: %s", tc.name, w.Code, w.Body.String())
		}
	}

	photos := `"photos":[{"relPath":"shared/a.jpg"},{"relPath":"/shared/sub/b.jpg"}]`
	want := []eventbus.PhotoRef{{RelPath: "shared/a.jpg"}, {RelPath: "shared/sub/b.jpg"}}
	for _, step := range []struct {
		body       string
		overridden bool
		position   []float64
	}{
		{`{"action":"set","latitude":48.8566,"longitude":2.3522,` + photos + `}`, true, []float64{48.8566, 2.3522}},
		{`{"action":"remove",` + photos + `}`, true, nil},
		{`{"action":"revert",` + photos + `}`, false, nil},
	} {
		if w := h.do(http.MethodPost, "/api/v1/photos/location", step.body); w.Code != http.StatusOK {
			t.Fatalf("%s = %d: %s", step.body, w.Code, w.Body.String())
		}
		select {
		case evt := <-events:
			data, _ := evt.Data.(eventbus.PhotosChanged)
			if evt.Kind != eventbus.EventPhotosChanged || !slices.Equal(data.Photos, want) {
				t.Errorf("event = %+v, want one photos_changed naming %v", evt, want)
			}
		case <-time.After(time.Second):
			t.Fatalf("%s published no event", step.body)
		}
		select {
		case evt := <-events:
			t.Errorf("%s published a second event %+v", step.body, evt)
		default:
		}
		for _, rel := range []string{"shared/a.jpg", "shared/sub/b.jpg"} {
			got := h.metadataOf(t, rel)
			var position []float64
			if got.Exif != nil && got.Exif.Latitude != nil {
				position = []float64{*got.Exif.Latitude, *got.Exif.Longitude}
			}
			if got.LocationOverridden != step.overridden || !slices.Equal(position, step.position) {
				t.Errorf("after %s, %s: overridden %v at %v, want %v at %v",
					step.body, rel, got.LocationOverridden, position, step.overridden, step.position)
			}
		}
	}
}
