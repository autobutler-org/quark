package photos_test

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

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
	if !storageutil.IsInternalName(storageutil.PhotoSignatureFileName) {
		t.Fatal("the signature file would show in listings")
	}
}
