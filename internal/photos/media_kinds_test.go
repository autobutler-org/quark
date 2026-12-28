package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"os"
	"path"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// slowMotionFixture is a quarter-second 120 fps H.264 clip, made with
// ffmpeg -f lavfi -i testsrc=size=64x48:rate=120 -t 0.25 -c:v libx264.
const slowMotionFixture = "testdata/slow-motion-120fps.mp4"

// exifEntry is one tag of an Exif IFD: its id, its TIFF type (2 ASCII, 7
// UNDEFINED) and its bytes.
type exifEntry struct {
	tag, typ uint16
	value    []byte
}

// exifTagsJPEG is photoJPEG with an EXIF segment whose Exif IFD holds entries,
// each value stored after the IFD.
func exifTagsJPEG(t *testing.T, seed int, entries ...exifEntry) []byte {
	t.Helper()
	le := binary.LittleEndian
	const ifd0 = 8
	exifIFD := ifd0 + 18
	valueAt := exifIFD + 2 + 12*len(entries) + 4
	tiff := new(bytes.Buffer)
	for _, v := range []any{
		[]byte("II"), uint16(42), uint32(ifd0),
		uint16(1), uint16(0x8769), uint16(4), uint32(1), uint32(exifIFD), uint32(0),
		uint16(len(entries)),
	} {
		_ = binary.Write(tiff, le, v)
	}
	var values []byte
	for _, e := range entries {
		for _, v := range []any{e.tag, e.typ, uint32(len(e.value)), uint32(valueAt + len(values))} {
			_ = binary.Write(tiff, le, v)
		}
		values = append(values, e.value...)
	}
	_ = binary.Write(tiff, le, uint32(0))
	tiff.Write(values)

	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	segment = append(segment, payload...)
	plain := photoJPEG(t, seed)
	return append(append(append([]byte{}, plain[:2]...), segment...), plain[2:]...)
}

// lensJPEG is a photo whose EXIF LensModel is lens.
func lensJPEG(t *testing.T, lens string) []byte {
	return exifTagsJPEG(t, 3, exifEntry{tag: 0xA434, typ: 2, value: append([]byte(lens), 0)})
}

// userCommentJPEG is a photo whose EXIF UserComment is comment, in ASCII.
func userCommentJPEG(t *testing.T, comment string) []byte {
	return exifTagsJPEG(t, 4, exifEntry{tag: 0x9286, typ: 7, value: append([]byte("ASCII\x00\x00\x00"), comment...)})
}

// sizedPNG encodes a blank PNG of the given size, a picture with no camera.
func sizedPNG(t *testing.T, width, height int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewGray(image.Rect(0, 0, width, height))); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// decodeFixture reads the headers of data the way the backfill does.
func decodeFixture(t *testing.T, relPath string, data []byte) *photos.ExifData {
	t.Helper()
	exif, err := photos.DecodeExif(bytes.NewReader(data), photos.ImageFormatFromPath(relPath))
	if err != nil {
		t.Fatal(err)
	}
	return exif
}

