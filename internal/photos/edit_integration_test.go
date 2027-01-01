package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/bep/imagemeta"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// editedJPEG is a rendered edit: a JPEG that differs from the harness's.
func editedJPEG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 8, 8))
	img.Set(3, 3, color.RGBA{R: 200, A: 255})
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func (h photoHarness) fileSHA(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// saveEdit posts a rendered edit and returns the response and the path it
// reports.
func (h photoHarness) saveEdit(rel, mode, destDir string, content []byte) (*httptest.ResponseRecorder, string) {
	q := url.Values{"relPath": {rel}, "mode": {mode}}
	if destDir != "" {
		q.Set("destDir", destDir)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/photos/edit?"+q.Encode(), bytes.NewReader(content))
	req.Header.Set("Content-Type", "application/octet-stream")
	h.engine.ServeHTTP(w, req)
	var body struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return w, body.RelPath
}

func (h photoHarness) metadata(t *testing.T, rel string) photos.PhotoMetadataJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+url.QueryEscape(rel), "")
	var meta photos.PhotoMetadataJSON
	if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil || w.Code != http.StatusOK {
		t.Fatalf("metadata %s = %d %s: %v", rel, w.Code, w.Body.String(), err)
	}
	return meta
}

// The ticket's acceptance criteria, over HTTP as a non-admin who owns the
// folder: Save shows the edit and Revert restores the original's SHA-256, the
// original downloads meanwhile, and album membership and the favorite survive
// both.
func TestPhotoEdit_SaveThenRevert(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if err := h.database.Queries.AddFavorite(ctx, db.AddFavoriteParams{UserID: h.userID, RelPath: rel}); err != nil {
		t.Fatal(err)
	}
	album, err := h.database.Queries.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trip", UserID: h.userID})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.ID, RelPath: rel}); err != nil {
		t.Fatal(err)
	}
	kept := func(when string) {
		t.Helper()
		meta := h.metadata(t, rel)
		if !meta.IsFavorite {
			t.Errorf("%s: the photo lost its favorite", when)
		}
		if len(meta.Albums) != 1 || meta.Albums[0].ID != album.ID {
			t.Errorf("%s: albums = %+v, want the one album", when, meta.Albums)
		}
	}

	original := h.fileSHA(t, rel)
	if got := h.metadata(t, rel).OriginalPath; got != "" {
		t.Fatalf("an unedited photo reports an original at %q", got)
	}
	edit := editedJPEG(t)
	w, saved := h.saveEdit(rel, "replace", "", edit)
	if w.Code != http.StatusOK || saved != rel {
		t.Fatalf("save = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	editSum := sha256.Sum256(edit)
	if h.fileSHA(t, rel) != hex.EncodeToString(editSum[:]) {
		t.Fatal("the photo does not hold the edit after Save")
	}
	kept("after Save")

	// The original is out of sight, and still downloads.
	originalPath := h.metadata(t, rel).OriginalPath
	if want := "shared/" + storageutil.OriginalsDirName + "/a.jpg"; originalPath != want {
		t.Fatalf("originalPath = %q, want %q", originalPath, want)
	}
	if _, total := h.total(t); total != 2 {
		t.Errorf("the library lists %d photos, want the two shared ones and no kept original", total)
	}
	dl := h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(originalPath), "")
	dlSum := sha256.Sum256(dl.Body.Bytes())
	if dl.Code != http.StatusOK || hex.EncodeToString(dlSum[:]) != original {
		t.Fatalf("download original = %d, and its SHA-256 matches the original: %t", dl.Code, hex.EncodeToString(dlSum[:]) == original)
	}

	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if got := h.metadata(t, rel).OriginalPath; got != "" {
		t.Errorf("a reverted photo still reports an original at %q", got)
	}
	kept("after Revert")
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusConflict {
		t.Errorf("a second revert = %d, want 409", w.Code)
	}
}

// Save as copy: the original's SHA-256 is unchanged, a new file holds the
// edit, and the copy is in no album.
func TestPhotoEdit_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)
	edit := editedJPEG(t)
	editSum := sha256.Sum256(edit)

	w, copyPath := h.saveEdit(rel, "copy", "", edit)
	if w.Code != http.StatusOK || copyPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d %s, path %q", w.Code, w.Body.String(), copyPath)
	}
	if _, second := h.saveEdit(rel, "copy", "", edit); second != "shared/a (edited) (1).jpg" {
		t.Errorf("a second copy landed at %q", second)
	}
	if _, picked := h.saveEdit(rel, "copy", "shared/sub", edit); picked != "shared/sub/a (edited).jpg" {
		t.Errorf("a copy to a picked folder landed at %q", picked)
	}
	if h.fileSHA(t, copyPath) != hex.EncodeToString(editSum[:]) {
		t.Error("the copy does not hold the edit")
	}
	if h.fileSHA(t, rel) != original {
		t.Error("Save as copy changed the original's SHA-256")
	}
	meta := h.metadata(t, copyPath)
	if meta.OriginalPath != "" || len(meta.Albums) != 0 || meta.IsFavorite {
		t.Errorf("the copy carries state of its own: %+v", meta)
	}
	if got := h.level(t, copyPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}
}

