// cspell:words prores
// cspell:words thumbversionutil

package thumbnails_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
	"golang.org/x/image/bmp"
	"golang.org/x/image/tiff"
)

// newThumbnailEngine builds the thumbnails router over a temp HOME, so the
// thumbnail cache and default files directory stay inside the test. With
// withVFS the files namespace is a LocalVFS; without it, the storage
// service's namespace the server registers. It returns the directory files go in and the
// database.
func newThumbnailEngine(t *testing.T, withVFS bool) (*gin.Engine, string, *db.DatabaseSqlc) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())

	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)

	dir := store.FilesPath
	reg := store.Registry
	if withVFS {
		dir = t.TempDir()
		local, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(""))
		if err != nil {
			t.Fatalf("NewLocalVFS: %v", err)
		}
		reg = vfs.NewRegistry()
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, local); err != nil {
			t.Fatalf("Register: %v", err)
		}
	}

	// These tests are about serving, not access, so they act as an admin
	// (#1904). access_integration_test.go covers a non-admin.
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(thumbnails.NewRouter(thumbnails.Deps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: reg,
		})),
	)
	return engine, dir, database
}

// pngBytes encodes a small image as PNG.
func pngBytes(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 32, 32))
	img.Set(3, 3, color.RGBA{R: 255, A: 255})
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("png.Encode: %v", err)
	}
	return buf.Bytes()
}

// writeZipWithPNG writes photos.zip into dir holding pics/red.png.
func writeZipWithPNG(t *testing.T, dir string) {
	t.Helper()
	var archive bytes.Buffer
	zw := zip.NewWriter(&archive)
	w, err := zw.Create("pics/red.png")
	if err != nil {
		t.Fatalf("zip Create: %v", err)
	}
	if _, err := w.Write(pngBytes(t)); err != nil {
		t.Fatalf("zip Write: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("zip Close: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "photos.zip"), archive.Bytes(), 0644); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}
}

func get(engine *gin.Engine, path string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
	return w
}

// expectSmallPNG fails unless w is a 96x96 PNG thumbnail.
func expectSmallPNG(t *testing.T, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("got %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "image/png" {
		t.Errorf("Content-Type: got %q, want image/png", ct)
	}
	cfg, err := png.DecodeConfig(w.Body)
	if err != nil {
		t.Fatalf("body is not a PNG: %v", err)
	}
	if cfg.Width != 96 || cfg.Height != 96 {
		t.Errorf("thumbnail size: got %dx%d, want 96x96", cfg.Width, cfg.Height)
	}
}

// TestGetThumbnail_ArchiveEntry covers the file browser inside a zip: it asks
// for /thumbnails/<archive>/<entry>, which used to 500 because stat-ing a path
// through a regular file fails with ENOTDIR rather than ENOENT.
func TestGetThumbnail_ArchiveEntry(t *testing.T) {
	for name, withVFS := range map[string]bool{"vfs": true, "storage": false} {
		t.Run(name, func(t *testing.T) {
			engine, dir, database := newThumbnailEngine(t, withVFS)
			writeZipWithPNG(t, dir)

			expectSmallPNG(t, get(engine, "/api/v1/thumbnails/photos.zip/pics/red.png?size=sm"))
			// The second request is answered from the cache entry the first wrote.
			expectSmallPNG(t, get(engine, "/api/v1/thumbnails/photos.zip/pics/red.png?size=sm"))

			// The client shows the file icon for all of these.
			for _, path := range []string{
				"/api/v1/thumbnails/photos.zip/pics/missing.png?size=sm",
				"/api/v1/thumbnails/photos.zip/pics/camera.dng?size=sm",
				"/api/v1/thumbnails/photos.zip/pics/clip.mp4?size=sm",
			} {
				if w := get(engine, path); w.Code != http.StatusNotFound {
					t.Errorf("%s: got %d, want 404: %s", path, w.Code, w.Body.String())
				}
			}

			// An archive entry is not a library photo: it gets no hashes.
			if rows, err := database.Queries.ListNearDuplicates(context.Background()); err != nil || len(rows) != 0 {
				t.Errorf("archive entry hashed: %+v, %v", rows, err)
			}
		})
	}
}