// probeFrameRate reads a video fixture's frame rate from its container.
func probeFrameRate(t *testing.T, path string) float64 {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	fsys := vfstest.NewMemVFS("files")
	if err := fsys.Write(context.Background(), "clip.mp4", bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	src, err := videos.OpenSource(context.Background(), videos.OpenSourceParams{FS: fsys, Path: "clip.mp4"})
	if err != nil {
		t.Fatal(err)
	}
	defer src.Close()
	info, err := videos.ProbeSource(context.Background(), src)
	if err != nil {
		t.Fatal(err)
	}
	return info.Framerate
}

// TestMediaKinds covers each rule of the matcher with a real file's headers,
// and the near misses each rule has to leave alone (#4178).
func TestMediaKinds(t *testing.T) {
	t.Parallel()
	const (
		video  = photos.MediaKindVideo
		live   = photos.MediaKindLive
		shot   = photos.MediaKindScreenshot
		raw    = photos.MediaKindRaw
		pano   = photos.MediaKindPanorama
		selfie = photos.MediaKindSelfie
		slow   = photos.MediaKindSlowMotion
	)
	tests := []struct {
		name      string
		relPath   string
		data      []byte
		live      bool
		frameRate float64
		want      photos.MediaKind
	}{
		{name: "an ordinary photo", relPath: "trip/beach.jpg", data: photoJPEG(t, 1)},
		{name: "a Live Photo", relPath: "IMG_1.HEIC", live: true, want: live},
		{name: "a video", relPath: "party/clip.mp4", frameRate: 30, want: video},
		{name: "a slow-motion video", relPath: "party/slow.mp4", frameRate: probeFrameRate(t, slowMotionFixture), want: video | slow},
		{name: "a 60 fps video", relPath: "party/fast.mov", frameRate: 60, want: video},
		{name: "a RAW", relPath: "DSC_0001.NEF", want: raw},
		{name: "a screenshot by name", relPath: "Screenshot_20240101-101010.jpg", want: shot},
		{name: "a macOS screenshot by name", relPath: "Desktop/Screen Shot 2020-01-01 at 10.00.00.png", want: shot},
		{name: "a screenshot by folder", relPath: "DCIM/Screenshots/IMG_2.jpg", want: shot},
		{name: "a screenshot by iOS UserComment", relPath: "IMG_3.jpg", data: userCommentJPEG(t, "Screenshot"), want: shot},
		{name: "another UserComment", relPath: "IMG_4.jpg", data: userCommentJPEG(t, "Birthday")},
		{name: "a PNG at a phone's screen size", relPath: "IMG_5.png", data: sizedPNG(t, 1080, 2340), want: shot},
		{name: "a PNG at a laptop's screen size", relPath: "IMG_6.png", data: sizedPNG(t, 1440, 900), want: shot},
		{name: "a square PNG", relPath: "logo.png", data: sizedPNG(t, 1000, 1000)},
		{name: "a small PNG", relPath: "icon.png", data: sizedPNG(t, 320, 640)},
		{name: "a panorama", relPath: "pano.jpg", data: plainJPEG(t, 120, 20), want: pano},
		{name: "an iPhone selfie", relPath: "IMG_7.jpg", data: lensJPEG(t, "iPhone 15 front camera 2.69mm f/1.9"), want: selfie},
		{name: "a FaceTime camera photo", relPath: "Photo Booth/IMG_8.jpg", data: lensJPEG(t, "FaceTime HD Camera"), want: selfie},
		{name: "an iPhone back camera photo", relPath: "IMG_9.jpg", data: lensJPEG(t, "iPhone 15 back camera 6.1mm f/1.6")},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			facts := photos.MediaFacts{
				RelPath: tt.relPath, MimeType: vfs.MimeTypeForName(tt.relPath),
				HasLiveVideo: tt.live, FrameRate: tt.frameRate,
			}
			if tt.data != nil {
				facts.Exif = decodeFixture(t, tt.relPath, tt.data)
			}
			if got := photos.MediaKinds(facts); got != tt.want {
				t.Fatalf("MediaKinds = %b, want %b", got, tt.want)
			}
		})
	}
}

// TestParseMediaKind: every name the API documents parses, the empty name
// filters nothing, and anything else is refused.
func TestParseMediaKind(t *testing.T) {
	t.Parallel()
	for _, k := range photos.MediaKindNames {
		if got, ok := photos.ParseMediaKind(k.Name); !ok || got != k.Kind {
			t.Errorf("ParseMediaKind(%q) = %b, %v", k.Name, got, ok)
		}
	}
	if got, ok := photos.ParseMediaKind(""); !ok || got != 0 {
		t.Errorf("ParseMediaKind(\"\") = %b, %v", got, ok)
	}
	if _, ok := photos.ParseMediaKind("stickers"); ok {
		t.Error("ParseMediaKind(\"stickers\") was accepted")
	}
}