func TestPhotoEdit_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	edit := editedJPEG(t)
	var pngEdit bytes.Buffer
	if err := png.Encode(&pngEdit, image.NewRGBA(image.Rect(0, 0, 4, 4))); err != nil {
		t.Fatal(err)
	}

	// As an admin: what the content and the request can get wrong.
	for _, tc := range []struct {
		name, rel, mode string
		content         []byte
		want            int
	}{
		{"no mode", "shared/a.jpg", "", edit, http.StatusBadRequest},
		{"an unknown mode", "shared/a.jpg", "overwrite", edit, http.StatusBadRequest},
		{"a png over a jpeg", "shared/a.jpg", "replace", pngEdit.Bytes(), http.StatusUnprocessableEntity},
		{"not an image", "shared/a.jpg", "replace", []byte("hello"), http.StatusUnsupportedMediaType},
		{"not an image, as a copy", "shared/a.jpg", "copy", []byte("hello"), http.StatusUnsupportedMediaType},
		{"a missing photo", "shared/gone.jpg", "replace", edit, http.StatusNotFound},
		{"a kept original", "shared/" + storageutil.OriginalsDirName + "/a.jpg", "replace", edit, http.StatusBadRequest},
	} {
		if w, _ := h.saveEdit(tc.rel, tc.mode, "", tc.content); w.Code != tc.want {
			t.Errorf("%s = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if w, p := h.saveEdit("shared/a.jpg", "copy", "", pngEdit.Bytes()); w.Code != http.StatusOK || p != "shared/a (edited).png" {
		t.Errorf("a png copy of a jpeg = %d at %q, want 200 at shared/a (edited).png", w.Code, p)
	}

	// As someone who may only read the folder.
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "mine", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	before := h.fileSHA(t, "shared/a.jpg")
	if w, _ := h.saveEdit("shared/a.jpg", "replace", "", edit); w.Code != http.StatusForbidden {
		t.Errorf("save over a read-only photo = %d, want 403", w.Code)
	}
	if w, _ := h.saveEdit("shared/a.jpg", "copy", "", edit); w.Code != http.StatusForbidden {
		t.Errorf("copy beside a read-only photo = %d, want 403", w.Code)
	}
	if w, p := h.saveEdit("shared/a.jpg", "copy", "mine", edit); w.Code != http.StatusOK || p != "mine/a (edited).jpg" {
		t.Errorf("copy of a read-only photo into my folder = %d at %q", w.Code, p)
	}
	if w, _ := h.saveEdit("private/c.jpg", "replace", "", edit); w.Code != http.StatusNotFound {
		t.Errorf("save over a photo I cannot see = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"shared/a.jpg"}`); w.Code != http.StatusForbidden {
		t.Errorf("revert of a read-only photo = %d, want 403", w.Code)
	}
	if h.fileSHA(t, "shared/a.jpg") != before {
		t.Error("a refused edit changed the photo")
	}
}

// adjustBody is a request to POST /photos/edit/adjust or its preview.
func adjustBody(t *testing.T, fields map[string]any) string {
	t.Helper()
	b, err := json.Marshal(fields)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// meanGray is the average of a decoded image's red channel, which for the
// harness's gray photos is its brightness.
func meanGray(t *testing.T, data []byte) (float64, image.Rectangle) {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	b := img.Bounds()
	sum := 0.0
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r, _, _, _ := img.At(x, y).RGBA()
			sum += float64(r >> 8)
		}
	}
	return sum / float64(b.Dx()*b.Dy()), b
}

// Preview draws the adjustment, Save writes it over the photo, Revert
// restores the original's SHA-256, and Save as copy leaves it alone.
func TestPhotoAdjust_PreviewSaveRevertAndCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)
	lift := map[string]any{"blacks": 1}

	w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 4, "adjustments": lift,
	}))
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("preview = %d %q %s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
	// The harness's photo is black; blacks 1 lifts it to 38.
	if gray, bounds := meanGray(t, w.Body.Bytes()); gray < 33 || gray > 43 || bounds.Dx() != 4 {
		t.Fatalf("preview is %v at gray %.1f, want 4 wide at about 38", bounds, gray)
	}
	// A curve that starts at 0.5 makes black mid gray.
	w = h.do(http.MethodPost, "/api/v1/photos/edit/adjust/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 4, "adjustments": map[string]any{
			"curves": map[string]any{"rgb": []map[string]float64{{"x": 0, "y": 0.5}, {"x": 1, "y": 1}}},
		},
	}))
	if gray, _ := meanGray(t, w.Body.Bytes()); w.Code != http.StatusOK || gray < 123 || gray > 133 {
		t.Fatalf("curve preview = %d at gray %.1f, want about 128", w.Code, gray)
	}

	w = h.do(http.MethodPost, "/api/v1/photos/edit/adjust", adjustBody(t, map[string]any{
		"relPath": rel, "mode": "copy", "adjustments": lift,
	}))
	var saved struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &saved)
	if w.Code != http.StatusOK || saved.RelPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the original's SHA-256")
	}
	if got := h.level(t, saved.RelPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}

	w = h.do(http.MethodPost, "/api/v1/photos/edit/adjust", adjustBody(t, map[string]any{
		"relPath": rel, "mode": "replace", "adjustments": lift,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) == original {
		t.Fatal("Save did not change the photo")
	}
	meta := h.metadata(t, rel)
	if meta.OriginalPath == "" {
		t.Fatal("Save kept no original")
	}
	// The save recorded what it rendered, for Copy edits after a reload
	// (#4656). The copy saved earlier recorded nothing.
	if meta.EditAdjustments == nil || meta.EditAdjustments.Blacks != 1 {
		t.Fatalf("editAdjustments after the save = %+v, want blacks 1", meta.EditAdjustments)
	}
	if got := h.metadata(t, saved.RelPath).EditAdjustments; got != nil {
		t.Errorf("the copy reports editAdjustments %+v", got)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if got := h.metadata(t, rel).EditAdjustments; got != nil {
		t.Errorf("editAdjustments after the revert = %+v, want none", got)
	}
}

// seventeenPoints is a curve of one point more than the Quark takes.
func seventeenPoints() []map[string]float64 {
	pts := make([]map[string]float64, 17)
	for i := range pts {
		pts[i] = map[string]float64{"x": float64(i) / 16, "y": float64(i) / 16}
	}
	return pts
}

func TestPhotoAdjust_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	for _, tc := range []struct {
		name, path string
		body       map[string]any
		want       int
	}{
		{"nothing to apply", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "replace"}, http.StatusBadRequest},
		{"out of range", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "adjustments": map[string]any{"tint": 2}}, http.StatusBadRequest},
		{"no mode", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"tint": 1}}, http.StatusBadRequest},
		{"missing photo", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/none.jpg", "mode": "replace", "adjustments": map[string]any{"tint": 1}}, http.StatusNotFound},
		{"preview out of range", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"shadows": -3}}, http.StatusBadRequest},
		{"preview of a folder", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared"}, http.StatusNotFound},
		{"black above white", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"levels": map[string]any{"red": map[string]any{"black": 0.8, "white": 0.2, "gamma": 1}},
		}}, http.StatusBadRequest},
		{"curve x not rising", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "copy", "adjustments": map[string]any{
			"curves": map[string]any{"rgb": []map[string]float64{{"x": 0, "y": 0}, {"x": 0.6, "y": 0.5}, {"x": 0.4, "y": 0.7}, {"x": 1, "y": 1}}},
		}}, http.StatusBadRequest},
		{"curve of 17 points", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"curves": map[string]any{"blue": seventeenPoints()},
		}}, http.StatusBadRequest},
		{"color band out of range", "/api/v1/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "copy", "adjustments": map[string]any{
			"hsl": map[string]any{"aqua": map[string]any{"hue": 0, "saturation": 1.5, "luminance": 0}},
		}}, http.StatusBadRequest},
		{"sharpening below 0", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"sharpenAmount": -0.5}}, http.StatusBadRequest},
		{"detail and effects", "/api/v1/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"sharpenAmount": 0.5, "noiseLuminance": 0.5, "noiseColor": 0.5, "clarity": -0.3, "vignetteAmount": -0.4, "grainAmount": 0.2,
		}}, http.StatusOK},
	} {
		if w := h.do(http.MethodPost, tc.path, adjustBody(t, tc.body)); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}

	// A non-admin with read only: the preview is theirs, a save over the
	// photo is not, and a photo outside their grants does not exist.
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	tint := map[string]any{"tint": 1}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/preview", adjustBody(t, map[string]any{"relPath": "shared/a.jpg", "adjustments": tint})); w.Code != http.StatusOK {
		t.Errorf("read-only preview = %d, want 200", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust", adjustBody(t, map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "adjustments": tint})); w.Code != http.StatusForbidden {
		t.Errorf("read-only save = %d, want 403", w.Code)
	}
	for _, path := range []string{"/api/v1/photos/edit/adjust/preview", "/api/v1/photos/edit/adjust"} {
		if w := h.do(http.MethodPost, path, adjustBody(t, map[string]any{"relPath": "private/c.jpg", "mode": "copy", "adjustments": tint})); w.Code != http.StatusNotFound {
			t.Errorf("%s on a photo outside the grants = %d, want 404", path, w.Code)
		}
	}
}