// TestGetThumbnail_StoresPhotoHashes: internal-drive photos take the VFS
// path, which used to store no hash, so duplicate detection saw none of them
// (#1666). Both routes now store the dHash and the file's SHA-256, keyed by
// the canonical path.
func TestGetThumbnail_StoresPhotoHashes(t *testing.T) {
	for name, withVFS := range map[string]bool{"vfs": true, "storage": false} {
		t.Run(name, func(t *testing.T) {
			engine, dir, database := newThumbnailEngine(t, withVFS)
			data := pngBytes(t)
			if err := os.MkdirAll(filepath.Join(dir, "trip"), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, "trip", "red.png"), data, 0o644); err != nil {
				t.Fatal(err)
			}

			expectSmallPNG(t, get(engine, "/api/v1/thumbnails/trip/red.png?size=sm"))

			rows, err := database.Queries.ListNearDuplicates(context.Background())
			if err != nil {
				t.Fatal(err)
			}
			sum := sha256.Sum256(data)
			if len(rows) != 1 || rows[0].RelPath != "trip/red.png" ||
				rows[0].ContentHash.String != hex.EncodeToString(sum[:]) {
				t.Fatalf("rows = %+v, want trip/red.png with its SHA-256", rows)
			}
		})
	}
}

// TestGetThumbnail_FolderNamedLikeArchive: a folder called album.zip is still a
// folder, and the images in it get ordinary thumbnails.
func TestGetThumbnail_FolderNamedLikeArchive(t *testing.T) {
	engine, dir, _ := newThumbnailEngine(t, true)
	if err := os.MkdirAll(filepath.Join(dir, "album.zip"), 0755); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "album.zip", "red.png"), pngBytes(t), 0644); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}

	expectSmallPNG(t, get(engine, "/api/v1/thumbnails/album.zip/red.png?size=sm"))
}

// TestGetThumbnail_PathThroughFileIsNotFound: a path that treats a regular
// file as a folder is a missing file, not a server error.
func TestGetThumbnail_PathThroughFileIsNotFound(t *testing.T) {
	engine, _, _ := newThumbnailEngine(t, false)
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatalf("GetFilesDir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "notes.txt"), []byte("hi"), 0644); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}

	if w := get(engine, "/api/v1/thumbnails/notes.txt/pic.jpg?size=sm"); w.Code != http.StatusNotFound {
		t.Errorf("got %d, want 404: %s", w.Code, w.Body.String())
	}
}

// oversizePNGHeader is a PNG signature and an IHDR claiming 9000 × 9000 8-bit
// grayscale, 81 MP: all a decoder reads before sizing its pixel buffer.
func oversizePNGHeader() []byte {
	var data bytes.Buffer
	data.WriteString("\x89PNG\r\n\x1a\n")
	ihdr := []byte("IHDR")
	ihdr = binary.BigEndian.AppendUint32(ihdr, 9000)
	ihdr = binary.BigEndian.AppendUint32(ihdr, 9000)
	ihdr = append(ihdr, 8, 0, 0, 0, 0)
	_ = binary.Write(&data, binary.BigEndian, uint32(len(ihdr)-4))
	data.Write(ihdr)
	_ = binary.Write(&data, binary.BigEndian, crc32.ChecksumIEEE(ihdr))
	return data.Bytes()
}

// A photo over the pixel cap is refused before it is decoded (#2762), and
// that is a photo with no thumbnail, not a server error.
func TestGetThumbnail_ImageOverPixelCapIsNotFound(t *testing.T) {
	for name, withVFS := range map[string]bool{"vfs": true, "storage": false} {
		t.Run(name, func(t *testing.T) {
			engine, dir, _ := newThumbnailEngine(t, withVFS)
			if err := os.WriteFile(filepath.Join(dir, "bomb.png"), oversizePNGHeader(), 0o644); err != nil {
				t.Fatal(err)
			}

			if w := get(engine, "/api/v1/thumbnails/bomb.png?size=sm"); w.Code != http.StatusNotFound {
				t.Errorf("got %d, want 404: %s", w.Code, w.Body.String())
			}
		})
	}
}

// oversizeJXLHeader is a minimal bare JPEG XL codestream header claiming
// 5000x5000 (25 MP), over photos.MaxJXLDecodePixels (24 MP).
func oversizeJXLHeader() []byte {
	var bits uint64
	pos := uint(0)
	put := func(v uint64, n uint) {
		bits |= v << pos
		pos += n
	}
	put(0, 1)     // small = false
	put(2, 2)     // 18-bit selector
	put(4999, 18) // height - 1
	put(1, 3)     // aspect 1:1
	put(1, 1)     // imageMetadata.allDefault
	put(1, 1)     // customTransformData.allDefault
	out := []byte{0xFF, 0x0A}
	for n := (pos + 7) / 8; n > 0; n-- {
		out = append(out, byte(bits))
		bits >>= 8
	}
	return out
}

// TestGetThumbnail_JXL verifies a JPEG XL photo gets a server thumbnail, while
// one over the 24 MP decode cap returns 404 with clientRender for grid sizes
// (so a JXL-capable client can upload a thumbnail and others show "No preview
// on this device") and a plain 404 for size=preview (#4653).
func TestGetThumbnail_JXL(t *testing.T) {
	engine, dir, _ := newThumbnailEngine(t, true)
	corpus, err := os.ReadFile(filepath.Join("..", "photos", "testdata", "formats", "jxl", "photo.jxl"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "photo.jxl"), corpus, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "huge.jxl"), oversizeJXLHeader(), 0o644); err != nil {
		t.Fatal(err)
	}

	expectJPEG(t, get(engine, "/api/v1/thumbnails/photo.jxl?size=sm"), 96, 96)

	if !clientRender(t, get(engine, "/api/v1/thumbnails/huge.jxl?size=sm")) {
		t.Errorf("over-cap JXL size=sm: want 404 with clientRender: true")
	}
	w := get(engine, "/api/v1/thumbnails/huge.jxl?size=preview")
	if w.Code != http.StatusNotFound {
		t.Fatalf("over-cap JXL size=preview = %d, want 404: %s", w.Code, w.Body.String())
	}
	if clientRender(t, w) {
		t.Errorf("over-cap JXL size=preview: want plain 404 without clientRender")
	}
}

