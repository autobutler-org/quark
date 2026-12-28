package photos

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"mime/multipart"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/sprocket/pkg/sprocket"
)

// clientJPEG is a JPEG like the thumbnail a client uploads.
func clientJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, w, h)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// undecodable is a file the device cannot decode.
const undecodable = "not decodable here"

// sourceSize is the size of every file writeSource writes.
const sourceSize = int64(len(undecodable))

// writeSource writes a file the device cannot decode, so any thumbnail served
// for it came from the client.
func writeSource(t *testing.T, name string) (string, time.Time) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	source := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(source, []byte(undecodable), 0o600); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(source)
	if err != nil {
		t.Fatal(err)
	}
	return source, info.ModTime()
}

func store(t *testing.T, params StoreClientThumbnailParams) error {
	t.Helper()
	_, err := StoreClientThumbnail(params)
	return err
}

func TestFromClientThumbnailWithoutOneIsNotFound(t *testing.T) {
	_, modTime := writeSource(t, "clip.mov")
	result, err := FromClientThumbnail(FromClientThumbnailParams{
		Queries: dbtest.NewDB(t).Queries, RelPath: "clip.mov", FilePath: "/clip.mov",
		SourceModTime: modTime, SourceSize: sourceSize, Size: SizeSm,
	})
	if err != nil || result.Found {
		t.Fatalf("want nothing found, got %+v, %v", result, err)
	}
}

func TestStoredClientThumbnailServesEveryTier(t *testing.T) {
	_, modTime := writeSource(t, "clip.mov")
	database := dbtest.NewDB(t)
	if err := store(t, StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "/clip.mov", SkipHash: true,
		SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 400, 225)),
	}); err != nil {
		t.Fatalf("StoreClientThumbnail: %v", err)
	}

	for size, edge := range map[Size]int{SizeSm: 96, SizeMd: 240, SizeLg: 400} {
		// The request path keeps its leading slash; the stored one was
		// written without caring which spelling it came in.
		result, err := FromClientThumbnail(FromClientThumbnailParams{
			Queries: database.Queries, RelPath: "clip.mov", FilePath: "/clip.mov",
			SourceModTime: modTime, SourceSize: sourceSize, Size: size,
		})
		if err != nil || !result.Found {
			t.Fatalf("%s: want the stored thumbnail, got %+v, %v", size, result, err)
		}
		f, err := os.Open(result.CachedPath)
		if err != nil {
			t.Fatal(err)
		}
		cfg, format, err := image.DecodeConfig(f)
		f.Close()
		if err != nil || format != "jpeg" || cfg.Width != edge || cfg.Height != edge {
			t.Errorf("%s: got %dx%d %s (%v), want %dx%d jpeg", size, cfg.Width, cfg.Height, format, err, edge, edge)
		}
	}
}

func TestClientThumbnailOlderThanItsFileIsStale(t *testing.T) {
	_, modTime := writeSource(t, "photo.heic")
	database := dbtest.NewDB(t)
	if err := store(t, StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "photo.heic",
		SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 300, 400)),
	}); err != nil {
		t.Fatal(err)
	}
	// The file was rewritten after the thumbnail was: it shows the old one.
	// So does another file put in its place that is older than the thumbnail,
	// as a move or a backup that keeps its date would put there (#3413).
	for _, version := range []struct {
		modTime time.Time
		size    int64
	}{
		{modTime.Add(time.Hour), sourceSize},
		{modTime.Add(-time.Hour), sourceSize},
		{modTime, sourceSize + 1},
	} {
		result, err := FromClientThumbnail(FromClientThumbnailParams{
			Queries: database.Queries, RelPath: "photo.heic", FilePath: "/photo.heic",
			SourceModTime: version.modTime, SourceSize: version.size, Size: SizeSm,
		})
		if err != nil || result.Found {
			t.Fatalf("%+v: want a thumbnail of other bytes ignored, got %+v, %v", version, result, err)
		}
	}
}

func TestStoreClientThumbnailRecordsHashesForPhotos(t *testing.T) {
	sourcePath, _ := writeSource(t, "photo.heic")
	source, err := os.Open(sourcePath)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	database := dbtest.NewDB(t)
	if err := store(t, StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "/photo.heic", Source: source,
		Reader: bytes.NewReader(clientJPEG(t, 300, 400)),
	}); err != nil {
		t.Fatal(err)
	}
	rows, err := database.Queries.ListNearDuplicates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	// The SHA-256 of the file, not of the thumbnail.
	want := sha256.Sum256([]byte(undecodable))
	if len(rows) != 1 || rows[0].RelPath != "photo.heic" || !rows[0].Dhash.Valid ||
		rows[0].ContentHash.String != hex.EncodeToString(want[:]) {
		t.Fatalf("want one row for photo.heic with both hashes, got %+v", rows)
	}
}

