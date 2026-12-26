package photos_test

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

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