// TestGetThumbnail_DeviceFile: a thumbnail for a file on a USB drive used to
// be generated from a disk path built by hand (#2645). It is now read through
// the drive's own namespace, which need not be on disk at all, and its hashes
// are stored against the drive.
func TestGetThumbnail_DeviceFile(t *testing.T) {
	const serial = "USB-1"
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	reg := vfs.NewRegistry()
	usb := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfstest.NewMemVFS(vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, usb); err != nil {
		t.Fatal(err)
	}
	data := pngBytes(t)
	for p, content := range map[string][]byte{"trip/red.png": data, "trip/raw.cr2": []byte("raw")} {
		if err := usb.Write(ctx, p, bytes.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(thumbnails.NewRouter(thumbnails.Deps{
			Database:    database,
			VFSRegistry: reg,
		})),
	)

	expectSmallPNG(t, get(engine, "/api/v1/thumbnails/trip/red.png?size=sm&serial="+serial))
	rows, err := database.Queries.ListNearDuplicates(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 1 || rows[0].DeviceSerial != serial || rows[0].RelPath != "trip/red.png" {
		t.Errorf("rows = %+v, want trip/red.png on %s", rows, serial)
	}

	for _, p := range []string{
		"/api/v1/thumbnails/trip/red.png?size=sm",                  // not on the internal drive
		"/api/v1/thumbnails/trip/red.png?size=sm&serial=UNPLUGGED", // no such drive
		"/api/v1/thumbnails/trip/raw.cr2?size=sm&serial=" + serial, // no preview, and no host path to convert from
	} {
		if w := get(engine, p); w.Code != http.StatusNotFound {
			t.Errorf("GET %s = %d, want 404: %s", p, w.Code, w.Body.String())
		}
	}
}

// TestGetThumbnail_VideoKeyframe: the device renders an AV1 or VP8 video's
// thumbnail itself, with no external decoder, and still asks a client to render
// a codec it has no decoder for (#2865).
func TestGetThumbnail_VideoKeyframe(t *testing.T) {
	// Nothing on PATH, so no external process can have rendered it.
	t.Setenv("PATH", t.TempDir())
	engine, dir, _ := newThumbnailEngine(t, false)
	for _, name := range []string{"av1-opus.webm", "vp8-vorbis.webm", "h264-gop12.mp4", "hevc-aac-copy.mkv"} {
		clip, err := os.ReadFile(filepath.Join("..", "videos", "testdata", name))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, name), clip, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	for _, name := range []string{"av1-opus.webm", "vp8-vorbis.webm"} {
		expectJPEG(t, get(engine, "/api/v1/thumbnails/"+name+"?size=sm"), 96, 96)
	}
	for _, name := range []string{"h264-gop12.mp4", "hevc-aac-copy.mkv"} {
		if !clientRender(t, get(engine, "/api/v1/thumbnails/"+name+"?size=sm")) {
			t.Errorf("%s: want clientRender on the 404", name)
		}
	}
}

// TestGetThumbnail_ClientRenderReason: a video the device cannot picture says
// why, so a client that cannot render it either can tell the user: a codec
// the device has no decoder for is "unsupported" (the file is fine and may
// play elsewhere), and a file that does not parse as a video is "unreadable"
// (#3559).
func TestGetThumbnail_ClientRenderReason(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	engine, dir, _ := newThumbnailEngine(t, false)
	testdata := filepath.Join("..", "videos", "testdata")
	read := func(name string) []byte {
		clip, err := os.ReadFile(filepath.Join(testdata, name))
		if err != nil {
			t.Fatal(err)
		}
		return clip
	}
	files := map[string][]byte{
		"not-video.mp4": []byte("plain text, not a video"),
		"truncated.mp4": read("h264-gop12.mp4")[:512],
	}
	for _, name := range []string{"h264-gop12.mp4", "hevc-aac-copy.mkv", "h264-aac.ts"} {
		files[name] = read(name)
	}
	for name, data := range files {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	want := map[string]string{
		"h264-gop12.mp4":    "unsupported",
		"hevc-aac-copy.mkv": "unsupported",
		"h264-aac.ts":       "unsupported",
		"truncated.mp4":     "unreadable",
		"not-video.mp4":     "unreadable",
	}
	for name, reason := range want {
		body := clientRenderBody(t, get(engine, "/api/v1/thumbnails/"+name+"?size=sm"))
		if !body.ClientRender {
			t.Errorf("%s: want clientRender on the 404", name)
		}
		if body.Reason != reason {
			t.Errorf("%s: reason = %q, want %q (%s)", name, body.Reason, reason, body.Error)
		}
	}
}

// orientedJPEG is a w x h JPEG, red on its left half and blue on its right,
// tagged with EXIF orientation 6: displayed upright it is h x w, red on top.
func orientedJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := color.RGBA{B: 255, A: 255}
			if x < w/2 {
				c = color.RGBA{R: 255, A: 255}
			}
			img.Set(x, y, c)
		}
	}
	var encoded bytes.Buffer
	if err := jpeg.Encode(&encoded, img, nil); err != nil {
		t.Fatal(err)
	}
	// A little-endian TIFF header whose one IFD0 entry is Orientation = 6.
	var tiff bytes.Buffer
	tiff.WriteString("II")
	for _, v := range []any{uint16(42), uint32(8), uint16(1), uint16(0x0112), uint16(3), uint32(1), uint16(6), uint16(0), uint32(0)} {
		_ = binary.Write(&tiff, binary.LittleEndian, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	app1 := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(payload)+2))
	body := encoded.Bytes()
	out := append([]byte{}, body[:2]...)
	out = append(out, append(app1, payload...)...)
	return append(out, body[2:]...)
}

