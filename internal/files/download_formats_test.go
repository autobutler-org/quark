package files_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// A ?format=jpeg download of a HEIC or HEIF serves the stored bytes: the client
// makes a JPEG copy itself, with the photo's EXIF (#4188). Any other image is
// converted.
func TestOpenVFSDownload_ServesHEICAsStored(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	fsys := vfstest.NewMemVFS("files")
	cases := map[string]struct {
		contentType string
		want        files.DownloadKind
	}{
		"IMG_1.HEIC": {"image/heic", files.DownloadContents},
		"IMG_2.heif": {"image/heif", files.DownloadContents},
		"scan.tiff":  {"image/tiff", files.DownloadJPEG},
	}
	for name, tc := range cases {
		if err := fsys.Write(ctx, name, strings.NewReader("x"), vfs.WriteOptions{ContentType: tc.contentType}); err != nil {
			t.Fatal(err)
		}
		got, err := files.OpenVFSDownload(files.OpenVFSDownloadParams{Ctx: ctx, FS: fsys, FilePath: name, WantsJPEG: true})
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got.Kind != tc.want {
			t.Errorf("%s: kind = %s, want %s", name, got.Kind, tc.want)
		}
		if tc.want == files.DownloadContents && (got.FileName != name || got.ContentType != tc.contentType) {
			t.Errorf("%s: served as %s (%s), want it as stored", name, got.FileName, got.ContentType)
		}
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
	put(0, 1)
	put(2, 2)
	put(4999, 18)
	put(1, 3)
	put(1, 1)
	put(1, 1)
	out := []byte{0xFF, 0x0A}
	for n := (pos + 7) / 8; n > 0; n-- {
		out = append(out, byte(bits))
		bits >>= 8
	}
	return out
}

// TestDownloadFile_JXL verifies a JPEG XL photo converts to an upright JPEG
// via ?format=jpeg, and one over the 24 MP decode cap is refused with 422
// before pixel decoding so the client can fall back to the original (#4653).
func TestDownloadFile_JXL(t *testing.T) {
	t.Parallel()
	corpusDir := filepath.Join("..", "photos", "testdata", "formats", "jxl")
	upright, err := os.ReadFile(filepath.Join(corpusDir, "photo.jxl"))
	if err != nil {
		t.Fatal(err)
	}
	rotated, err := os.ReadFile(filepath.Join(corpusDir, "orientation-6.jxl"))
	if err != nil {
		t.Fatal(err)
	}

	engine, dir := uploadTargets[0].engine(t)
	for name, data := range map[string][]byte{
		"photo.jxl":         upright,
		"orientation-6.jxl": rotated,
		"huge.jxl":          oversizeJXLHeader(),
	} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}

	for _, name := range []string{"photo.jxl", "orientation-6.jxl"} {
		w := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath="+name+"&format=jpeg", nil, "")
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
			t.Fatalf("%s: got %d %q: %s", name, w.Code, w.Header().Get("Content-Type"), w.Body.String())
		}
		cfg, err := jpeg.DecodeConfig(w.Body)
		if err != nil || cfg.Width != 320 || cfg.Height != 212 {
			t.Errorf("%s: got %dx%d (%v), want 320x212 upright JPEG", name, cfg.Width, cfg.Height, err)
		}
	}

	w := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath=huge.jxl&format=jpeg", nil, "")
	if w.Code != http.StatusUnprocessableEntity {
		t.Errorf("huge.jxl: got %d, want 422: %s", w.Code, w.Body.String())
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

// With nothing on PATH, a RAW comes back as JPEG from the preview it carries:
// as its own bytes when it is upright, turned and re-encoded when it is not,
// on the internal drive and on a device alike (#4198). One with no preview
// fails as it always has, naming the converter it lacks.
func TestDownloadFile_RawAsJPEGWithoutTools(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	var preview bytes.Buffer
	if err := jpeg.Encode(&preview, image.NewRGBA(image.Rect(0, 0, 16, 12)), nil); err != nil {
		t.Fatal(err)
	}
	for _, target := range uploadTargets {
		t.Run(target.name, func(t *testing.T) {
			engine, dir := target.engine(t)
			for name, data := range map[string][]byte{
				"upright.cr2": rawWithPreview(preview.Bytes(), 1),
				"turned.nef":  rawWithPreview(preview.Bytes(), 6),
				"bare.dng":    []byte("a RAW with no preview in it at all"),
			} {
				if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
					t.Fatal(err)
				}
			}

			w := doRequest(engine, http.MethodGet, target.on("/api/v1/files/download?filePath=upright.cr2&format=jpeg"), nil, "")
			if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
				t.Fatalf("upright: got %d %q: %s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
			}
			if !bytes.Equal(w.Body.Bytes(), preview.Bytes()) {
				t.Errorf("upright: body is %d bytes, want the %d-byte preview as it is", w.Body.Len(), preview.Len())
			}
			if cd := w.Header().Get("Content-Disposition"); !strings.Contains(cd, "upright.jpg") {
				t.Errorf("upright: Content-Disposition = %q, want upright.jpg", cd)
			}

			w = doRequest(engine, http.MethodGet, target.on("/api/v1/files/download?filePath=turned.nef&format=jpeg"), nil, "")
			if w.Code != http.StatusOK {
				t.Fatalf("turned: got %d: %s", w.Code, w.Body.String())
			}
			cfg, err := jpeg.DecodeConfig(w.Body)
			if err != nil || cfg.Width != 12 || cfg.Height != 16 {
				t.Errorf("turned: got %dx%d (%v), want 12x16", cfg.Width, cfg.Height, err)
			}

			w = doRequest(engine, http.MethodGet, target.on("/api/v1/files/download?filePath=bare.dng&format=jpeg"), nil, "")
			if w.Code == http.StatusOK || !strings.Contains(w.Body.String(), "no RAW converter available") {
				t.Errorf("bare: got %d %s, want the missing-converter error", w.Code, w.Body.String())
			}
		})
	}
}

