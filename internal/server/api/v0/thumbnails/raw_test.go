package v0_thumbnails_test

import (
	"encoding/binary"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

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
	expectJPEG(t, get(engine, "/api/v0/thumbnails/photo.cr2?size=sm"), 96, 96)
	if w := get(engine, "/api/v0/thumbnails/bare.nef?size=sm"); w.Code == http.StatusOK {
		t.Errorf("bare.nef: got 200, want no thumbnail")
	}
}