// TestGetThumbnail_Preview: size=preview is the whole photo, uncropped and
// upright, its long edge scaled down to 2048, served as a JPEG; a photo
// already smaller is not scaled up, and a PNG's preview is a JPEG too. The
// user's rotation is left to the viewer, as it is for the original, and a
// versioned preview URL is immutable like the grid tiers (#4220).
func TestGetThumbnail_Preview(t *testing.T) {
	engine, dir, database := newThumbnailEngine(t, true)
	if err := database.Queries.UpsertPhotoRotation(context.Background(), db.UpsertPhotoRotationParams{
		RelPath: "big.jpg", RotationQuarters: 1,
	}); err != nil {
		t.Fatal(err)
	}
	big := filepath.Join(dir, "big.jpg")
	if err := os.WriteFile(big, orientedJPEG(t, 3000, 1000), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "red.png"), pngBytes(t), 0o644); err != nil {
		t.Fatal(err)
	}

	decode := func(path string) image.Image {
		t.Helper()
		w := get(engine, path)
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s: got %d: %s", path, w.Code, w.Body.String())
		}
		if ct := w.Header().Get("Content-Type"); ct != "image/jpeg" {
			t.Errorf("GET %s: Content-Type = %q, want image/jpeg", path, ct)
		}
		img, err := jpeg.Decode(w.Body)
		if err != nil {
			t.Fatalf("GET %s: body is not a JPEG: %v", path, err)
		}
		return img
	}

	preview := decode("/api/v1/thumbnails/big.jpg?size=preview")
	b := preview.Bounds()
	if b.Dy() != 2048 || b.Dx() < 682 || b.Dx() > 683 {
		t.Fatalf("preview of an EXIF-rotated 3000x1000 photo the user turned a quarter is %dx%d, want about 683x2048: EXIF applied, the user's rotation not", b.Dx(), b.Dy())
	}
	red := func(x, y int) bool { r, _, bl, _ := preview.At(x, y).RGBA(); return r > bl }
	if !red(b.Dx()/2, b.Dy()/8) || red(b.Dx()/2, b.Dy()*7/8) {
		t.Error("preview is not upright: want red on top and blue below")
	}

	if small := decode("/api/v1/thumbnails/red.png?size=preview").Bounds(); small.Dx() != 32 || small.Dy() != 32 {
		t.Errorf("preview of a 32x32 PNG is %dx%d, want it left at 32x32", small.Dx(), small.Dy())
	}

	// The grid tier of the same photo is still its cropped square.
	if sq := decode("/api/v1/thumbnails/big.jpg?size=lg").Bounds(); sq.Dx() != 400 || sq.Dy() != 400 {
		t.Errorf("lg tier is %dx%d, want 400x400", sq.Dx(), sq.Dy())
	}

	info, err := os.Stat(big)
	if err != nil {
		t.Fatal(err)
	}
	w := get(engine, fmt.Sprintf("/api/v1/thumbnails/big.jpg?size=preview&v=%d.1", info.ModTime().Unix()))
	if got := w.Header().Get("Cache-Control"); got != photos.Immutable {
		t.Errorf("versioned preview: Cache-Control = %q, want %q", got, photos.Immutable)
	}
}