func meanJPEGLuma(t *testing.T, data []byte) float64 {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode JPEG: %v", err)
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

// TestDownloadFile_RawAsJPEGAppliesSavedRecipe verifies ?format=jpeg develops
// a RAW photo with its saved non-destructive RawDevelopRecipe rather than
// streaming the unmodified embedded preview (#6028).
func TestDownloadFile_RawAsJPEGAppliesSavedRecipe(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	src := image.NewRGBA(image.Rect(0, 0, 24, 16))
	for y := range 16 {
		for x := range 24 {
			src.SetRGBA(x, y, color.RGBA{R: 70, G: 70, B: 70, A: 255})
		}
	}
	var preview bytes.Buffer
	if err := jpeg.Encode(&preview, src, &jpeg.Options{Quality: 92}); err != nil {
		t.Fatal(err)
	}

	engine, dir := uploadTargets[0].engine(t)
	if err := os.WriteFile(filepath.Join(dir, "upright.cr2"), rawWithPreview(preview.Bytes(), 1), 0o644); err != nil {
		t.Fatal(err)
	}

	wBase := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath=upright.cr2&format=jpeg", nil, "")
	if wBase.Code != http.StatusOK {
		t.Fatalf("baseline download: %d %s", wBase.Code, wBase.Body.String())
	}
	baseLuma := meanJPEGLuma(t, wBase.Body.Bytes())

	fsys, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	store := photos.NewEditStore()
	if _, err := store.WriteRawDevelop(
		context.Background(), fsys, nil, "", "upright.cr2",
		photos.RawDevelopRecipe{Exposure: 1.25},
	); err != nil {
		t.Fatalf("WriteRawDevelop: %v", err)
	}

	wBright := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath=upright.cr2&format=jpeg", nil, "")
	if wBright.Code != http.StatusOK {
		t.Fatalf("developed download: %d %s", wBright.Code, wBright.Body.String())
	}
	brightLuma := meanJPEGLuma(t, wBright.Body.Bytes())
	if brightLuma <= baseLuma+15 {
		t.Fatalf("?format=jpeg did not apply saved RAW recipe: base=%.1f bright=%.1f", baseLuma, brightLuma)
	}
}

// headHarness is the files router behind the production auth middleware,
// signed in as bob, who can read shared/ and nothing else (#4901).
type headHarness struct {
	engine *gin.Engine
	token  string
}

func newHeadHarness(t *testing.T) headHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-pass-1!", nil)
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pass-1!")
	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)
	login, err := authutil.Login(context.Background(), database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pass-1!"),
	})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}

	store := testkit.NewTempStorage(t)
	for rel, body := range map[string]string{
		"shared/doc.pdf":     "%PDF-1.7 shared",
		"private/doc.pdf":    "%PDF-1.7 private",
		"shared/album/a.txt": "a",
	} {
		full := filepath.Join(store.FilesPath, rel)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database, DownloadTokens: tokens},
		files.NewRouter(files.Deps{
			Database:       database,
			DownloadTokens: tokens,
			EventBus:       eventbus.New(),
			Storage:        store.Service,
			UploadSessions: newTestSessionStore(store.MountPoint),
			VFSRegistry:    store.Registry,
		}))
	return headHarness{engine: engine, token: login.SessionToken}
}