// autoAdjust asks for a photo's auto-fix adjustments.
func (h photoHarness) autoAdjust(t *testing.T, rel string) (int, photos.Adjustments) {
	t.Helper()
	w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/auto", adjustBody(t, map[string]any{"relPath": rel}))
	var body struct {
		Adjustments photos.Adjustments `json:"adjustments"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return w.Code, body.Adjustments
}

// Auto-fix reads the photo and answers with levels, saving nothing: a blue
// cast gets a lower blue gamma, a black photo nothing, and a photo the
// caller cannot read is not found (#4197).
func TestPhotoAutoFix_Endpoint(t *testing.T) {
	h := newPhotoHarness(t)
	img := image.NewRGBA(image.Rect(0, 0, 60, 40))
	for y := range 40 {
		for x := range 60 {
			v := uint8(40 + x)
			img.SetRGBA(x, y, color.RGBA{R: v, G: v + 5, B: v + 30, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	h.put(t, "shared/blue.png", buf.Bytes())
	before := h.fileSHA(t, "shared/blue.png")

	code, adj := h.autoAdjust(t, "shared/blue.png")
	if code != http.StatusOK || adj.Levels.RGB == nil || adj.Levels.Blue == nil || adj.Levels.Blue.Gamma >= 1 {
		t.Fatalf("auto = %d %+v; want RGB levels and a blue gamma below 1", code, adj)
	}
	if _, again := h.autoAdjust(t, "shared/blue.png"); !reflect.DeepEqual(again, adj) {
		t.Fatalf("auto = %+v, then %+v", adj, again)
	}
	if h.fileSHA(t, "shared/blue.png") != before {
		t.Fatal("auto-fix changed the photo")
	}
	if code, adj := h.autoAdjust(t, "shared/a.jpg"); code != http.StatusOK || !adj.IsIdentity() {
		t.Fatalf("auto on black = %d %+v; want nothing", code, adj)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	if code, _ := h.autoAdjust(t, "private/c.jpg"); code != http.StatusNotFound {
		t.Fatalf("auto without access = %d, want 404", code)
	}
	if code, _ := h.autoAdjust(t, ""); code != http.StatusBadRequest {
		t.Fatalf("auto with no path = %d, want 400", code)
	}
}

// Paste edits onto 50 photos is one job that gives all 50 the same edit;
// each keeps its original byte for byte and reverts on its own (#4197).
func TestPhotoPasteEdits_FiftyPhotos(t *testing.T) {
	h := newPhotoHarness(t)
	queue := h.deps.JobQueue
	queue.Register(jobutil.RegisterParams{
		Kind: photos.ApplyKind,
		Handler: photos.NewApplyHandler(photos.NewApplyHandlerParams{
			Database: h.database, Storage: h.deps.Storage, Registry: h.deps.VFSRegistry,
			EventBus: h.deps.EventBus, Edits: photos.NewEditStore(),
		}),
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go queue.Run(ctx)

	const count = 50
	sums := map[string]string{}
	var targets []map[string]string
	for i := range count {
		rel := fmt.Sprintf("shared/paste/%02d.jpg", i)
		h.writeJPEG(t, rel)
		sums[rel] = h.fileSHA(t, rel)
		targets = append(targets, map[string]string{"relPath": rel})
	}
	edit := map[string]any{"blacks": 1, "levels": map[string]any{"rgb": map[string]float64{"black": 0, "white": 0.9, "gamma": 1.2}}}
	w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": targets, "mode": "replace", "adjustments": edit,
	}))
	if w.Code != http.StatusAccepted {
		t.Fatalf("paste = %d %s", w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &queued)

	deadline := time.Now().Add(60 * time.Second)
	var job jobutil.Job
	for {
		got, err := queue.Get(ctx, jobutil.GetParams{ID: queued.JobID})
		if err != nil {
			t.Fatal(err)
		}
		job = got.Job
		if job.Status != jobutil.StatusPending && job.Status != jobutil.StatusRunning {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("job still %s", job.Status)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if job.Status != jobutil.StatusCompleted || job.Progress != 1 || job.Name != "Edit 50 photos" {
		t.Fatalf("job = %+v", job)
	}

	// The photos all started the same, so the same edit gives each the same
	// bytes; and each original is kept as it was.
	var edited string
	for rel, sum := range sums {
		got := h.fileSHA(t, rel)
		if got == sum {
			t.Fatalf("%s was not edited", rel)
		}
		if edited == "" {
			edited = got
		} else if got != edited {
			t.Fatalf("%s came out different from the others", rel)
		}
		if h.fileSHA(t, photos.OriginalPath(rel)) != sum {
			t.Fatalf("%s's kept original differs from the photo before the paste", rel)
		}
	}
	// A pasted photo records the pasted adjustments as its own (#4656), so
	// its edits can be copied on again.
	if got := h.metadata(t, "shared/paste/00.jpg").EditAdjustments; got == nil || got.Blacks != 1 ||
		got.Levels.RGB == nil || got.Levels.RGB.Gamma != 1.2 {
		t.Fatalf("a pasted photo's editAdjustments = %+v, want the pasted edit", got)
	}

	// Each reverts on its own: one at a time, the rest stay edited.
	for i := range count {
		rel := fmt.Sprintf("shared/paste/%02d.jpg", i)
		if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
			t.Fatalf("revert %s = %d %s", rel, w.Code, w.Body.String())
		}
		if h.fileSHA(t, rel) != sums[rel] {
			t.Fatalf("%s reverted to different bytes than its original", rel)
		}
		if i+1 < count {
			next := fmt.Sprintf("shared/paste/%02d.jpg", i+1)
			if h.fileSHA(t, next) != edited {
				t.Fatalf("reverting %s reverted %s too", rel, next)
			}
		}
	}
}

// saveGeometry posts a geometry edit and returns the response and the path
// it reports.
func (h photoHarness) saveGeometry(t *testing.T, body map[string]any) (int, string) {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v1/photos/edit/geometry", string(raw))
	var resp struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	return w.Code, resp.RelPath
}

func (h photoHarness) imageSize(t *testing.T, rel string) image.Point {
	t.Helper()
	f, err := os.Open(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	cfg, err := jpeg.DecodeConfig(f)
	if err != nil {
		t.Fatal(err)
	}
	return image.Pt(cfg.Width, cfg.Height)
}

// The Quark renders a geometry edit and finishes it the way every edit
// finishes: Save keeps the original for Revert, which restores its SHA-256,
// and Save as copy leaves the original alone.
func TestPhotoGeometry_SaveCopyAndRevert(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	code, copyPath := h.saveGeometry(t, map[string]any{
		"relPath": rel, "mode": "copy",
		"geometry": map[string]any{"distortion": 1, "cropToClean": true},
	})
	if code != http.StatusOK || copyPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d at %q", code, copyPath)
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the original")
	}
	if size := h.imageSize(t, copyPath); size.X >= 8 && size.Y >= 8 {
		t.Errorf("the cropped copy is %v, no smaller than the 8x8 photo", size)
	}
	if got := h.level(t, copyPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}

	code, saved := h.saveGeometry(t, map[string]any{
		"relPath": rel, "mode": "replace",
		"geometry": map[string]any{
			"corners": []map[string]float64{{"x": 0.1, "y": 0}, {"x": 0.9, "y": 0.1}, {"x": 1, "y": 1}, {"x": 0, "y": 0.9}},
		},
	})
	if code != http.StatusOK || saved != rel {
		t.Fatalf("save = %d at %q", code, saved)
	}
	if h.fileSHA(t, rel) == original {
		t.Fatal("the photo does not hold the edit after Save")
	}
	if h.metadata(t, rel).OriginalPath == "" {
		t.Fatal("Save kept no original")
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Error("the reverted photo's SHA-256 differs from the original's")
	}
}

func TestPhotoGeometry_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	lens := map[string]any{"distortion": 0.5}
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "IMG.heic"), []byte("\x00\x00\x00\x18ftyp\x00heic"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		body map[string]any
		want int
	}{
		{"no mode", map[string]any{"relPath": "shared/a.jpg"}, http.StatusBadRequest},
		{"an unknown mode", map[string]any{"relPath": "shared/a.jpg", "mode": "overwrite"}, http.StatusBadRequest},
		{"a slider past its end", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace", "geometry": map[string]any{"vertical": 3},
		}, http.StatusBadRequest},
		{"three corners", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace",
			"geometry": map[string]any{"corners": []map[string]float64{{"x": 0, "y": 0}, {"x": 1, "y": 0}, {"x": 1, "y": 1}}},
		}, http.StatusBadRequest},
		{"nothing to apply", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace", "geometry": map[string]any{"cropToClean": true},
		}, http.StatusBadRequest},
		{"a missing photo", map[string]any{
			"relPath": "shared/gone.jpg", "mode": "replace", "geometry": lens,
		}, http.StatusNotFound},
		{"a HEIC", map[string]any{"relPath": "shared/IMG.heic", "mode": "copy", "geometry": lens}, http.StatusUnsupportedMediaType},
	} {
		if code, _ := h.saveGeometry(t, tc.body); code != tc.want {
			t.Errorf("%s = %d, want %d", tc.name, code, tc.want)
		}
	}

	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	before := h.fileSHA(t, "shared/a.jpg")
	if code, _ := h.saveGeometry(t, map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "geometry": lens}); code != http.StatusForbidden {
		t.Errorf("save over a read-only photo = %d, want 403", code)
	}
	if code, _ := h.saveGeometry(t, map[string]any{"relPath": "private/c.jpg", "mode": "copy", "geometry": lens}); code != http.StatusNotFound {
		t.Errorf("copy of a photo I cannot see = %d, want 404", code)
	}
	if h.fileSHA(t, "shared/a.jpg") != before {
		t.Error("a refused edit changed the photo")
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/geometry/preview", `{"relPath":"private/c.jpg"}`); w.Code != http.StatusNotFound {
		t.Errorf("preview of a photo I cannot see = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/geometry/preview", `{"relPath":"shared/a.jpg","geometry":{"vignette":-2}}`); w.Code != http.StatusBadRequest {
		t.Errorf("preview of a slider past its end = %d, want 400", w.Code)
	}
}

// The preview is the save's mapping drawn small: an upright JPEG, cropped
// as the save would be.
func TestPhotoGeometry_Preview(t *testing.T) {
	h := newPhotoHarness(t)
	for _, tc := range []struct {
		name     string
		body     string
		wantSide int
	}{
		{"as it is", `{"relPath":"shared/a.jpg","maxSide":4}`, 4},
		{"cropped", `{"relPath":"shared/a.jpg","geometry":{"distortion":1,"cropToClean":true}}`, 7},
	} {
		w := h.do(http.MethodPost, "/api/v1/photos/edit/geometry/preview", tc.body)
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
			t.Fatalf("%s: preview = %d %q %s", tc.name, w.Code, w.Header().Get("Content-Type"), w.Body.String())
		}
		cfg, err := jpeg.DecodeConfig(bytes.NewReader(w.Body.Bytes()))
		if err != nil {
			t.Fatal(err)
		}
		if cfg.Width > tc.wantSide || cfg.Height > tc.wantSide {
			t.Errorf("%s: preview is %dx%d, want at most %d a side", tc.name, cfg.Width, cfg.Height, tc.wantSide)
		}
	}
}

// cameraExifJPEG builds a tiny JPEG carrying Make, Model, LensModel,
// FocalLength (rational num/den), and FNumber (rational num/den) in EXIF.
func cameraExifJPEG(t *testing.T, makeStr, modelStr, lensStr string, focalNum, focalDen, fNum, fDen uint32) []byte {
	t.Helper()
	le := binary.LittleEndian

	// IFD0: Make (0x010F), Model (0x0110), ExifIFD (0x8769) -> 3 entries.
	// ExifIFD: FNumber (0x829D), FocalLength (0x920A), LensModel (0xA434) -> 3 entries.
	const ifd0Off = 8
	const ifd0Size = 2 + 3*12 + 4
	const exifOff = ifd0Off + ifd0Size
	const exifSize = 2 + 3*12 + 4
	valOff := exifOff + exifSize

	var vals bytes.Buffer
	addBytes := func(b []byte) (uint32, uint32) {
		off := uint32(valOff + vals.Len())
		vals.Write(b)
		return uint32(len(b)), off
	}
	addRat := func(num, den uint32) uint32 {
		off := uint32(valOff + vals.Len())
		_ = binary.Write(&vals, le, num)
		_ = binary.Write(&vals, le, den)
		return off
	}

	makeLen, makeOff := addBytes(append([]byte(makeStr), 0))
	modelLen, modelOff := addBytes(append([]byte(modelStr), 0))
	fOff := addRat(fNum, fDen)
	focalOff := addRat(focalNum, focalDen)
	lensLen, lensOff := addBytes(append([]byte(lensStr), 0))

	var tiff bytes.Buffer
	write := func(vs ...any) {
		for _, v := range vs {
			_ = binary.Write(&tiff, le, v)
		}
	}
	write([]byte("II"), uint16(42), uint32(ifd0Off))
	// IFD0 (tags must be ascending: 0x010F, 0x0110, 0x8769)
	write(uint16(3))
	write(uint16(0x010F), uint16(2), makeLen, makeOff)
	write(uint16(0x0110), uint16(2), modelLen, modelOff)
	write(uint16(0x8769), uint16(4), uint32(1), uint32(exifOff))
	write(uint32(0))
	// ExifIFD (tags ascending: 0x829D, 0x920A, 0xA434)
	write(uint16(3))
	write(uint16(0x829D), uint16(5), uint32(1), fOff)
	write(uint16(0x920A), uint16(5), uint32(1), focalOff)
	write(uint16(0xA434), uint16(2), lensLen, lensOff)
	write(uint32(0))
	tiff.Write(vals.Bytes())

	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	seg := []byte{0xFF, 0xE1, byte((len(payload) + 2) >> 8), byte(len(payload) + 2)}
	seg = append(seg, payload...)

	plain := photoJPEG(t, 7)
	return append(append(append([]byte{}, plain[:2]...), seg...), plain[2:]...)
}

func TestPhotoGeometry_LensProfileMetadataPreviewAndSave(t *testing.T) {
	const xmlDB = `<lensdatabase version="2">
		<mount><name>Canon EF</name></mount>
		<camera>
			<maker>Canon</maker>
			<model>Canon EOS 5D Mark III</model>
			<mount>Canon EF</mount>
			<cropfactor>1</cropfactor>
		</camera>
		<lens>
			<maker>Canon</maker>
			<model>Canon EF 16-35mm f/2.8L USM</model>
			<mount>Canon EF</mount>
			<cropfactor>1</cropfactor>
			<calibration>
				<distortion model="ptlens" focal="16" a="0.01687" b="-0.03208" c="-0.02879"/>
				<vignetting model="pa" focal="16" aperture="4" distance="1000" k1="-0.88" k2="0.51" k3="-0.37"/>
			</calibration>
		</lens>
	</lensdatabase>`
	db, err := photos.LoadLensfunXML(strings.NewReader(xmlDB))
	if err != nil {
		t.Fatal(err)
	}
	h := newPhotoHarness(t, func(d *photos.Deps) {
		d.Lensfun = photos.NewLensfunSourceWithDB(db)
	})

	const rel = "shared/canon.jpg"
	jpg := cameraExifJPEG(t, "Canon", "Canon EOS 5D Mark III", "EF16-35mm f/2.8L USM", 16, 1, 4, 1)
	if err := os.WriteFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)), jpg, 0o644); err != nil {
		t.Fatal(err)
	}

	// Unmatched photo has no lensProfile.
	if got := h.metadata(t, "shared/a.jpg").LensProfile; got != nil {
		t.Fatalf("plain photo unexpectedly matched %+v", got)
	}

	// Matched photo reports lensProfile in GET /photos/metadata.
	meta := h.metadata(t, rel)
	if meta.LensProfile == nil {
		t.Fatalf("expected matched lensProfile in metadata; exif=%+v", meta.Exif)
	}
	if meta.LensProfile.Name != "Canon EF 16-35mm f/2.8L USM" {
		t.Errorf("lensProfile.Name = %q", meta.LensProfile.Name)
	}
	if meta.LensProfile.Distortion == nil || meta.LensProfile.Distortion.Model != photos.LensDistortionModelPTLens {
		t.Fatalf("unexpected distortion: %+v", meta.LensProfile.Distortion)
	}
	if meta.LensProfile.Vignetting == nil || meta.LensProfile.Vignetting.Model != photos.LensVignettingModelPA {
		t.Fatalf("unexpected vignetting: %+v", meta.LensProfile.Vignetting)
	}

	// Preview and save both accept the matched lensProfile.
	previewBody, err := json.Marshal(map[string]any{
		"relPath":  rel,
		"geometry": map[string]any{"lensProfile": meta.LensProfile},
	})
	if err != nil {
		t.Fatal(err)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/geometry/preview", string(previewBody)); w.Code != http.StatusOK {
		t.Fatalf("preview with lensProfile = %d %s", w.Code, w.Body.String())
	}

	before := h.fileSHA(t, rel)
	code, saved := h.saveGeometry(t, map[string]any{
		"relPath": rel,
		"mode":    "replace",
		"geometry": map[string]any{
			"lensProfile": meta.LensProfile,
			"cropToClean": true,
		},
	})
	if code != http.StatusOK || saved != rel {
		t.Fatalf("save with lensProfile = %d at %q", code, saved)
	}
	if h.fileSHA(t, rel) == before {
		t.Error("saving with lensProfile left photo unchanged")
	}
}

// withLocation splices into a JPEG an APP1 segment whose IFD0 points at a GPS
// IFD placing it at 47°N 122°W.
func withLocation(jpg []byte) []byte {
	le := binary.LittleEndian
	tiff := []byte("II*\x00\x08\x00\x00\x00")
	// IFD0: one entry, the GPS pointer, to the IFD at 8+18.
	tiff = le.AppendUint16(tiff, 1)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x8825), 4), 1), le.AppendUint32(nil, 26)...)
	tiff = le.AppendUint32(tiff, 0)
	// GPS IFD at 26: GPSLatitudeRef "N", GPSLatitude 47/1 0/1 0/1 at 26+30.
	tiff = le.AppendUint16(tiff, 2)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0001), 2), 2), 'N', 0, 0, 0)
	tiff = le.AppendUint32(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0002), 5), 3), 56)
	tiff = le.AppendUint32(tiff, 0)
	for _, v := range []uint32{47, 1, 0, 1, 0, 1} {
		tiff = le.AppendUint32(tiff, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff...)
	segment := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(payload)+2))
	segment = append(segment, payload...)
	return append(append(append([]byte{}, jpg[:2]...), segment...), jpg[2:]...)
}

func hasGPS(t *testing.T, content []byte) bool {
	t.Helper()
	found := false
	_, _ = imagemeta.Decode(imagemeta.Options{
		R: bytes.NewReader(content), ImageFormat: imagemeta.JPEG, Sources: imagemeta.EXIF,
		HandleTag: func(info imagemeta.TagInfo) error {
			found = found || info.Tag == "GPSLatitude"
			return nil
		},
	})
	return found
}

func (h photoHarness) put(t *testing.T, rel string, content []byte) {
	t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, content, 0o644); err != nil {
		t.Fatal(err)
	}
}

func (h photoHarness) read(t *testing.T, rel string) []byte {
	t.Helper()
	content, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return content
}

// export posts an export request and returns the status and the body.
func (h photoHarness) export(t *testing.T, request map[string]any) (int, map[string]any) {
	t.Helper()
	body, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v1/photos/export", string(body))
	var got map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &got)
	return w.Code, got
}

func exportPhotoRefs(rels ...string) []map[string]string {
	var out []map[string]string
	for _, rel := range rels {
		out = append(out, map[string]string{"relPath": rel})
	}
	return out
}

// The ticket's first acceptance criterion: a 24 MP JPEG exported to a
// 2048 px JPEG with the location removed is a new file, 2048 on its long
// edge, with no GPS tags, and the original's SHA-256 is unchanged.
func TestPhotoExport_24MPToEmailSize(t *testing.T) {
	if testing.Short() || photos.RaceEnabled {
		t.Skip("encodes and scales a 24 MP photo; other tests export small ones under -race (#5807)")
	}
	h := newPhotoHarness(t)
	src := image.NewYCbCr(image.Rect(0, 0, 6000, 4000), image.YCbCrSubsampleRatio420)
	for i := range src.Y {
		src.Y[i] = uint8(i / 6000)
	}
	var encoded bytes.Buffer
	if err := jpeg.Encode(&encoded, src, &jpeg.Options{Quality: 85}); err != nil {
		t.Fatal(err)
	}
	const rel = "shared/big.jpg"
	h.put(t, rel, withLocation(encoded.Bytes()))
	if !hasGPS(t, h.read(t, rel)) {
		t.Fatal("fixture carries no location")
	}
	before := h.fileSHA(t, rel)

	code, got := h.export(t, map[string]any{
		"photos":  exportPhotoRefs(rel),
		"options": map[string]any{"format": "jpeg", "longEdge": 2048, "metadata": "remove-location"},
	})
	if code != http.StatusOK || got["relPath"] != "shared/big (export).jpg" {
		t.Fatalf("export = %d %v", code, got)
	}
	exported := h.read(t, "shared/big (export).jpg")
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(exported))
	if err != nil || max(cfg.Width, cfg.Height) != 2048 {
		t.Fatalf("export decodes to %+v, %v; want a 2048 long edge", cfg, err)
	}
	if hasGPS(t, exported) {
		t.Fatal("export carries the location")
	}
	if h.fileSHA(t, rel) != before {
		t.Fatal("the original changed")
	}
}

// PNG export is lossless: an 8-bit PNG at its own size comes back pixel for
// pixel.
func TestPhotoExport_PNGIsLossless(t *testing.T) {
	h := newPhotoHarness(t)
	src := image.NewNRGBA(image.Rect(0, 0, 31, 17))
	for i := range src.Pix {
		src.Pix[i] = uint8(i * 37)
	}
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, src); err != nil {
		t.Fatal(err)
	}
	h.put(t, "shared/chart.png", encoded.Bytes())
	code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/chart.png"), "options": map[string]any{"format": "png"}})
	if code != http.StatusOK {
		t.Fatalf("export = %d %v", code, got)
	}
	out, err := png.Decode(bytes.NewReader(h.read(t, got["relPath"].(string))))
	if err != nil {
		t.Fatal(err)
	}
	for y := range 17 {
		for x := range 31 {
			if color.NRGBAModel.Convert(out.At(x, y)) != src.NRGBAAt(x, y) {
				t.Fatalf("pixel (%d, %d) differs", x, y)
			}
		}
	}
}

// An edited photo exports with the edit applied: the export of a photo an
// edit was saved over is the edit, not the kept original.
func TestPhotoExport_EditedPhotoExportsTheEdit(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	edit := editedJPEG(t)
	if w, _ := h.saveEdit(rel, "replace", "", edit); w.Code != http.StatusOK {
		t.Fatalf("save edit = %d %s", w.Code, w.Body.String())
	}
	code, got := h.export(t, map[string]any{"photos": exportPhotoRefs(rel), "options": map[string]any{"format": "png"}})
	if code != http.StatusOK {
		t.Fatalf("export = %d %v", code, got)
	}
	out, err := png.Decode(bytes.NewReader(h.read(t, got["relPath"].(string))))
	if err != nil {
		t.Fatal(err)
	}
	want, err := jpeg.Decode(bytes.NewReader(edit))
	if err != nil {
		t.Fatal(err)
	}
	for y := range 8 {
		for x := range 8 {
			if color.RGBAModel.Convert(out.At(x, y)) != color.RGBAModel.Convert(want.At(x, y)) {
				t.Fatalf("pixel (%d, %d) is not the edit's", x, y)
			}
		}
	}
}

// A download streams the export as an attachment and writes nothing.
func TestPhotoExport_Download(t *testing.T) {
	h := newPhotoHarness(t)
	q := url.Values{"relPath": {"shared/a.jpg"}, "format": {"png"}, "longEdge": {"16"}}
	w := h.do(http.MethodGet, "/api/v1/photos/export?"+q.Encode(), "")
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/png" {
		t.Fatalf("download = %d %q", w.Code, w.Header().Get("Content-Type"))
	}
	if got := w.Header().Get("Content-Disposition"); got != `attachment; filename="a (export).png"` {
		t.Fatalf("Content-Disposition = %q", got)
	}
	if _, err := png.DecodeConfig(w.Body); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, "shared", "a (export).png")); !os.IsNotExist(err) {
		t.Fatalf("a download wrote a file: %v", err)
	}

	q.Set("format", "webp")
	if w := h.do(http.MethodGet, "/api/v1/photos/export?"+q.Encode(), ""); w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("webp download = %d, want 422", w.Code)
	}
	q.Set("format", "jpeg")
	q.Set("relPath", "shared/missing.jpg")
	if w := h.do(http.MethodGet, "/api/v1/photos/export?"+q.Encode(), ""); w.Code != http.StatusNotFound || w.Header().Get("Content-Disposition") != "" {
		t.Fatalf("missing photo download = %d %q, want a 404 with no attachment", w.Code, w.Header().Get("Content-Disposition"))
	}
}

// Several photos queue one job; the request names its id.
func TestPhotoExport_SeveralPhotosQueueAJob(t *testing.T) {
	h := newPhotoHarness(t)
	code, got := h.export(t, map[string]any{
		"photos": exportPhotoRefs("shared/a.jpg", "shared/sub/b.jpg"), "options": map[string]any{"format": "jpeg"},
	})
	if code != http.StatusAccepted || got["jobId"] == nil {
		t.Fatalf("export = %d %v, want 202 with a job id", code, got)
	}
}

// Access: a photo the caller cannot see reads as missing, a folder they
// cannot write to is 403, and a format the Quark cannot encode is 422.
func TestPhotoExport_AccessAndFormats(t *testing.T) {
	h := newPhotoHarness(t)
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	jpegOpts := map[string]any{"format": "jpeg"}

	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("private/c.jpg"), "options": jpegOpts}); code != http.StatusNotFound {
		t.Errorf("private photo = %d %v, want 404", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": jpegOpts}); code != http.StatusForbidden {
		t.Errorf("read-only folder = %d %v, want 403", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": map[string]any{"format": "heic"}}); code != http.StatusUnprocessableEntity {
		t.Errorf("heic = %d %v, want 422", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": map[string]any{"format": "jpeg", "quality": 500}}); code != http.StatusBadRequest {
		t.Errorf("quality 500 = %d %v, want 400", code, got)
	}
}

// Both synchronous export endpoints acquire a Decode semaphore slot and answer
// 503 with Retry-After when all decode slots are busy.
func TestPhotoExport_DecodeSemaphoreBusy(t *testing.T) {
	sem := iosemutil.NewWithConcurrency(1)
	h := newPhotoHarness(t, func(d *photos.Deps) {
		d.IOSemaphore = sem
	})
	if !sem.Acquire(context.Background(), time.Second) {
		t.Fatal("failed to hold decode semaphore")
	}
	defer sem.Release()

	getCtx, getCancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer getCancel()
	getReq := httptest.NewRequest(http.MethodGet, "/api/v1/photos/export?relPath=shared/a.jpg&format=jpeg", nil).WithContext(getCtx)
	getW := httptest.NewRecorder()
	h.engine.ServeHTTP(getW, getReq)
	if getW.Code != http.StatusServiceUnavailable || getW.Header().Get("Retry-After") == "" {
		t.Errorf("GET export when decode busy = %d (Retry-After=%q), want 503", getW.Code, getW.Header().Get("Retry-After"))
	}

	postCtx, postCancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer postCancel()
	postReq := httptest.NewRequest(http.MethodPost, "/api/v1/photos/export",
		strings.NewReader(`{"photos":[{"relPath":"shared/a.jpg"}],"options":{"format":"jpeg"}}`)).WithContext(postCtx)
	postReq.Header.Set("Content-Type", "application/json")
	postW := httptest.NewRecorder()
	h.engine.ServeHTTP(postW, postReq)
	if postW.Code != http.StatusServiceUnavailable || postW.Header().Get("Retry-After") == "" {
		t.Errorf("POST single export when decode busy = %d (Retry-After=%q), want 503", postW.Code, postW.Header().Get("Retry-After"))
	}
}

type presetJSON struct {
	ID          string             `json:"id"`
	Name        string             `json:"name"`
	Adjustments map[string]float64 `json:"adjustments"`
}

// signIn makes the harness's caller the account username, with a home.
func (h photoHarness) signIn(t *testing.T, username string) {
	t.Helper()
	*h.username = username
	if err := os.MkdirAll(filepath.Join(h.filesDir, "users", username), 0o755); err != nil {
		t.Fatal(err)
	}
}

func (h photoHarness) presets(t *testing.T) []presetJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/presets", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list presets = %d %s", w.Code, w.Body.String())
	}
	var body struct {
		Presets []presetJSON `json:"presets"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	return body.Presets
}

// A preset saved by one client is listed for its account on every client and
// never for another account, and renames and deletes go through the same file.
func TestPhotoPresets_PerAccount(t *testing.T) {
	h := newPhotoHarness(t)
	h.signIn(t, "ada")

	w := h.do(http.MethodPost, "/api/v1/photos/presets", adjustBody(t, map[string]any{
		"name": "Warm", "adjustments": map[string]any{"shadows": 0.3, "tint": 0.1},
	}))
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	var created presetJSON
	_ = json.Unmarshal(w.Body.Bytes(), &created)
	if listed := h.presets(t); len(listed) != 1 || listed[0].ID != created.ID || listed[0].Adjustments["shadows"] != 0.3 {
		t.Fatalf("ada's presets = %+v", listed)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/presets", adjustBody(t, map[string]any{
		"name": "warm", "adjustments": map[string]any{"tint": 0.5},
	})); w.Code != http.StatusConflict {
		t.Fatalf("a taken name = %d, want 409", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/presets", adjustBody(t, map[string]any{"name": "Plain"})); w.Code != http.StatusBadRequest {
		t.Fatalf("a preset that changes nothing = %d, want 400", w.Code)
	}

	h.signIn(t, "bob")
	if listed := h.presets(t); len(listed) != 0 {
		t.Fatalf("bob sees %+v, want none", listed)
	}
	if w := h.do(http.MethodDelete, "/api/v1/photos/presets/"+created.ID, ""); w.Code != http.StatusNotFound {
		t.Fatalf("bob deleting ada's preset = %d, want 404", w.Code)
	}

	h.signIn(t, "ada")
	w = h.do(http.MethodPatch, "/api/v1/photos/presets/"+created.ID, `{"name":"Golden"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("rename = %d %s", w.Code, w.Body.String())
	}
	if listed := h.presets(t); listed[0].Name != "Golden" {
		t.Fatalf("after rename = %+v", listed)
	}
	if w := h.do(http.MethodDelete, "/api/v1/photos/presets/"+created.ID, ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", w.Code, w.Body.String())
	}
	if listed := h.presets(t); len(listed) != 0 {
		t.Fatalf("after delete = %+v", listed)
	}

	*h.username = ""
	if w := h.do(http.MethodGet, "/api/v1/photos/presets", ""); w.Code != http.StatusForbidden {
		t.Fatalf("no account = %d, want 403", w.Code)
	}
}

// Apply runs as one job: every photo is edited, each keeps its original's
// SHA-256 for revert, and the job reaches completed at progress 1.
func TestPhotoPresets_ApplyToSelection(t *testing.T) {
	h := newPhotoHarness(t)
	queue := h.deps.JobQueue
	queue.Register(jobutil.RegisterParams{
		Kind: photos.ApplyKind,
		Handler: photos.NewApplyHandler(photos.NewApplyHandlerParams{
			Database: h.database, Storage: h.deps.Storage, Registry: h.deps.VFSRegistry,
			EventBus: h.deps.EventBus, Edits: photos.NewEditStore(),
		}),
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go queue.Run(ctx)

	paths := []string{"shared/a.jpg", "shared/sub/b.jpg"}
	sums := map[string]string{}
	photos := []map[string]string{}
	for _, p := range paths {
		sums[p] = h.fileSHA(t, p)
		photos = append(photos, map[string]string{"relPath": p})
	}
	w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": photos, "mode": "replace", "presetName": "Lift", "adjustments": map[string]any{"blacks": 1},
	}))
	if w.Code != http.StatusAccepted {
		t.Fatalf("apply = %d %s", w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &queued)

	deadline := time.Now().Add(20 * time.Second)
	var job jobutil.Job
	for {
		got, err := queue.Get(ctx, jobutil.GetParams{ID: queued.JobID})
		if err != nil {
			t.Fatal(err)
		}
		job = got.Job
		if job.Status != jobutil.StatusPending && job.Status != jobutil.StatusRunning {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("job still %s", job.Status)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if job.Status != jobutil.StatusCompleted || job.Progress != 1 || job.Name != `Apply "Lift" to 2 photos` {
		t.Fatalf("job = %+v", job)
	}
	for _, p := range paths {
		if h.fileSHA(t, p) == sums[p] {
			t.Fatalf("%s was not edited", p)
		}
	}
	// Each reverts on its own.
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"shared/a.jpg"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, "shared/a.jpg") != sums["shared/a.jpg"] {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if h.fileSHA(t, "shared/sub/b.jpg") == sums["shared/sub/b.jpg"] {
		t.Fatal("reverting one photo reverted the other")
	}
}

func TestPhotoPresets_ApplyRefusals(t *testing.T) {
	h := newPhotoHarness(t)
	lift := map[string]any{"blacks": 1}
	one := []map[string]string{{"relPath": "shared/a.jpg"}}
	for _, tc := range []struct {
		name string
		body map[string]any
		want int
	}{
		{"no photos", map[string]any{"photos": []any{}, "mode": "replace", "adjustments": lift}, http.StatusBadRequest},
		{"bad mode", map[string]any{"photos": one, "mode": "over", "adjustments": lift}, http.StatusBadRequest},
		{"nothing to apply", map[string]any{"photos": one, "mode": "replace"}, http.StatusBadRequest},
	} {
		if w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/batch", adjustBody(t, tc.body)); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}

	// Read only on shared: a save over is refused before anything is queued,
	// and a photo they cannot see at all is 404.
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": one, "mode": "replace", "adjustments": lift,
	})); w.Code != http.StatusForbidden {
		t.Fatalf("read-only save over = %d, want 403", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": []map[string]string{{"relPath": "private/c.jpg"}}, "mode": "copy", "adjustments": lift,
	})); w.Code != http.StatusNotFound {
		t.Fatalf("unreadable photo = %d, want 404", w.Code)
	}
}

// writeStripes writes a JPEG of black and white stripes three pixels wide,
// the stand-in for a house number a person wants hidden.
func (h photoHarness) writeStripes(t *testing.T, rel string) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 160, 120))
	for y := range 120 {
		for x := range 160 {
			v := uint8(0)
			if (x/3)%2 == 0 {
				v = 255
			}
			img.SetRGBA(x, y, color.RGBA{R: v, G: v, B: v, A: 255})
		}
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)), b.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

// stripeContrast is how far apart the darkest and lightest pixels are in
// the middle of a JPEG: about 255 for the stripes, near 0 once redacted.
func stripeContrast(t *testing.T, data []byte) int {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	lo, hi := 255, 0
	for y := 50; y < 70; y++ {
		for x := 60; x < 100; x++ {
			r, _, _, _ := img.At(x, y).RGBA()
			lo, hi = min(lo, int(r>>8)), max(hi, int(r>>8))
		}
	}
	return hi - lo
}

func (h photoHarness) retouch(rel, mode, effect string) (*httptest.ResponseRecorder, string) {
	body, _ := json.Marshal(map[string]any{
		"relPath": rel,
		"mode":    mode,
		"retouch": map[string]any{"regions": []map[string]any{{
			"effect": effect, "shape": "rectangle", "strength": 0,
			"points": []map[string]float64{{"x": 0.3, "y": 0.35}, {"x": 0.7, "y": 0.65}},
		}}},
	})
	w := h.do(http.MethodPost, "/api/v1/photos/edit/retouch", string(body))
	var res struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res)
	return w, res.RelPath
}

// get fetches path and fails the test unless it answers 200.
func (h photoHarness) get(t *testing.T, path string) []byte {
	t.Helper()
	w := h.do(http.MethodGet, path, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d %s", path, w.Code, w.Body.String())
	}
	return w.Body.Bytes()
}

// download is the photo's bytes as Download gives them.
func (h photoHarness) download(t *testing.T, rel string) []byte {
	t.Helper()
	return h.get(t, "/api/v1/files/download?filePath="+url.QueryEscape(rel))
}

// preview is the photo as the viewer first shows it: the uncropped thumbnail,
// which for a photo this small is the photo's own size, so stripeContrast
// reads the same pixels in it.
func (h photoHarness) preview(t *testing.T, rel string) []byte {
	t.Helper()
	return h.get(t, "/api/v1/thumbnails/"+rel+"?size=preview")
}

// The ticket's acceptance criterion over HTTP: after Save, the photo is
// redacted in the viewer, in its download and for an account it is shared
// with, its original is still kept apart, and Revert restores bytes whose
// SHA-256 equals the original's.
func TestPhotoRetouch_SaveRedactsThenRevertRestores(t *testing.T) {
	for _, effect := range []string{"blur", "pixelate"} {
		t.Run(effect, func(t *testing.T) {
			h := newPhotoHarness(t)
			const rel = "shared/sign.jpg"
			h.writeStripes(t, rel)
			h.grant(t, "shared", accessutil.Write)
			owner := accessutil.Principal{UserID: h.userID}
			*h.principal = owner
			original := h.fileSHA(t, rel)
			// Viewed once before the edit, so a cached preview of the
			// unedited photo would be served after it.
			if c := stripeContrast(t, h.preview(t, rel)); c < 200 {
				t.Fatalf("the preview before the edit shows no stripes: contrast %d", c)
			}

			w, saved := h.retouch(rel, "replace", effect)
			if w.Code != http.StatusOK || saved != rel {
				t.Fatalf("retouch = %d %s, path %q", w.Code, w.Body.String(), saved)
			}
			dl := h.download(t, rel)
			if c := stripeContrast(t, dl); c > 24 {
				t.Fatalf("the downloaded photo still shows the stripes: contrast %d", c)
			}
			sum := sha256.Sum256(dl)
			if hex.EncodeToString(sum[:]) != h.fileSHA(t, rel) {
				t.Fatal("the download is not the saved photo")
			}
			if c := stripeContrast(t, h.preview(t, rel)); c > 24 {
				t.Fatalf("the viewer's preview still shows the stripes: contrast %d", c)
			}
			if h.metadata(t, rel).OriginalPath == "" {
				t.Fatal("the original was not kept")
			}

			// Sharing gives another account the same file (JN-PH-016).
			friend := testkit.CreateUser(t, h.database, "friend")
			if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
				RelPath: rel, UserID: sql.NullInt64{Int64: friend.ID, Valid: true}, Level: accessutil.Read.String(),
			}); err != nil {
				t.Fatal(err)
			}
			*h.principal = accessutil.Principal{UserID: friend.ID}
			if c := stripeContrast(t, h.download(t, rel)); c > 24 {
				t.Fatalf("the shared account's download still shows the stripes: contrast %d", c)
			}
			if c := stripeContrast(t, h.preview(t, rel)); c > 24 {
				t.Fatalf("the shared account's preview still shows the stripes: contrast %d", c)
			}
			*h.principal = owner

			if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
				t.Fatalf("revert = %d %s", w.Code, w.Body.String())
			}
			if h.fileSHA(t, rel) != original {
				t.Fatal("the reverted photo's SHA-256 differs from the original's")
			}
			if c := stripeContrast(t, h.preview(t, rel)); c < 200 {
				t.Fatalf("the preview after revert still shows the redaction: contrast %d", c)
			}
		})
	}
}

func TestPhotoRetouch_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.retouch(rel, "copy", "pixelate")
	if w.Code != http.StatusOK || saved != "shared/sign (edited).jpg" {
		t.Fatalf("copy = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the photo")
	}
	data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(saved)))
	if err != nil {
		t.Fatal(err)
	}
	if c := stripeContrast(t, data); c > 24 {
		t.Fatalf("the copy still shows the stripes: contrast %d", c)
	}
}

// A clone or a heal stroke carries its brush and offset through the
// request: a hard dab whose source is three pixels to the right paints the
// black stripe beside a white one over it. The rings around the dab and its
// source hold nearly the same stripes, so a heal's color shift is small and
// the stripe stays black.
func TestPhotoRetouch_BrushStrokeSavesAsCopy(t *testing.T) {
	for _, effect := range []string{"clone", "heal"} {
		t.Run(effect, func(t *testing.T) {
			h := newPhotoHarness(t)
			const rel = "shared/sign.jpg"
			h.writeStripes(t, rel)
			h.grant(t, "shared", accessutil.Write)
			*h.principal = accessutil.Principal{UserID: h.userID}

			body, _ := json.Marshal(map[string]any{
				"relPath": rel,
				"mode":    "copy",
				"retouch": map[string]any{"regions": []map[string]any{{
					"effect": effect, "shape": "stroke",
					"points": []map[string]float64{{"x": 79.5 / 160, "y": 0.5}},
					"brush":  map[string]float64{"size": 0.1, "hardness": 1, "opacity": 1},
					"offset": map[string]float64{"x": 3.0 / 160, "y": 0},
				}}},
			})
			w := h.do(http.MethodPost, "/api/v1/photos/edit/retouch", string(body))
			var res struct {
				RelPath string `json:"relPath"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &res); err != nil || w.Code != http.StatusOK {
				t.Fatalf("%s = %d %s", effect, w.Code, w.Body.String())
			}
			data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(res.RelPath)))
			if err != nil {
				t.Fatal(err)
			}
			img, err := jpeg.Decode(bytes.NewReader(data))
			if err != nil {
				t.Fatal(err)
			}
			if r, _, _, _ := img.At(79, 60).RGBA(); r>>8 > 64 {
				t.Fatalf("the white stripe under the brush = %d, want the black one copied over it", r>>8)
			}
			if r, _, _, _ := img.At(79, 20).RGBA(); r>>8 < 192 {
				t.Fatalf("the white stripe past the brush = %d, want it kept", r>>8)
			}
		})
	}
}