// TestGetThumbnail_VersionedIsImmutable: a thumbnail URL whose v names the
// photo's current version, <mtime>.<rotation>, is cacheable as immutable and
// private; one without v, or with a stale v, is answered exactly as before:
// no-cache, revalidated by ETag (#4217).
func TestGetThumbnail_VersionedIsImmutable(t *testing.T) {
	engine, dir, database := newThumbnailEngine(t, true)
	path := filepath.Join(dir, "red.png")
	if err := os.WriteFile(path, pngBytes(t), 0o644); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	mtime := info.ModTime().Unix()
	url := func(v string) string {
		if v == "" {
			return "/api/v1/thumbnails/red.png?size=sm"
		}
		return "/api/v1/thumbnails/red.png?size=sm&v=" + v
	}

	cases := []struct {
		name, v, want string
	}{
		{"unversioned", "", "no-cache"},
		{"current", fmt.Sprintf("%d.0", mtime), photos.Immutable},
		{"stale mtime", fmt.Sprintf("%d.0", mtime-60), "no-cache"},
		{"stale rotation", fmt.Sprintf("%d.1", mtime), "no-cache"},
	}
	for _, tc := range cases {
		w := get(engine, url(tc.v))
		expectSmallPNG(t, w)
		if got := w.Header().Get("Cache-Control"); got != tc.want {
			t.Errorf("%s: Cache-Control = %q, want %q", tc.name, got, tc.want)
		}
		if w.Header().Get("ETag") == "" {
			t.Errorf("%s: no ETag", tc.name)
		}
	}
	if photos.Immutable != "private, max-age=31536000, immutable" {
		t.Errorf("Immutable = %q: a shared cache must never store a thumbnail", photos.Immutable)
	}

	// An unversioned revalidation still gets its 304.
	first := get(engine, url(""))
	req := httptest.NewRequest(http.MethodGet, url(""), nil)
	req.Header.Set("If-None-Match", first.Header().Get("ETag"))
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	if w.Code != http.StatusNotModified || w.Header().Get("Cache-Control") != "no-cache" {
		t.Errorf("revalidation = %d %q, want 304 no-cache", w.Code, w.Header().Get("Cache-Control"))
	}

	// A rotation moves the version: the old v goes stale, the new one is current.
	if err := database.Queries.UpsertPhotoRotation(context.Background(), db.UpsertPhotoRotationParams{
		RelPath: "red.png", RotationQuarters: 1,
	}); err != nil {
		t.Fatal(err)
	}
	if got := get(engine, url(fmt.Sprintf("%d.0", mtime))).Header().Get("Cache-Control"); got != "no-cache" {
		t.Errorf("pre-rotation v after rotating: Cache-Control = %q, want no-cache", got)
	}
	if got := get(engine, url(fmt.Sprintf("%d.1", mtime))).Header().Get("Cache-Control"); got != photos.Immutable {
		t.Errorf("rotated v: Cache-Control = %q, want immutable", got)
	}
}

// TestGetThumbnail_ArchiveEntryNeverImmutable: an archive entry has no version
// a client could name, so even a v gets no-cache.
func TestGetThumbnail_ArchiveEntryNeverImmutable(t *testing.T) {
	engine, dir, _ := newThumbnailEngine(t, true)
	writeZipWithPNG(t, dir)
	w := get(engine, "/api/v1/thumbnails/photos.zip/pics/red.png?size=sm&v=0.0")
	expectSmallPNG(t, w)
	if got := w.Header().Get("Cache-Control"); got != "no-cache" {
		t.Errorf("Cache-Control = %q, want no-cache", got)
	}
}

// solidJPEG is a w×h JPEG of one color.
func solidJPEG(t *testing.T, w, h int, c color.Color) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// centerIsRed decodes a served JPEG and reports whether its middle pixel is
// red rather than the still's white.
func centerIsRed(t *testing.T, body []byte) bool {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(body))
	if err != nil {
		t.Fatalf("not a JPEG: %v", err)
	}
	b := img.Bounds()
	r, g, _, _ := img.At(b.Min.X+b.Dx()/2, b.Min.Y+b.Dy()/2).RGBA()
	return r > 0xc000 && g < 0x4000
}

