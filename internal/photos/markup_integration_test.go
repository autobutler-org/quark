package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// markup draws a red pen line across the middle of the photo at rel.
func (h photoHarness) drawMarkup(rel, mode, tool string) (*httptest.ResponseRecorder, string) {
	body, _ := json.Marshal(map[string]any{
		"relPath": rel,
		"mode":    mode,
		"markup": map[string]any{"marks": []map[string]any{{
			"tool": tool, "width": 0.05,
			"color":  map[string]int{"r": 255, "g": 0, "b": 0},
			"points": []map[string]float64{{"x": 0.1, "y": 0.5}, {"x": 0.9, "y": 0.5}},
		}}},
	})
	w := h.do(http.MethodPost, "/api/v1/photos/edit/markup", string(body))
	var res struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res)
	return w, res.RelPath
}

// redAt reports whether the JPEG's pixel at (x, y) is clearly red.
func markupRedAt(t *testing.T, data []byte, x, y int) bool {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, _ := img.At(x, y).RGBA()
	return r>>8 > 200 && g>>8 < 60 && b>>8 < 60
}

// The ticket's acceptance criteria over HTTP: after Save the photo and its
// download carry the markup, its original is kept apart, and Revert restores
// bytes whose SHA-256 equals the original's.
func TestPhotoMarkup_SaveDrawsThenRevertRestores(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.drawMarkup(rel, "replace", "pen")
	if w.Code != http.StatusOK || saved != rel {
		t.Fatalf("markup = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	dl := h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(rel), "")
	if dl.Code != http.StatusOK {
		t.Fatalf("download = %d", dl.Code)
	}
	if !markupRedAt(t, dl.Body.Bytes(), 80, 60) {
		t.Fatal("the downloaded photo does not show the pen line")
	}
	sum := sha256.Sum256(dl.Body.Bytes())
	if hex.EncodeToString(sum[:]) != h.fileSHA(t, rel) {
		t.Fatal("the download is not the saved photo")
	}
	if h.metadata(t, rel).OriginalPath == "" {
		t.Fatal("the original was not kept")
	}

	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
}

// Save as copy writes a flattened photo with the markup baked in and leaves
// the original byte for byte as it was.
func TestPhotoMarkup_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.drawMarkup(rel, "copy", "arrow")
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
	if !markupRedAt(t, data, 80, 60) {
		t.Fatal("the copy does not show the arrow")
	}
}

func TestPhotoMarkup_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.writeStripes(t, "private/sign.jpg")
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "a.heic"), []byte("not decodable"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w, _ := h.drawMarkup("shared/sign.jpg", "replace", "pen"); w.Code != http.StatusForbidden {
		t.Errorf("a read-only save = %d, want 403", w.Code)
	}
	if w, _ := h.drawMarkup("private/sign.jpg", "copy", "pen"); w.Code != http.StatusNotFound {
		t.Errorf("an unreadable photo = %d, want 404", w.Code)
	}
	h.grant(t, "shared", accessutil.Write)
	if w, _ := h.drawMarkup("shared/sign.jpg", "replace", "spray"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown tool = %d, want 400", w.Code)
	}
	if w, _ := h.drawMarkup("shared/sign.jpg", "move", "pen"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown mode = %d, want 400", w.Code)
	}
	if w, _ := h.drawMarkup("shared/a.heic", "copy", "pen"); w.Code != http.StatusUnsupportedMediaType {
		t.Errorf("an undecodable photo = %d, want 415", w.Code)
	}
	if w, _ := h.drawMarkup("shared/none.jpg", "replace", "pen"); w.Code != http.StatusNotFound {
		t.Errorf("a missing photo = %d, want 404", w.Code)
	}
}

func TestPhotoMarkup_OversizedBodyIs413(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	body := `{"relPath":"shared/sign.jpg","mode":"copy","markup":{"marks":[{"tool":"pen","width":0.01,"points":[` +
		strings.Repeat(`{"x":0.5,"y":0.5},`, 1<<21) + `{"x":0.5,"y":0.5}]}]}}`
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/markup", body); w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("an oversized body = %d, want 413", w.Code)
	}
}

// postMarks saves marks over or beside the photo at rel, each a pen line
// across the photo at height y in red, or none at all.
func (h photoHarness) postMarks(rel, mode string, ys ...float64) *httptest.ResponseRecorder {
	marks := []map[string]any{}
	for _, y := range ys {
		marks = append(marks, map[string]any{
			"tool": "pen", "width": 0.05,
			"color":  map[string]int{"r": 255, "g": 0, "b": 0},
			"points": []map[string]float64{{"x": 0.1, "y": y}, {"x": 0.9, "y": y}},
		})
	}
	body, _ := json.Marshal(map[string]any{"relPath": rel, "mode": mode, "markup": map[string]any{"marks": marks}})
	return h.do(http.MethodPost, "/api/v1/photos/edit/markup", string(body))
}