func TestPhotoRetouch_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.writeStripes(t, "private/sign.jpg")
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "a.heic"), []byte("not decodable"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w, _ := h.retouch("shared/sign.jpg", "replace", "blur"); w.Code != http.StatusForbidden {
		t.Errorf("a read-only save = %d, want 403", w.Code)
	}
	if w, _ := h.retouch("private/sign.jpg", "copy", "blur"); w.Code != http.StatusNotFound {
		t.Errorf("an unreadable photo = %d, want 404", w.Code)
	}
	h.grant(t, "shared", accessutil.Write)
	if w, _ := h.retouch("shared/sign.jpg", "replace", "sharpen"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown effect = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "redEye"); w.Code != http.StatusBadRequest {
		t.Errorf("red eye in a rectangle = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "clone"); w.Code != http.StatusBadRequest {
		t.Errorf("a clone in a rectangle with no brush = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "heal"); w.Code != http.StatusBadRequest {
		t.Errorf("a heal in a rectangle with no brush = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "move", "blur"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown mode = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/a.heic", "copy", "blur"); w.Code != http.StatusUnsupportedMediaType {
		t.Errorf("an undecodable photo = %d, want 415", w.Code)
	}
	if w, _ := h.retouch("shared/none.jpg", "replace", "blur"); w.Code != http.StatusNotFound {
		t.Errorf("a missing photo = %d, want 404", w.Code)
	}
}

func TestPhotoRetouch_OversizedBodyIs413(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	oversized := `{"relPath":"shared/sign.jpg","mode":"copy","pad":"` + strings.Repeat("x", 8<<20) + `"}`
	w := h.do(http.MethodPost, "/api/v1/photos/edit/retouch", oversized)
	if w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized body = %d %s, want 413", w.Code, w.Body.String())
	}
}

// makeTestRawDNG builds a minimal valid TIFF-based DNG carrying a real
// embedded JPEG preview so HTTP handler tests run without external tools.
func makeTestRawDNG(t *testing.T, w, h int, fill color.RGBA) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, fill)
		}
	}
	var jpg bytes.Buffer
	if err := jpeg.Encode(&jpg, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	jpgBytes := jpg.Bytes()

	// Little-endian TIFF header + IFD0 pointing at the embedded JPEG preview.
	var out []byte
	out = append(out, 'I', 'I', '*', 0, 8, 0, 0, 0)
	// IFD0 at offset 8: 3 entries (Orientation=1, JPEGInterchangeFormat, JPEGInterchangeFormatLength).
	// Entry block size = 2 + 3*12 + 4 = 42 bytes -> JPEG starts at offset 50.
	jpegOffset := uint32(50)
	out = binary.LittleEndian.AppendUint16(out, 3)
	// Tag 0x0112 Orientation = 1 (SHORT)
	out = binary.LittleEndian.AppendUint16(out, 0x0112)
	out = binary.LittleEndian.AppendUint16(out, 3)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint16(out, 1)
	out = append(out, 0, 0)
	// Tag 0x0201 JPEGInterchangeFormat (LONG)
	out = binary.LittleEndian.AppendUint16(out, 0x0201)
	out = binary.LittleEndian.AppendUint16(out, 4)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint32(out, jpegOffset)
	// Tag 0x0202 JPEGInterchangeFormatLength (LONG)
	out = binary.LittleEndian.AppendUint16(out, 0x0202)
	out = binary.LittleEndian.AppendUint16(out, 4)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint32(out, uint32(len(jpgBytes)))
	// Next IFD = 0
	out = binary.LittleEndian.AppendUint32(out, 0)
	out = append(out, jpgBytes...)
	return out
}