func TestStoreClientThumbnailsDoesNotHashDocumentMedia(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	fsys := memFS(t, map[string][]byte{"Talk_media/photo.heic": []byte("source")})
	if err := MarkDocumentMedia(ctx, fsys, "Talk_media"); err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	part, err := w.CreateFormFile("thumbnail", "thumbnail.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(clientJPEG(t, 400, 300)); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	if err := StoreClientThumbnails(StoreClientThumbnailsParams{
		Queries: database.Queries, Registry: registry, RelPath: "Talk_media/photo.heic",
		Reader: multipart.NewReader(&body, w.Boundary()),
	}); err != nil {
		t.Fatal(err)
	}
	rows, err := database.Queries.ListNearDuplicates(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 0 {
		t.Fatalf("stored hashes for document media: %+v", rows)
	}
}

// TestStoredModelThumbnailPNGIsServedAsJPEG: a 3D model's thumbnail, which
// a client renders as a PNG (#3227), is stored without a perceptual hash and
// served as the JPEG tiers every thumbnail is.
func TestStoredModelThumbnailPNGIsServedAsJPEG(t *testing.T) {
	_, modTime := writeSource(t, "part.stl")
	database := dbtest.NewDB(t)
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, image.NewRGBA(image.Rect(0, 0, 400, 400))); err != nil {
		t.Fatal(err)
	}
	if err := store(t, StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "part.stl", SkipHash: true,
		SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(pngBuf.Bytes()),
	}); err != nil {
		t.Fatalf("StoreClientThumbnail: %v", err)
	}
	result, err := FromClientThumbnail(FromClientThumbnailParams{
		Queries: database.Queries, RelPath: "part.stl", FilePath: "/part.stl",
		SourceModTime: modTime, SourceSize: sourceSize, Size: SizeSm,
	})
	if err != nil || !result.Found {
		t.Fatalf("want the stored thumbnail, got %+v, %v", result, err)
	}
	f, err := os.Open(result.CachedPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, format, err := image.DecodeConfig(f); err != nil || format != "jpeg" {
		t.Errorf("got %s (%v), want jpeg", format, err)
	}
	rows, err := database.Queries.ListNearDuplicates(context.Background())
	if err != nil || len(rows) != 0 {
		t.Errorf("want no hashes for a model, got %+v, %v", rows, err)
	}
}

func TestStoreClientThumbnailRejectsWhatIsNotAThumbnail(t *testing.T) {
	writeSource(t, "clip.mov")
	for name, body := range map[string][]byte{
		"garbage":    []byte("nope"),
		"too wide":   clientJPEG(t, 3000, 10),
		"too many B": append(clientJPEG(t, 10, 10), make([]byte, MaxClientThumbnailBytes)...),
	} {
		t.Run(name, func(t *testing.T) {
			err := store(t, StoreClientThumbnailParams{
				Queries: dbtest.NewDB(t).Queries, RelPath: "clip.mov", SkipHash: true,
				Reader: bytes.NewReader(body),
			})
			if !errors.Is(err, ErrInvalidThumbnail) {
				t.Fatalf("want ErrInvalidThumbnail, got %v", err)
			}
		})
	}
}

func TestNeedsClientRender(t *testing.T) {
	t.Parallel()
	for name, want := range map[string]bool{
		"clip.mp4": true, "clip.MOV": true, "IMG.HEIC": true, "a.heif": true,
		"part.stl": true, "part.OBJ": true, "scan.ply": true, "scene.gltf": false,
		"a.jpg": false, "a.png": false, "scan.dng": false, "notes.txt": false,
	} {
		if got := NeedsClientRender(name); got != want {
			t.Errorf("NeedsClientRender(%q) = %v, want %v", name, got, want)
		}
	}
}