// TestGetThumbnail_KeyFrame: a Live Photo given a key photo shows that frame
// in every size, the preview included, and its version names the choice, so
// a thumbnail cached as immutable before the choice is revalidated (#4159).
func TestGetThumbnail_KeyFrame(t *testing.T) {
	engine, dir, database := newThumbnailEngine(t, true)
	path := filepath.Join(dir, "IMG_1.jpg")
	if err := os.WriteFile(path, solidJPEG(t, 64, 48, color.White), 0o644); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	mtime := info.ModTime().Unix()
	url := func(size, v string) string {
		return fmt.Sprintf("/api/v1/thumbnails/IMG_1.jpg?size=%s&v=%s", size, v)
	}
	still := fmt.Sprintf("%d.0", mtime)

	w := get(engine, url("sm", still))
	if w.Code != 200 || centerIsRed(t, w.Body.Bytes()) {
		t.Fatalf("before a key photo: %d, want the white still", w.Code)
	}

	owner, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "owner", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	saved, err := photos.SaveKeyFrame(photos.SaveKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: owner.ID, RelPath: "IMG_1.jpg",
		OffsetMs: 800, Shared: true, Image: bytes.NewReader(solidJPEG(t, 64, 48, color.RGBA{R: 255, A: 255})),
	})
	if err != nil {
		t.Fatal(err)
	}
	keyed := photos.Version(info.ModTime(), 0, saved.Version, "")

	for _, size := range []string{"sm", "lg", "preview"} {
		w := get(engine, url(size, keyed))
		if w.Code != 200 {
			t.Fatalf("%s: %d %s", size, w.Code, w.Body.String())
		}
		if !centerIsRed(t, w.Body.Bytes()) {
			t.Errorf("%s: shows the still, want the key photo", size)
		}
		if got := w.Header().Get("Cache-Control"); got != photos.Immutable {
			t.Errorf("%s with the key photo's version: Cache-Control = %q, want immutable", size, got)
		}
	}
	if got := get(engine, url("sm", still)).Header().Get("Cache-Control"); got != "no-cache" {
		t.Errorf("the still's version after a key photo: Cache-Control = %q, want no-cache", got)
	}

	// Reset to original puts the still back.
	if err := photos.ResetKeyFrame(photos.ResetKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: owner.ID, RelPath: "IMG_1.jpg", Shared: true,
	}); err != nil {
		t.Fatal(err)
	}
	w = get(engine, url("sm", still))
	if centerIsRed(t, w.Body.Bytes()) {
		t.Error("after a reset: shows the key photo, want the still")
	}
	if got := w.Header().Get("Cache-Control"); got != photos.Immutable {
		t.Errorf("the still's version after a reset: Cache-Control = %q, want immutable", got)
	}
}

// rawWithPreview is a TIFF-shaped camera RAW whose IFD0 carries orientation
// and points at jpg, the way a CR2 or NEF keeps its preview.
func rawWithPreview(jpg []byte, orientation uint16) []byte {
	le := binary.LittleEndian
	b := []byte("II*\x00\x08\x00\x00\x00")
	b = le.AppendUint16(b, 3)
	jpegAt := uint32(len(b) + 3*12 + 4)
	for _, e := range [][3]uint32{{0x0112, 3, uint32(orientation)}, {0x0201, 4, jpegAt}, {0x0202, 4, uint32(len(jpg))}} {
		b = le.AppendUint16(b, uint16(e[0]))
		b = le.AppendUint16(b, uint16(e[1]))
		b = le.AppendUint32(b, 1)
		b = le.AppendUint32(b, e[2])
	}
	b = le.AppendUint32(b, 0)
	return append(b, jpg...)
}

// With nothing on PATH, a camera RAW gets its thumbnail from the preview it
// carries (#4198), and one with no preview still gets none.
func TestGetThumbnail_RawWithoutTools(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	engine, dir, _ := newThumbnailEngine(t, true)
	for name, data := range map[string][]byte{
		"photo.cr2": rawWithPreview(jpegOf(t, 160, 120), 6),
		"bare.nef":  []byte("a RAW with no preview in it at all"),
	} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	expectJPEG(t, get(engine, "/api/v1/thumbnails/photo.cr2?size=sm"), 96, 96)
	if w := get(engine, "/api/v1/thumbnails/bare.nef?size=sm"); w.Code == http.StatusOK {
		t.Errorf("bare.nef: got 200, want no thumbnail")
	}
}

func meanJPEG(t *testing.T, body []byte) float64 {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(body))
	if err != nil {
		t.Fatalf("not a JPEG: %v", err)
	}
	b := img.Bounds()
	var sum float64
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r, g, bl, _ := img.At(x, y).RGBA()
			sum += 0.2126*float64(r>>8) + 0.7152*float64(g>>8) + 0.0722*float64(bl>>8)
		}
	}
	return sum / float64(b.Dx()*b.Dy())
}