// TestMediaKinds_StoredListedAndCounted: the backfill reads each file's
// headers once and stores its kinds, a video on a row of its own, and a view
// is then a filter over what was stored (#4178).
func TestMediaKinds_StoredListedAndCounted(t *testing.T) {
	t.Parallel()
	slow, err := os.ReadFile(slowMotionFixture)
	if err != nil {
		t.Fatal(err)
	}
	clip, err := os.ReadFile(videoFixture)
	if err != nil {
		t.Fatal(err)
	}
	params := backfillLibrary(t, map[string][]byte{
		"trip/beach.jpg":          photoJPEG(t, 1),
		"Screenshot_20240101.jpg": photoJPEG(t, 2),
		"IMG_5.png":               sizedPNG(t, 1080, 2340),
		"IMG_7.jpg":               lensJPEG(t, "iPhone 15 front camera 2.69mm f/1.9"),
		"trip/pano.jpg":           plainJPEG(t, 120, 20),
		"party/slow.mp4":          slow,
		"party/clip.mp4":          clip,
	})
	library := photos.ListPhotosParams{
		Ctx: params.Ctx, Registry: params.Registry, Queries: params.Queries,
		Access: systemAccess(t), Limit: 50, Sort: photos.SortName, Order: photos.OrderAsc,
	}
	count := func() photos.CountMediaKindsResult {
		t.Helper()
		result, err := photos.CountMediaKinds(photos.CountMediaKindsParams{Library: library})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}

	// Before the headers are read only the name and type count.
	before := count()
	if before.Pending != 7 || before.Counts["screenshots"] != 1 || before.Counts["videos"] != 2 ||
		before.Counts["selfies"] != 0 || before.Counts["slow-motion"] != 0 {
		t.Fatalf("before the backfill = %+v", before)
	}

	result, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Scanned != 5 || result.Videos != 2 {
		t.Fatalf("backfill = %+v, want five photos scanned and two videos read", result)
	}
	after := count()
	want := map[string]int{
		"videos": 2, "live": 0, "screenshots": 2, "raw": 0, "panoramas": 1, "selfies": 1, "slow-motion": 1,
	}
	if after.Pending != 0 || len(after.Counts) != len(want) {
		t.Fatalf("after the backfill = %+v, want %v", after, want)
	}
	for name, n := range want {
		if after.Counts[name] != n {
			t.Errorf("%s = %d, want %d", name, after.Counts[name], n)
		}
	}

	views := map[photos.MediaKind][]string{
		photos.MediaKindScreenshot: {"IMG_5.png", "Screenshot_20240101.jpg"},
		photos.MediaKindSelfie:     {"IMG_7.jpg"},
		photos.MediaKindPanorama:   {"pano.jpg"},
		photos.MediaKindSlowMotion: {"slow.mp4"},
		photos.MediaKindVideo:      {"clip.mp4", "slow.mp4"},
	}
	for kind, names := range views {
		view := library
		view.Kind = kind
		page, err := photos.ListPhotos(view)
		if err != nil {
			t.Fatal(err)
		}
		if got := summaryNames(page.Photos); !equalStrings(got, names) || page.Total != len(names) {
			t.Errorf("kind %b lists %v (total %d), want %v", kind, got, page.Total, names)
		}
	}

	// Duplicate detection reads only rows with a hash: the video rows are
	// not in it.
	exact, err := params.Queries.ListExactDuplicates(params.Ctx)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range exact {
		if path.Ext(row.RelPath) == ".mp4" {
			t.Errorf("a video row is in the exact duplicates: %s", row.RelPath)
		}
	}
	if _, ok := hashRows(t, params.Queries)["party/slow.mp4"]; ok {
		t.Error("a video row has a dHash")
	}

	again, err := photos.BackfillHashes(params)
	if err != nil || again != (photos.BackfillHashesResult{Scanned: 5}) {
		t.Fatalf("second pass = %+v, %v, want nothing to do", again, err)
	}
}