// keptMarks is what GET /photos/edit/markup answers for rel: the y of each
// kept mark's first point.
func (h photoHarness) keptMarks(t *testing.T, rel string) []float64 {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/edit/markup?relPath="+url.QueryEscape(rel), "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET markup = %d %s", w.Code, w.Body.String())
	}
	var res struct {
		Marks []struct {
			Points []struct{ Y float64 } `json:"points"`
		} `json:"marks"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &res); err != nil || res.Marks == nil {
		t.Fatalf("GET markup body %s: %v", w.Body.String(), err)
	}
	ys := []float64{}
	for _, m := range res.Marks {
		ys = append(ys, m.Points[0].Y)
	}
	return ys
}

func (h photoHarness) photoBytes(t *testing.T, rel string) []byte {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// The ticket's acceptance criteria over HTTP (#4644): markup is added,
// saved, reopened, changed and saved again, and reverted, and the kept
// original stays byte for byte the photo's first bytes throughout. The second
// save renders from the original, so a mark taken out is gone from the
// photo, not painted over.
func TestPhotoMarkup_ReopenChangeAndRevert(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)
	originalAt := func() string { return h.fileSHA(t, h.metadata(t, rel).OriginalPath) }

	if got := h.keptMarks(t, rel); len(got) != 0 {
		t.Fatalf("an unedited photo carries marks %v", got)
	}
	if w := h.postMarks(rel, "replace", 0.5); w.Code != http.StatusOK {
		t.Fatalf("first save = %d %s", w.Code, w.Body.String())
	}
	if got := h.keptMarks(t, rel); len(got) != 1 || got[0] != 0.5 {
		t.Fatalf("kept marks after the first save = %v, want [0.5]", got)
	}
	if originalAt() != original {
		t.Fatal("the kept original is not the photo's first bytes")
	}
	// The editor draws the kept marks over the original, not over the photo
	// that already shows them.
	base := h.do(http.MethodGet, "/api/v1/photos/edit/markup/base?relPath="+url.QueryEscape(rel), "")
	if base.Code != http.StatusOK || base.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("base = %d %s", base.Code, base.Header().Get("Content-Type"))
	}
	if markupRedAt(t, base.Body.Bytes(), 80, 60) {
		t.Fatal("the base the editor draws over shows the kept mark")
	}

	// Reopened: the line across the middle is erased and one near the top
	// drawn instead.
	if w := h.postMarks(rel, "replace", 0.2); w.Code != http.StatusOK {
		t.Fatalf("second save = %d %s", w.Code, w.Body.String())
	}
	photo := h.photoBytes(t, rel)
	if markupRedAt(t, photo, 80, 60) {
		t.Fatal("the erased mark is still in the photo")
	}
	if !markupRedAt(t, photo, 80, 24) {
		t.Fatal("the new mark is not in the photo")
	}
	if got := h.keptMarks(t, rel); len(got) != 1 || got[0] != 0.2 {
		t.Fatalf("kept marks after the second save = %v, want [0.2]", got)
	}
	if originalAt() != original {
		t.Fatal("the second save changed the kept original")
	}

	// A copy carries its marks flattened and keeps none of its own.
	w, saved := h.drawMarkup(rel, "copy", "pen")
	if w.Code != http.StatusOK {
		t.Fatalf("copy = %d %s", w.Code, w.Body.String())
	}
	if got := h.keptMarks(t, saved); len(got) != 0 {
		t.Fatalf("the copy carries marks %v", got)
	}

	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if got := h.keptMarks(t, rel); len(got) != 0 {
		t.Fatalf("revert left marks %v", got)
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, "shared", ".quark-originals", "sign.jpg.json")); !os.IsNotExist(err) {
		t.Fatalf("revert left the instructions file: %v", err)
	}
}

// Erasing every kept mark and saving puts the original back, byte for byte.
func TestPhotoMarkup_SavingNoMarksReverts(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	if w := h.postMarks(rel, "replace"); w.Code != http.StatusBadRequest {
		t.Fatalf("no marks on a photo that carries none = %d, want 400", w.Code)
	}
	if w := h.postMarks(rel, "replace", 0.5); w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	if w := h.postMarks(rel, "copy"); w.Code != http.StatusBadRequest {
		t.Fatalf("a copy with no marks = %d, want 400", w.Code)
	}
	if w := h.postMarks(rel, "replace"); w.Code != http.StatusOK {
		t.Fatalf("save with every mark erased = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("saving no marks did not put the original back")
	}
	if h.metadata(t, rel).OriginalPath != "" {
		t.Fatal("the original is still kept after the marks were taken back")
	}
}

// Any other edit saved over the photo flattens its marks: they no longer
// describe it, so the editor does not offer them and a later markup draws
// over the edit rather than throwing it away.
func TestPhotoMarkup_AnotherEditDropsTheMarks(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w := h.postMarks(rel, "replace", 0.5); w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	edited := h.photoBytes(t, rel)
	if w, _ := h.saveEdit(rel, "replace", "", edited); w.Code != http.StatusOK {
		t.Fatalf("another edit = %d %s", w.Code, w.Body.String())
	}
	if got := h.keptMarks(t, rel); len(got) != 0 {
		t.Fatalf("marks survived another edit: %v", got)
	}
	if w := h.postMarks(rel, "replace", 0.2); w.Code != http.StatusOK {
		t.Fatalf("markup after another edit = %d %s", w.Code, w.Body.String())
	}
	photo := h.photoBytes(t, rel)
	if !markupRedAt(t, photo, 80, 60) || !markupRedAt(t, photo, 80, 24) {
		t.Fatal("markup over another edit did not draw over it")
	}
	if got := h.keptMarks(t, rel); len(got) != 0 {
		t.Fatalf("markup over another edit kept marks %v it cannot render again", got)
	}
}

// Renaming the photo through the files API keeps its marks (#4644).
func TestPhotoMarkup_MarksFollowARename(t *testing.T) {
	store := photos.NewEditStore()
	h := newPhotoHarness(t, func(d *photos.Deps) { d.PhotoEdits = store })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	store.Watch(photos.WatchParams{Ctx: ctx, Bus: h.deps.EventBus, Registry: h.deps.VFSRegistry})
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)

	if w := h.postMarks(rel, "replace", 0.5); w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	w := h.do(http.MethodPut, "/api/v1/files", `{"oldFilePath":"shared/sign.jpg","newFilePath":"shared/sub/renamed.jpg"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("move = %d %s", w.Code, w.Body.String())
	}
	deadline := time.Now().Add(5 * time.Second)
	for len(h.keptMarks(t, "shared/sub/renamed.jpg")) == 0 {
		if time.Now().After(deadline) {
			t.Fatal("the marks did not follow the photo")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

type signatureJSON struct {
	Aspect  float64 `json:"aspect"`
	Width   float64 `json:"width"`
	Strokes []struct {
		Points []struct{ X, Y float64 } `json:"points"`
	} `json:"strokes"`
}

// lineSignature is one straight stroke across the middle of a box four times
// as wide as it is high.
const lineSignature = `{"aspect":4,"width":0.05,"strokes":[{"points":[{"x":0,"y":0.5},{"x":1,"y":0.5}]}]}`

// savedSignature is the caller's signature, or nil when they have none.
func (h photoHarness) savedSignature(t *testing.T) *signatureJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/markup/signature", "")
	if w.Code != http.StatusOK {
		t.Fatalf("get signature = %d %s", w.Code, w.Body.String())
	}
	var body struct {
		Signature *signatureJSON `json:"signature"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	return body.Signature
}

// A signature is one account's: another account neither reads it nor changes
// or deletes it, and a request without an account has none.
func TestMarkupSignature_PerAccount(t *testing.T) {
	h := newPhotoHarness(t)
	h.signIn(t, "ada")
	if sig := h.savedSignature(t); sig != nil {
		t.Fatalf("a new account has %+v, want none", sig)
	}
	if w := h.do(http.MethodPut, "/api/v1/photos/markup/signature", lineSignature); w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	if sig := h.savedSignature(t); sig == nil || sig.Aspect != 4 || len(sig.Strokes) != 1 || len(sig.Strokes[0].Points) != 2 {
		t.Fatalf("ada's signature = %+v", sig)
	}
	file := filepath.Join(h.filesDir, "users", "ada", storageutil.PhotoSignatureFileName)
	if _, err := os.Stat(file); err != nil {
		t.Fatalf("the signature is not in ada's home: %v", err)
	}

	h.signIn(t, "bob")
	if sig := h.savedSignature(t); sig != nil {
		t.Fatalf("bob reads %+v, want none", sig)
	}
	other := `{"aspect":2,"width":0.02,"strokes":[{"points":[{"x":0.5,"y":0.5}]}]}`
	if w := h.do(http.MethodPut, "/api/v1/photos/markup/signature", other); w.Code != http.StatusOK {
		t.Fatalf("bob's save = %d %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodDelete, "/api/v1/photos/markup/signature", ""); w.Code != http.StatusNoContent {
		t.Fatalf("bob's delete = %d %s", w.Code, w.Body.String())
	}

	h.signIn(t, "ada")
	if sig := h.savedSignature(t); sig == nil || sig.Aspect != 4 {
		t.Fatalf("bob's save and delete reached ada's signature: %+v", sig)
	}
	if w := h.do(http.MethodDelete, "/api/v1/photos/markup/signature", ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", w.Code, w.Body.String())
	}
	if sig := h.savedSignature(t); sig != nil {
		t.Fatalf("after delete = %+v", sig)
	}
	if w := h.do(http.MethodDelete, "/api/v1/photos/markup/signature", ""); w.Code != http.StatusNoContent {
		t.Fatalf("deleting none = %d, want 204", w.Code)
	}

	*h.username = ""
	for _, method := range []string{http.MethodGet, http.MethodPut, http.MethodDelete} {
		if w := h.do(method, "/api/v1/photos/markup/signature", lineSignature); w.Code != http.StatusForbidden {
			t.Errorf("%s with no account = %d, want 403", method, w.Code)
		}
	}
}

func TestMarkupSignature_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	h.signIn(t, "ada")
	for name, body := range map[string]string{
		"no strokes":     `{"aspect":4,"width":0.05,"strokes":[]}`,
		"an empty one":   `{"aspect":4,"width":0.05,"strokes":[{"points":[]}]}`,
		"out of the box": `{"aspect":4,"width":0.05,"strokes":[{"points":[{"x":1.5,"y":0.5}]}]}`,
		"a flat box":     `{"aspect":40,"width":0.05,"strokes":[{"points":[{"x":0.5,"y":0.5}]}]}`,
		"no width":       `{"aspect":4,"width":0,"strokes":[{"points":[{"x":0.5,"y":0.5}]}]}`,
		"not JSON":       `{`,
	} {
		if w := h.do(http.MethodPut, "/api/v1/photos/markup/signature", body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", name, w.Code)
		}
	}
	huge := `{"aspect":4,"width":0.05,"strokes":[{"points":[` +
		strings.Repeat(`{"x":0.5,"y":0.5},`, 1<<16) + `{"x":0.5,"y":0.5}]}]}`
	if w := h.do(http.MethodPut, "/api/v1/photos/markup/signature", huge); w.Code != http.StatusRequestEntityTooLarge {
		t.Errorf("an oversized body = %d, want 413", w.Code)
	}
	if sig := h.savedSignature(t); sig != nil {
		t.Fatalf("a refused save kept %+v", sig)
	}
}

// A placed signature is ordinary pen marks: the client scales each stroke
// into the box the person chose and sends them through POST
// /photos/edit/markup, which saves and reverts them like any markup.
func TestMarkupSignature_PlacedSavesAndReverts(t *testing.T) {
	h := newPhotoHarness(t)
	h.signIn(t, "ada")
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel) // 160x120
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	if w := h.do(http.MethodPut, "/api/v1/photos/markup/signature", lineSignature); w.Code != http.StatusOK {
		t.Fatalf("save signature = %d %s", w.Code, w.Body.String())
	}
	sig := h.savedSignature(t)

	// The box spans 0.1 to 0.9 of the photo's width, 128 px, so at aspect 4
	// it is 32 px high, centered on the middle row.
	const photoW, photoH = 160.0, 120.0
	left, boxW := 0.1, 0.8
	boxH := boxW * photoW / sig.Aspect / photoH
	top := 0.5 - boxH/2
	marks := []map[string]any{}
	for _, stroke := range sig.Strokes {
		points := []map[string]float64{}
		for _, p := range stroke.Points {
			points = append(points, map[string]float64{"x": left + p.X*boxW, "y": top + p.Y*boxH})
		}
		marks = append(marks, map[string]any{
			// The width scales from the box's long side to the photo's.
			"tool": "pen", "points": points, "width": sig.Width * (boxW * photoW) / photoW,
			"color": map[string]int{"r": 255, "g": 0, "b": 0},
		})
	}
	body, _ := json.Marshal(map[string]any{"relPath": rel, "mode": "replace", "markup": map[string]any{"marks": marks}})
	if w := h.do(http.MethodPost, "/api/v1/photos/edit/markup", string(body)); w.Code != http.StatusOK {
		t.Fatalf("save placed signature = %d %s", w.Code, w.Body.String())
	}
	data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	if !markupRedAt(t, data, 80, 60) {
		t.Fatal("the saved photo does not show the signature")
	}
	if markupRedAt(t, data, 80, 20) {
		t.Fatal("the signature reaches outside its box")
	}

	if w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if h.savedSignature(t) == nil {
		t.Fatal("reverting the photo forgot the signature")
	}
}

func TestMarkupSignature_FileIsHidden(t *testing.T) {
	t.Parallel()
	if !storageutil.IsInternalName(storageutil.PhotoSignatureFileName) {
		t.Fatal("the signature file would show in listings")
	}
}