// TestGetThumbnail_RawAppliesSavedRecipeAndInvalidatesCache verifies that
// saving a non-destructive RAW recipe invalidates cached grid and preview
// thumbnails and visibly develops them (#6028).
func TestGetThumbnail_RawAppliesSavedRecipeAndInvalidatesCache(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	engine, dir, _ := newThumbnailEngine(t, true)
	rawBytes := rawWithPreview(solidJPEG(t, 120, 90, color.RGBA{R: 70, G: 70, B: 70, A: 255}), 1)
	rawPath := filepath.Join(dir, "photo.cr2")
	if err := os.WriteFile(rawPath, rawBytes, 0o644); err != nil {
		t.Fatal(err)
	}

	rawInfo, err := os.Stat(rawPath)
	if err != nil {
		t.Fatal(err)
	}
	baseVersion := photos.Version(rawInfo.ModTime(), 0, "", "")
	baseSm := get(engine, "/api/v1/thumbnails/photo.cr2?size=sm&v="+baseVersion)
	if got := baseSm.Header().Get("Cache-Control"); got != photos.Immutable {
		t.Fatalf("initial Cache-Control = %q, want immutable", got)
	}
	baseSmLuma := meanJPEG(t, bytes.Clone(baseSm.Body.Bytes()))
	expectJPEG(t, baseSm, 96, 96)
	basePrev := get(engine, "/api/v1/thumbnails/photo.cr2?size=preview")
	basePrevLuma := meanJPEG(t, bytes.Clone(basePrev.Body.Bytes()))
	expectJPEG(t, basePrev, 120, 90)
	baseETag := baseSm.Header().Get("ETag")

	fsys, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	store := photos.NewEditStore()
	recipe := photos.RawDevelopRecipe{Exposure: 1.25}
	if _, err := store.WriteRawDevelop(
		context.Background(), fsys, nil, "", "photo.cr2",
		recipe,
	); err != nil {
		t.Fatalf("WriteRawDevelop: %v", err)
	}

	// Old versioned URL is no longer current, so it must revalidate.
	staleSm := get(engine, "/api/v1/thumbnails/photo.cr2?size=sm&v="+baseVersion)
	if got := staleSm.Header().Get("Cache-Control"); got != photos.Revalidate {
		t.Fatalf("old version Cache-Control after recipe save = %q, want %q", got, photos.Revalidate)
	}

	developedVersion := photos.Version(rawInfo.ModTime(), 0, "", recipe.Version())
	brightSm := get(engine, "/api/v1/thumbnails/photo.cr2?size=sm&v="+developedVersion)
	if got := brightSm.Header().Get("Cache-Control"); got != photos.Immutable {
		t.Fatalf("developed version Cache-Control = %q, want immutable", got)
	}
	brightSmLuma := meanJPEG(t, bytes.Clone(brightSm.Body.Bytes()))
	expectJPEG(t, brightSm, 96, 96)
	brightPrev := get(engine, "/api/v1/thumbnails/photo.cr2?size=preview")
	brightPrevLuma := meanJPEG(t, bytes.Clone(brightPrev.Body.Bytes()))
	expectJPEG(t, brightPrev, 120, 90)
	if brightSm.Header().Get("ETag") == baseETag {
		t.Fatalf("thumbnail ETag did not change after saving RAW recipe: %q", baseETag)
	}
	if brightSmLuma <= baseSmLuma+15 {
		t.Fatalf("sm thumbnail did not brighten with saved RAW recipe: base=%.1f got=%.1f", baseSmLuma, brightSmLuma)
	}
	if brightPrevLuma <= basePrevLuma+15 {
		t.Fatalf("preview thumbnail did not brighten with saved RAW recipe: base=%.1f got=%.1f", basePrevLuma, brightPrevLuma)
	}

	// Clearing the recipe restores the baseline undeveloped thumbnail.
	if _, err := store.WriteRawDevelop(
		context.Background(), fsys, nil, "", "photo.cr2",
		photos.RawDevelopRecipe{},
	); err != nil {
		t.Fatalf("clear WriteRawDevelop: %v", err)
	}
	resetSm := get(engine, "/api/v1/thumbnails/photo.cr2?size=sm")
	resetSmLuma := meanJPEG(t, bytes.Clone(resetSm.Body.Bytes()))
	expectJPEG(t, resetSm, 96, 96)
	if resetSmLuma >= baseSmLuma+3 {
		t.Fatalf("cleared RAW recipe kept bright thumbnail: base=%.1f got=%.1f", baseSmLuma, resetSmLuma)
	}
}