// TestClientRenderReason: a codec the device cannot decode and a file that is
// not a video are told apart, and a failure that is neither says nothing
// (#3559).
func TestClientRenderReason(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		err  error
		want string
	}{
		{fmt.Errorf("decode video frame: %w", videos.ErrNoDecoder), ClientRenderUnsupported},
		{fmt.Errorf("keyframe: %w", sprocket.ErrCorrupt), ClientRenderUnreadable},
		{fmt.Errorf("keyframe: %w", sprocket.ErrUnsupportedContainer), ClientRenderUnreadable},
		{fmt.Errorf("keyframe: %w", sprocket.ErrNoVideo), ClientRenderUnreadable},
		{errors.New("heic: no decoder"), ""},
		{nil, ""},
	} {
		if got := ClientRenderReason(tc.err); got != tc.want {
			t.Errorf("ClientRenderReason(%v) = %q, want %q", tc.err, got, tc.want)
		}
	}
}

// TestClientPreviewIsServedAsSent: a stored client preview is found as it
// was uploaded (#4470), and ignored once its file is newer than it.
func TestClientPreviewIsServedAsSent(t *testing.T) {
	_, modTime := writeSource(t, "photo.heic")
	stored, err := StoreClientPreview(StoreClientPreviewParams{
		RelPath: "/photo.heic", SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 1536, 2048)),
	})
	if err != nil {
		t.Fatal(err)
	}
	result, err := FromClientPreview(FromClientPreviewParams{RelPath: "photo.heic", SourceModTime: modTime, SourceSize: sourceSize})
	if err != nil || !result.Found || result.CachedPath != stored {
		t.Fatalf("want the stored preview found under either spelling, got %+v, %v", result, err)
	}
	thumb, err := FromClientThumbnail(FromClientThumbnailParams{
		Queries: dbtest.NewDB(t).Queries, RelPath: "photo.heic", FilePath: "/photo.heic",
		SourceModTime: modTime, SourceSize: sourceSize, Size: SizeSm,
	})
	if err != nil || thumb.Found {
		t.Fatalf("a preview is not a thumbnail, got %+v, %v", thumb, err)
	}
	stale, err := FromClientPreview(FromClientPreviewParams{RelPath: "photo.heic", SourceModTime: modTime.Add(time.Hour), SourceSize: sourceSize})
	if err != nil || stale.Found {
		t.Fatalf("want a stale preview ignored, got %+v, %v", stale, err)
	}
}

func TestStoreClientPreviewRejectsWhatIsNotAPreview(t *testing.T) {
	writeSource(t, "clip.mov")
	var pngBody bytes.Buffer
	if err := png.Encode(&pngBody, image.NewRGBA(image.Rect(0, 0, 10, 10))); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string][]byte{
		"garbage":    []byte("nope"),
		"a png":      pngBody.Bytes(),
		"too wide":   clientJPEG(t, PreviewLongEdge+1, 10),
		"too many B": append(clientJPEG(t, 10, 10), make([]byte, MaxClientPreviewBytes)...),
	} {
		t.Run(name, func(t *testing.T) {
			_, err := StoreClientPreview(StoreClientPreviewParams{RelPath: "clip.mov", Reader: bytes.NewReader(body)})
			if !errors.Is(err, ErrInvalidThumbnail) {
				t.Fatalf("want ErrInvalidThumbnail, got %v", err)
			}
		})
	}
	for _, rel := range []string{"photo.jpg", "part.stl", "notes.txt"} {
		_, err := StoreClientPreview(StoreClientPreviewParams{RelPath: rel, Reader: bytes.NewReader(clientJPEG(t, 10, 10))})
		if !errors.Is(err, ErrNoClientPreview) {
			t.Errorf("%s: want ErrNoClientPreview, got %v", rel, err)
		}
	}
}