// TestBackfillHashes_StoresUprightSizes stores each photo's and video's
// size beside its media kinds (#4540). A row whose kinds were read
// before sizes were stored is read once more for its size, and not rehashed.
func TestBackfillHashes_StoresUprightSizes(t *testing.T) {
	t.Parallel()
	clip, err := os.ReadFile(videoFixture)
	if err != nil {
		t.Fatal(err)
	}
	params := backfillLibrary(t, map[string][]byte{
		"IMG_5.png":   sizedPNG(t, 1080, 2340),
		"plain.jpg":   plainJPEG(t, 30, 40),
		"earlier.png": sizedPNG(t, 300, 200),
		"clip.mp4":    clip,
	})
	// earlier.png was indexed, kinds and all, before sizes were stored.
	if err := params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
		DeviceSerial: "USB-PHOTOS", RelPath: "earlier.png",
		Dhash:            sql.NullString{String: "00000000000000aa", Valid: true},
		ContentHash:      sql.NullString{String: "kept", Valid: true},
		TakenChecked:     true,
		MotionVideoBytes: sql.NullInt64{Valid: true},
		Projection:       sql.NullString{Valid: true},
		MediaKinds:       sql.NullInt64{Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}
	rows, err := params.Queries.ListPhotoSizes(params.Ctx)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string][2]int64{}
	for _, row := range rows {
		got[row.RelPath] = [2]int64{row.Width, row.Height}
	}
	want := map[string][2]int64{
		"IMG_5.png": {1080, 2340}, "plain.jpg": {30, 40}, "earlier.png": {300, 200},
	}
	for name, size := range want {
		if got[name] != size {
			t.Errorf("%s = %v, want %v", name, got[name], size)
		}
	}
	if size := got["clip.mp4"]; size[0] <= 0 || size[1] <= 0 {
		t.Errorf("clip.mp4 = %v, want its size", size)
	}
	if row := hashRows(t, params.Queries)["earlier.png"]; row.ContentHash.String != "kept" {
		t.Errorf("earlier.png was rehashed: %+v", row)
	}
	again, err := photos.BackfillHashes(params)
	if err != nil || again != (photos.BackfillHashesResult{Scanned: 3}) {
		t.Fatalf("second pass = %+v, %v, want nothing to do", again, err)
	}
}

// TestMediaKinds_Routes: GET /photos/kinds counts the library by media kind,
// GET /photos?kind= lists one kind, videos included without includeVideos,
// and an unknown kind is a 400 (#4178).
func TestMediaKinds_Routes(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	reg, mem := testkit.NewMemRegistry(t)
	for _, name := range []string{"beach.jpg", "Screenshot_1.png", "DCIM/Screenshots/IMG_2.jpg", "DSC_3.NEF", "clip.mp4"} {
		if err := mem.Write(ctx, name, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    dbtest.NewDB(t),
			VFSRegistry: reg,
		})),
	)

	w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos/kinds", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/kinds returned %d: %s", w.Code, w.Body.String())
	}
	var counts photos.MediaKindCountsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &counts); err != nil {
		t.Fatal(err)
	}
	if counts.Counts["screenshots"] != 2 || counts.Counts["raw"] != 1 || counts.Counts["videos"] != 1 ||
		counts.Counts["selfies"] != 0 || counts.Pending != 5 {
		t.Fatalf("counts = %+v", counts)
	}

	for kind, want := range map[string]int{"screenshots": 2, "videos": 1, "raw": 1, "selfies": 0} {
		w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos?kind="+kind, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("kind=%s returned %d: %s", kind, w.Code, w.Body.String())
		}
		var page photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
			t.Fatal(err)
		}
		if page.Total != want || len(page.Photos) != want {
			t.Errorf("kind=%s lists %d (total %d), want %d", kind, len(page.Photos), page.Total, want)
		}
	}

	if w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos?kind=stickers", nil); w.Code != http.StatusBadRequest {
		t.Errorf("kind=stickers returned %d, want 400", w.Code)
	}
}