// TestGetThumbnail_RetryContract pins the response a client uses to decide
// whether to retry: only a temporarily busy thumbnail carries Retry-After.
func TestGetThumbnail_RetryContract(t *testing.T) {
	for _, tt := range []struct {
		name       string
		source     []byte
		status     int
		retryAfter string
		busy       bool
	}{
		{name: "missing", status: http.StatusNotFound},
		{name: "corrupt", source: []byte("not a PNG"), status: http.StatusInternalServerError},
		{name: "busy", source: pngBytes(t), status: http.StatusServiceUnavailable, retryAfter: "5", busy: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			registry, fsys := testkit.NewMemRegistry(t)
			if tt.source != nil {
				if err := fsys.Write(context.Background(), "photo.png", bytes.NewReader(tt.source), vfs.WriteOptions{}); err != nil {
					t.Fatal(err)
				}
			}
			deps := thumbnails.Deps{
				Database:    dbtest.NewDB(t),
				VFSRegistry: registry,
			}
			if tt.busy {
				sem := iosemutil.NewWithConcurrency(1)
				if !sem.AcquireDefault(context.Background()) {
					t.Fatal("failed to occupy IO semaphore")
				}
				t.Cleanup(sem.Release)
				deps.IOSemaphore = sem
			}

			engine := testkit.NewTestEngine(
				testkit.WithSystemPrincipal(),
				testkit.WithRouter(thumbnails.NewRouter(deps)),
			)

			req := httptest.NewRequest(http.MethodGet, "/api/v1/thumbnails/photo.png", nil)
			if tt.busy {
				ctx, cancel := context.WithCancel(req.Context())
				cancel()
				req = req.WithContext(ctx)
			}
			w := httptest.NewRecorder()
			engine.ServeHTTP(w, req)
			if w.Code != tt.status {
				t.Fatalf("status = %d, want %d: %s", w.Code, tt.status, w.Body.String())
			}
			if got := w.Header().Get("Retry-After"); got != tt.retryAfter {
				t.Errorf("Retry-After = %q, want %q", got, tt.retryAfter)
			}
		})
	}
}

// TestGetThumbnail_PathEscapingFilesDir asks for an image that sits next to the
// files directory rather than inside it. The fallback path must refuse it with
// 404 instead of generating a thumbnail from outside the files directory.
func TestGetThumbnail_PathEscapingFilesDir(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatalf("failed to resolve files dir: %v", err)
	}
	for _, name := range []string{"secret.jpg", "secret.mp4"} {
		if err := os.WriteFile(filepath.Join(filepath.Dir(filesDir), name), []byte("not in files"), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	svc := storageutil.NewStorageService(testkit.StaticDetector{})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(gin.Recovery()),
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(thumbnails.NewRouter(thumbnails.Deps{
			Storage:     svc,
			VFSRegistry: registry,
		})),
	)

	for _, path := range []string{
		"/api/v1/thumbnails/../secret.jpg",
		"/api/v1/thumbnails/../secret.jpg?serial=unknown",
		"/api/v1/thumbnails/../secret.mp4",
		"/api/v1/thumbnails/%2e%2e/secret.jpg",
	} {
		t.Run(path, func(t *testing.T) {
			w := testkit.DoGet(engine, path)
			if w.Code != http.StatusNotFound {
				t.Fatalf("GET %s = %d, want 404: %s", path, w.Code, w.Body.String())
			}
		})
	}
}

// A TIFF and a BMP each get a thumbnail, now that Files asks for one (#4199).
func TestGetThumbnail_TIFFAndBMP(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 40, 30))
	src.Set(5, 5, color.RGBA{G: 255, A: 255})
	encoders := map[string]func(*bytes.Buffer) error{
		"scan.tif":  func(b *bytes.Buffer) error { return tiff.Encode(b, src, &tiff.Options{Compression: tiff.Deflate}) },
		"scan.tiff": func(b *bytes.Buffer) error { return tiff.Encode(b, src, nil) },
		"paint.bmp": func(b *bytes.Buffer) error { return bmp.Encode(b, src) },
	}
	for name, encode := range encoders {
		t.Run(name, func(t *testing.T) {
			engine, dir, _ := newThumbnailEngine(t, true)
			var buf bytes.Buffer
			if err := encode(&buf); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, name), buf.Bytes(), 0o644); err != nil {
				t.Fatal(err)
			}
			w := get(engine, "/api/v1/thumbnails/"+name+"?size=sm")
			if w.Code != 200 {
				t.Fatalf("got %d: %s", w.Code, w.Body.String())
			}
			if _, _, err := image.Decode(w.Body); err != nil {
				t.Errorf("body is not an image: %v", err)
			}
		})
	}
}
