// cspell:words MVIMG

package photos_test

import (
	"bytes"
	"errors"
	"io"
	"testing"

	photospkg "github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestExportClip_MotionPhoto: the video embedded in a motion photo is written
// out as <name>.mp4, numbered on a second export, and the photo keeps its
// bytes. A photo with neither a sidecar nor an embedded video, or whose
// embedded video is gone, has no clip (#4520).
func TestExportClip_MotionPhoto(t *testing.T) {
	clip := motionClip(t)
	stripped := microVideoJPEG(photoJPEG(t, 2), clip)
	stripped = stripped[:len(stripped)-len(clip)]
	photos := map[string][]byte{
		"trip/MVIMG_1.jpg":   microVideoJPEG(photoJPEG(t, 1), clip),
		"trip/container.jpg": containerJPEG(photoJPEG(t, 4), clip, []byte("gain map")),
		"trip/motion.heic":   motionHEIC(clip),
		"trip/samsung.jpg":   samsungTrailer(photoJPEG(t, 5), clip),
		"trip/plain.jpg":     photoJPEG(t, 3),
		"trip/shared.jpg":    stripped,
	}
	params := backfillLibrary(t, photos)
	const serial = "USB-PHOTOS"
	fsys, err := vfs.FilesFS(params.Registry, serial)
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(params.Ctx, "keep"); err != nil {
		t.Fatal(err)
	}
	read := func(relPath string) []byte {
		t.Helper()
		f, err := fsys.Open(params.Ctx, relPath)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		b, err := io.ReadAll(f)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	export := func(relPath string) (photospkg.ExportClipResult, error) {
		return photospkg.ExportClip(photospkg.ExportClipParams{
			Ctx: params.Ctx, Registry: params.Registry, Serial: serial, RelPath: relPath, DestDir: "keep",
		})
	}

	for relPath, want := range map[string][]string{
		"trip/MVIMG_1.jpg":   {"keep/MVIMG_1.mp4", "keep/MVIMG_1_(1).mp4"},
		"trip/container.jpg": {"keep/container.mp4"},
		"trip/motion.heic":   {"keep/motion.mp4"},
		"trip/samsung.jpg":   {"keep/samsung.mp4"},
	} {
		for _, wantPath := range want {
			result, err := export(relPath)
			if err != nil {
				t.Fatalf("export %s: %v", relPath, err)
			}
			if result.RelPath != wantPath {
				t.Fatalf("export %s landed at %q, want %q", relPath, result.RelPath, wantPath)
			}
			if !bytes.Equal(read(wantPath), clip) {
				t.Fatalf("%s is not the embedded video", wantPath)
			}
		}
		if !bytes.Equal(read(relPath), photos[relPath]) {
			t.Fatalf("exporting changed %s", relPath)
		}
	}

	for _, relPath := range []string{"trip/plain.jpg", "trip/shared.jpg"} {
		if _, err := export(relPath); !errors.Is(err, photospkg.ErrNoClip) {
			t.Fatalf("export %s: err = %v, want ErrNoClip", relPath, err)
		}
	}
}

// TestExportClip_UnreadableSidecarFallsBackToEmbedded: when a sibling video is
// present beside a motion photo but the caller may not read it, ExportClip
// falls back to the video embedded in the photo. A plain photo with only an
// unreadable sidecar still reports ErrNoClip.
func TestExportClip_UnreadableSidecarFallsBackToEmbedded(t *testing.T) {
	embeddedClip := motionClip(t)
	sidecarBytes := []byte("unreadable-sidecar-video")
	photos := map[string][]byte{
		"trip/MVIMG_1.jpg": microVideoJPEG(photoJPEG(t, 1), embeddedClip),
		"trip/MVIMG_1.mp4": sidecarBytes,
		"trip/live.jpg":    photoJPEG(t, 2),
		"trip/live.mp4":    sidecarBytes,
	}
	params := backfillLibrary(t, photos)
	const serial = "USB-PHOTOS"
	fsys, err := vfs.FilesFS(params.Registry, serial)
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(params.Ctx, "keep"); err != nil {
		t.Fatal(err)
	}

	var checked []string
	denySidecar := func(clipRelPath string) bool {
		checked = append(checked, clipRelPath)
		return false
	}

	result, err := photospkg.ExportClip(photospkg.ExportClipParams{
		Ctx:          params.Ctx,
		Registry:     params.Registry,
		Serial:       serial,
		RelPath:      "trip/MVIMG_1.jpg",
		DestDir:      "keep",
		ClipReadable: denySidecar,
	})
	if err != nil {
		t.Fatalf("export motion photo with unreadable sidecar: %v", err)
	}
	if result.RelPath != "keep/MVIMG_1.mp4" {
		t.Fatalf("export landed at %q, want %q", result.RelPath, "keep/MVIMG_1.mp4")
	}
	if len(checked) != 1 || checked[0] != "trip/MVIMG_1.mp4" {
		t.Fatalf("ClipReadable called with %v, want [trip/MVIMG_1.mp4]", checked)
	}
	f, err := fsys.Open(params.Ctx, result.RelPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, embeddedClip) {
		t.Fatalf("%s does not match the embedded video", result.RelPath)
	}

	checked = nil
	if _, err := photospkg.ExportClip(photospkg.ExportClipParams{
		Ctx:          params.Ctx,
		Registry:     params.Registry,
		Serial:       serial,
		RelPath:      "trip/live.jpg",
		DestDir:      "keep",
		ClipReadable: denySidecar,
	}); !errors.Is(err, photospkg.ErrNoClip) {
		t.Fatalf("export sidecar-only photo with unreadable sidecar: err = %v, want ErrNoClip", err)
	}
	if len(checked) != 1 || checked[0] != "trip/live.mp4" {
		t.Fatalf("ClipReadable called with %v, want [trip/live.mp4]", checked)
	}
}