func TestTakesClientPreview(t *testing.T) {
	t.Parallel()
	for name, want := range map[string]bool{
		"clip.mp4": true, "IMG.HEIC": true, "a.heif": true,
		"part.stl": false, "a.jpg": false, "scan.dng": false, "notes.txt": false,
	} {
		if got := TakesClientPreview(name); got != want {
			t.Errorf("TakesClientPreview(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestClientThumbnailsStoredOnSharedFilesDirAndLegacyFallback(t *testing.T) {
	// Two instances with separate HOME/data dirs sharing one files/ root via symlink.
	sharedFiles := t.TempDir()
	homeA := t.TempDir()
	homeB := t.TempDir()

	linkFiles := func(home string) {
		t.Helper()
		t.Setenv("HOME", home)
		dataDir := storageutil.GetDataDir()
		if err := os.MkdirAll(dataDir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(sharedFiles, storageutil.ConstructFilesDir(dataDir)); err != nil {
			t.Fatal(err)
		}
	}
	linkFiles(homeA)
	linkFiles(homeB)

	modTime := time.Now().Add(-time.Minute).Truncate(time.Second)
	database := dbtest.NewDB(t)

	// Upload client thumbnail + preview via instance A.
	t.Setenv("HOME", homeA)
	storedThumb, err := StoreClientThumbnail(StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "photo.heic", SkipHash: true,
		SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 400, 300)),
	})
	if err != nil {
		t.Fatalf("StoreClientThumbnail on A: %v", err)
	}
	storedPreview, err := StoreClientPreview(StoreClientPreviewParams{
		RelPath: "photo.heic", SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 1200, 900)),
	})
	if err != nil {
		t.Fatalf("StoreClientPreview on A: %v", err)
	}
	for _, p := range []string{storedThumb, storedPreview} {
		if !strings.Contains(p, storageutil.ClientThumbnailsDirName) {
			t.Errorf("stored path %s not in %s", p, storageutil.ClientThumbnailsDirName)
		}
	}

	// Read both from instance B (different DataDir, same shared files/ symlink).
	t.Setenv("HOME", homeB)
	gotThumb, err := FromClientThumbnail(FromClientThumbnailParams{
		Queries: database.Queries, RelPath: "photo.heic", FilePath: "/photo.heic",
		SourceModTime: modTime, SourceSize: sourceSize, Size: SizeSm,
	})
	if err != nil || !gotThumb.Found {
		t.Fatalf("FromClientThumbnail on B = %+v, %v; want Found=true", gotThumb, err)
	}
	gotPreview, err := FromClientPreview(FromClientPreviewParams{
		RelPath: "photo.heic", SourceModTime: modTime, SourceSize: sourceSize,
	})
	if err != nil || !gotPreview.Found {
		t.Fatalf("FromClientPreview on B = %+v, %v; want Found=true", gotPreview, err)
	}

	// Legacy fallback: a pre-#2968 client thumbnail in <DataDir>/cache/thumbnails is still found.
	t.Setenv("HOME", homeA)
	legacyThumb := legacyClientImagePath("", "legacy.heic", sizeClient, modTime, sourceSize)
	if err := os.MkdirAll(filepath.Dir(legacyThumb), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(legacyThumb, clientJPEG(t, 400, 400), 0o644); err != nil {
		t.Fatal(err)
	}
	legacyPreview := legacyClientImagePath("", "legacy.heic", sizeClientPreview, modTime, sourceSize)
	if err := os.WriteFile(legacyPreview, clientJPEG(t, 1000, 800), 0o644); err != nil {
		t.Fatal(err)
	}

	resThumb, err := FromClientThumbnail(FromClientThumbnailParams{
		Queries: database.Queries, RelPath: "legacy.heic", FilePath: "/legacy.heic",
		SourceModTime: modTime, SourceSize: sourceSize, Size: SizeSm,
	})
	if err != nil || !resThumb.Found {
		t.Fatalf("legacy FromClientThumbnail = %+v, %v; want Found=true", resThumb, err)
	}
	resPreview, err := FromClientPreview(FromClientPreviewParams{
		RelPath: "legacy.heic", SourceModTime: modTime, SourceSize: sourceSize,
	})
	if err != nil || !resPreview.Found {
		t.Fatalf("legacy FromClientPreview = %+v, %v; want Found=true", resPreview, err)
	}

	// Overwriting stores in shared dir and removes legacy copy.
	if _, err := StoreClientThumbnail(StoreClientThumbnailParams{
		Queries: database.Queries, RelPath: "legacy.heic", SkipHash: true,
		SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 400, 400)),
	}); err != nil {
		t.Fatalf("overwrite legacy thumbnail: %v", err)
	}
	if _, err := os.Stat(legacyThumb); !os.IsNotExist(err) {
		t.Error("legacy client thumbnail was not removed on overwrite")
	}
	if _, err := StoreClientPreview(StoreClientPreviewParams{
		RelPath: "legacy.heic", SourceModTime: modTime, SourceSize: sourceSize,
		Reader: bytes.NewReader(clientJPEG(t, 1000, 800)),
	}); err != nil {
		t.Fatalf("overwrite legacy preview: %v", err)
	}
	if _, err := os.Stat(legacyPreview); !os.IsNotExist(err) {
		t.Error("legacy client preview was not removed on overwrite")
	}
}
