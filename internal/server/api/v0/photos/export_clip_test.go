package v0_photos_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func seedFile(t *testing.T, mem *vfstest.MemVFS, p, content string) {
	t.Helper()
	if err := mem.Write(context.Background(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
		t.Fatalf("seed %s: %v", p, err)
	}
}

func readFile(t *testing.T, mem *vfstest.MemVFS, p string) string {
	t.Helper()
	f, err := mem.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer f.Close()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read %s: %v", p, err)
	}
	return string(b)
}

// TestExportClip_CopiesTheClipIntoTheFolder: the clip beside the photo lands
// in the chosen folder under its own name, a second export is numbered rather
// than replacing the first, and the photo and its clip are untouched.
func TestExportClip_CopiesTheClipIntoTheFolder(t *testing.T) {
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	seedFile(t, mem, "/camera/IMG_1.HEIC", "still")
	seedFile(t, mem, "/camera/IMG_1.mov", "clip")
	if err := mem.MkdirAll(ctx, "/keep"); err != nil {
		t.Fatal(err)
	}

	body, _ := json.Marshal(map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "/keep"})
	want := []string{"keep/IMG_1.mov", "keep/IMG_1_(1).mov"}
	for _, wantPath := range want {
		w := doPhotosReq(engine, http.MethodPost, "/api/v0/photos/export-clip", body)
		if w.Code != http.StatusOK {
			t.Fatalf("export returned %d: %s", w.Code, w.Body.String())
		}
		var resp struct {
			RelPath string `json:"relPath"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		if resp.RelPath != wantPath {
			t.Errorf("relPath = %q, want %q", resp.RelPath, wantPath)
		}
		if got := readFile(t, mem, "/"+resp.RelPath); got != "clip" {
			t.Errorf("%s holds %q, want the clip", resp.RelPath, got)
		}
	}
	if got := readFile(t, mem, "/camera/IMG_1.HEIC"); got != "still" {
		t.Errorf("the photo changed: %q", got)
	}
	if got := readFile(t, mem, "/camera/IMG_1.mov"); got != "clip" {
		t.Errorf("the original clip changed: %q", got)
	}
}

func TestExportClip_Refusals(t *testing.T) {
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	seedFile(t, mem, "/camera/IMG_1.HEIC", "still")
	seedFile(t, mem, "/camera/IMG_1.mov", "clip")
	seedFile(t, mem, "/camera/alone.jpg", "still")
	if err := mem.MkdirAll(ctx, "/keep"); err != nil {
		t.Fatal(err)
	}

	for name, tc := range map[string]struct {
		body map[string]string
		want int
	}{
		"a photo with no clip":     {map[string]string{"relPath": "camera/alone.jpg", "destDir": "keep"}, http.StatusNotFound},
		"a folder that is missing": {map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "nowhere"}, http.StatusNotFound},
		"a destination that is a file": {
			map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "camera/alone.jpg"}, http.StatusBadRequest,
		},
		"no relPath": {map[string]string{"destDir": "keep"}, http.StatusBadRequest},
	} {
		t.Run(name, func(t *testing.T) {
			body, _ := json.Marshal(tc.body)
			w := doPhotosReq(engine, http.MethodPost, "/api/v0/photos/export-clip", body)
			if w.Code != tc.want {
				t.Errorf("got %d, want %d: %s", w.Code, tc.want, w.Body.String())
			}
		})
	}
}