func TestPhotoRawDevelop_HTTPFlow(t *testing.T) {
	t.Setenv("PATH", t.TempDir()) // deterministic embedded-preview path
	h := newPhotoHarness(t)
	const rel = "shared/raw_shot.dng"
	if err := os.WriteFile(filepath.Join(h.filesDir, rel), makeTestRawDNG(t, 24, 16, color.RGBA{R: 110, G: 115, B: 120, A: 255}), 0o600); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	originalSHA := h.fileSHA(t, rel)

	// 1. Non-RAW JPEG is refused with 422.
	w := h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath=shared/a.jpg", "")
	if w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("GET non-RAW = %d %s, want 422", w.Code, w.Body.String())
	}

	// 2. GET initial state returns empty recipe.
	w = h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET raw-develop = %d %s", w.Code, w.Body.String())
	}
	var state struct {
		HasRecipe bool   `json:"hasRecipe"`
		Decoder   string `json:"decoder"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &state); err != nil {
		t.Fatal(err)
	}
	if state.HasRecipe || state.Decoder == "" {
		t.Fatalf("unexpected initial state: %+v", state)
	}

	// 3. PUT invalid recipe returns 400.
	w = h.do(http.MethodPut, "/api/v1/photos/edit/raw-develop", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  map[string]any{"exposure": 5.0},
	}))
	if w.Code != http.StatusBadRequest {
		t.Fatalf("PUT invalid recipe = %d %s, want 400", w.Code, w.Body.String())
	}

	// 4. PUT valid recipe stores it without modifying the original RAW.
	recipe := map[string]any{"exposure": 0.75, "warmth": 0.3, "highlights": 0.5}
	w = h.do(http.MethodPut, "/api/v1/photos/edit/raw-develop", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  recipe,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("PUT raw-develop = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != originalSHA {
		t.Fatal("PUT raw-develop modified the original RAW file")
	}

	// 5. GET now returns the saved recipe.
	w = h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET after PUT = %d %s", w.Code, w.Body.String())
	}
	var savedState struct {
		HasRecipe bool `json:"hasRecipe"`
		Recipe    struct {
			Exposure   float64 `json:"exposure"`
			Warmth     float64 `json:"warmth"`
			Highlights float64 `json:"highlights"`
		} `json:"recipe"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &savedState); err != nil {
		t.Fatal(err)
	}
	if !savedState.HasRecipe || savedState.Recipe.Exposure != 0.75 || savedState.Recipe.Warmth != 0.3 || savedState.Recipe.Highlights != 0.5 {
		t.Fatalf("unexpected saved state: %+v", savedState)
	}

	// 6. POST preview returns JPEG bytes reflecting exposure increase.
	wBase := h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 24, "recipe": map[string]any{},
	}))
	if wBase.Code != http.StatusOK || wBase.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("POST preview base = %d %q %s", wBase.Code, wBase.Header().Get("Content-Type"), wBase.Body.String())
	}
	wBright := h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 24, "recipe": recipe,
	}))
	if wBright.Code != http.StatusOK {
		t.Fatalf("POST preview bright = %d %s", wBright.Code, wBright.Body.String())
	}
	gBase, _ := meanGray(t, wBase.Body.Bytes())
	gBright, _ := meanGray(t, wBright.Body.Bytes())
	if gBright <= gBase {
		t.Fatalf("preview did not brighten with exposure +0.75: base=%.1f bright=%.1f", gBase, gBright)
	}

	// 7. POST auto returns a valid recipe.
	w = h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/auto", adjustBody(t, map[string]any{
		"relPath": rel,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("POST auto = %d %s", w.Code, w.Body.String())
	}

	// 8. POST export saves a new JPEG copy, records owner, and keeps RAW untouched.
	w = h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/export", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  recipe,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("POST export = %d %s", w.Code, w.Body.String())
	}
	var exported struct {
		RelPath string `json:"relPath"`
		Source  string `json:"source"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &exported); err != nil {
		t.Fatal(err)
	}
	if exported.RelPath != "shared/raw_shot (edited).jpg" {
		t.Fatalf("exported relPath = %q, want shared/raw_shot (edited).jpg", exported.RelPath)
	}
	if h.fileSHA(t, rel) != originalSHA {
		t.Fatal("POST export modified the original RAW file")
	}
	if got := h.level(t, exported.RelPath); got != accessutil.Owner.String() {
		t.Errorf("exported copy owner = %q, want owner", got)
	}

	// 9. Saved RAW recipe surfaces in metadata and photo listing, and applies to
	// GET /photos/export and POST /photos/export (#6028).
	wMeta := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+rel, "")
	if wMeta.Code != http.StatusOK {
		t.Fatalf("GET /photos/metadata = %d %s", wMeta.Code, wMeta.Body.String())
	}
	var rawMeta struct {
		OriginalPath      string `json:"originalPath"`
		RawDevelopVersion string `json:"rawDevelopVersion"`
	}
	if err := json.Unmarshal(wMeta.Body.Bytes(), &rawMeta); err != nil {
		t.Fatal(err)
	}
	if rawMeta.OriginalPath != rel || rawMeta.RawDevelopVersion == "" {
		t.Fatalf("metadata after saving RAW recipe = %+v, want originalPath=%q and non-empty rawDevelopVersion", rawMeta, rel)
	}

	wList := h.do(http.MethodGet, "/api/v1/photos", "")
	if wList.Code != http.StatusOK {
		t.Fatalf("GET /photos = %d %s", wList.Code, wList.Body.String())
	}
	var listed struct {
		Photos []struct {
			RelPath           string `json:"relPath"`
			RawDevelopVersion string `json:"rawDevelopVersion"`
		} `json:"photos"`
	}
	if err := json.Unmarshal(wList.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	foundListed := false
	for _, p := range listed.Photos {
		if p.RelPath == rel {
			foundListed = true
			if p.RawDevelopVersion != rawMeta.RawDevelopVersion {
				t.Fatalf("listed rawDevelopVersion = %q, want %q", p.RawDevelopVersion, rawMeta.RawDevelopVersion)
			}
		}
	}
	if !foundListed {
		t.Fatalf("GET /photos did not include %q", rel)
	}

	wExportSaved := h.do(http.MethodGet, "/api/v1/photos/export?format=jpeg&relPath="+rel, "")
	if wExportSaved.Code != http.StatusOK {
		t.Fatalf("GET /photos/export with saved RAW recipe = %d %s", wExportSaved.Code, wExportSaved.Body.String())
	}
	gExportSaved, _ := meanGray(t, wExportSaved.Body.Bytes())
	if gExportSaved <= gBase {
		t.Fatalf("GET /photos/export did not apply saved RAW recipe: base=%.1f export=%.1f", gBase, gExportSaved)
	}

	wPostExport := h.do(http.MethodPost, "/api/v1/photos/export", adjustBody(t, map[string]any{
		"photos":  []map[string]any{{"serial": "", "relPath": rel}},
		"options": map[string]any{"format": "jpeg"},
	}))
	if wPostExport.Code != http.StatusOK {
		t.Fatalf("POST /photos/export with saved RAW recipe = %d %s", wPostExport.Code, wPostExport.Body.String())
	}
	var postExportResp struct {
		RelPath string `json:"relPath"`
	}
	if err := json.Unmarshal(wPostExport.Body.Bytes(), &postExportResp); err != nil {
		t.Fatal(err)
	}
	exportedFileBytes, err := os.ReadFile(filepath.Join(h.filesDir, postExportResp.RelPath))
	if err != nil {
		t.Fatal(err)
	}
	gPostExport, _ := meanGray(t, exportedFileBytes)
	if gPostExport <= gBase {
		t.Fatalf("POST /photos/export did not apply saved RAW recipe: base=%.1f export=%.1f", gBase, gPostExport)
	}
}