func (h headHarness) do(method, target string, bearer bool) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, nil)
	if bearer {
		req.Header.Set("Authorization", "Bearer "+h.token)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func downloadURL(filePath string) string {
	return "/api/v1/files/download?filePath=" + url.QueryEscape(filePath)
}

// TestDownloadHead_SendsTheHeadersOfAGet verifies HEAD answers what GET does
// for a file, headers and no body, which pdfrx needs to read a PDF in ranges
// in a browser (#4901).
func TestDownloadHead_SendsTheHeadersOfAGet(t *testing.T) {
	t.Parallel()
	h := newHeadHarness(t)
	get := h.do(http.MethodGet, downloadURL("shared/doc.pdf"), true)
	head := h.do(http.MethodHead, downloadURL("shared/doc.pdf"), true)

	if get.Code != http.StatusOK || head.Code != http.StatusOK {
		t.Fatalf("GET %d, HEAD %d; want 200 for both: %s", get.Code, head.Code, head.Body.String())
	}
	if head.Body.Len() != 0 {
		t.Errorf("HEAD body = %q, want empty", head.Body.String())
	}
	if got, want := head.Header().Get("Content-Length"), strconv.Itoa(len("%PDF-1.7 shared")); got != want {
		t.Errorf("Content-Length = %q, want %q", got, want)
	}
	for _, name := range []string{"Content-Length", "Content-Type", "Accept-Ranges", "Last-Modified", "Content-Disposition", "Cache-Control"} {
		if head.Header().Get(name) == "" {
			t.Errorf("HEAD has no %s", name)
		}
		if got, want := head.Header().Get(name), get.Header().Get(name); got != want {
			t.Errorf("%s: HEAD %q, GET %q", name, got, want)
		}
	}
}

// TestDownloadHead_FolderDoesNotZip verifies a folder's HEAD names the zip
// a GET would send without building it.
func TestDownloadHead_FolderDoesNotZip(t *testing.T) {
	t.Parallel()
	h := newHeadHarness(t)
	w := h.do(http.MethodHead, downloadURL("shared/album"), true)
	if w.Code != http.StatusOK {
		t.Fatalf("HEAD folder = %d, want 200: %s", w.Code, w.Body.String())
	}
	if w.Body.Len() != 0 {
		t.Errorf("HEAD body has %d bytes, want none", w.Body.Len())
	}
	if got, want := w.Header().Get("Content-Disposition"), `attachment; filename="album.zip"`; got != want {
		t.Errorf("Content-Disposition = %q, want %q", got, want)
	}
}

// TestDownloadHead_AuthenticatesAsGetDoes verifies HEAD takes the same
// credentials as GET and refuses what GET refuses.
func TestDownloadHead_AuthenticatesAsGetDoes(t *testing.T) {
	t.Parallel()
	h := newHeadHarness(t)
	for _, tc := range []struct {
		name   string
		target string
		bearer bool
	}{
		{"no credentials", downloadURL("shared/doc.pdf"), false},
		{"query token", downloadURL("shared/doc.pdf") + "&token=" + url.QueryEscape(h.token), false},
		{"unreadable path", downloadURL("private/doc.pdf"), true},
		{"missing path", downloadURL("shared/none.pdf"), true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			get := h.do(http.MethodGet, tc.target, tc.bearer)
			head := h.do(http.MethodHead, tc.target, tc.bearer)
			if head.Code != get.Code {
				t.Errorf("HEAD = %d, GET = %d; want the same", head.Code, get.Code)
			}
		})
	}
	if w := h.do(http.MethodHead, downloadURL("private/doc.pdf"), true); w.Code != http.StatusNotFound {
		t.Errorf("HEAD of an unreadable path = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodHead, downloadURL("shared/doc.pdf"), false); w.Code != http.StatusUnauthorized {
		t.Errorf("HEAD with no credentials = %d, want 401", w.Code)
	}
}

// TestDownloadHead_LeavesTheDownloadToken verifies a HEAD authenticated by a
// download token leaves it for the GET that follows.
func TestDownloadHead_LeavesTheDownloadToken(t *testing.T) {
	t.Parallel()
	h := newHeadHarness(t)
	for _, path := range []string{"shared/doc.pdf", "shared/album"} {
		t.Run(path, func(t *testing.T) {
			w := h.do(http.MethodPost, "/api/v1/files/download-token?filePath="+url.QueryEscape(path), true)
			if w.Code != http.StatusOK {
				t.Fatalf("download-token = %d: %s", w.Code, w.Body.String())
			}
			var body struct {
				Token string `json:"token"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			target := downloadURL(path) + "&downloadToken=" + url.QueryEscape(body.Token)

			if w := h.do(http.MethodHead, target, false); w.Code != http.StatusOK {
				t.Fatalf("HEAD = %d, want 200: %s", w.Code, w.Body.String())
			}
			get := h.do(http.MethodGet, target, false)
			if get.Code != http.StatusOK {
				t.Fatalf("GET after HEAD = %d, want 200: %s", get.Code, get.Body.String())
			}
			if get.Body.Len() == 0 {
				t.Error("GET after HEAD sent no body")
			}
		})
	}
}
