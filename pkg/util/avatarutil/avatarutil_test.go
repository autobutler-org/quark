package avatarutil_test

import (
	"bytes"
	"encoding/binary"
	"errors"
	"hash/crc32"
	"image"
	"image/jpeg"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// pngHeader is the signature and IHDR of a PNG declaring w x h pixels, with
// no image data: enough for DecodeConfig, which is all a bomb needs to pass.
func pngHeader(w, h uint32) []byte {
	ihdr := make([]byte, 13)
	binary.BigEndian.PutUint32(ihdr[0:], w)
	binary.BigEndian.PutUint32(ihdr[4:], h)
	ihdr[8], ihdr[9] = 8, 6 // 8-bit RGBA
	chunk := append([]byte("IHDR"), ihdr...)
	out := []byte("\x89PNG\r\n\x1a\n")
	out = binary.BigEndian.AppendUint32(out, 13)
	out = append(out, chunk...)
	return binary.BigEndian.AppendUint32(out, crc32.ChecksumIEEE(chunk))
}

func TestSave_RefusesDecompressionBomb(t *testing.T) {
	dataDir := t.TempDir()
	_, err := avatarutil.Save(avatarutil.SaveParams{
		DataDir: dataDir,
		UserID:  1,
		Source:  bytes.NewReader(pngHeader(20000, 20000)),
	})
	if !errors.Is(err, avatarutil.ErrNotImage) {
		t.Fatalf("Save of a 400-megapixel PNG = %v, want ErrNotImage", err)
	}
	if _, err := os.Stat(filepath.Join(avatarutil.Dir(dataDir), "1.png")); !os.IsNotExist(err) {
		t.Error("a refused upload was stored")
	}
}

func TestRemoveAll(t *testing.T) {
	dataDir := t.TempDir()
	dir := avatarutil.Dir(dataDir)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "3.jpg"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := avatarutil.RemoveAll(avatarutil.RemoveAllParams{DataDir: dataDir}); err != nil {
		t.Fatal(err)
	}
	stat, err := avatarutil.Stat(avatarutil.StatParams{DataDir: dataDir, UserID: 3})
	if err != nil || stat.Exists {
		t.Errorf("Stat after RemoveAll = %+v, %v", stat, err)
	}
}

func smallJPEG(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 32, 32)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestSharedFilesDirAndLegacyFallback(t *testing.T) {
	// Two instances with distinct data dirs whose files/ symlink to one shared root.
	sharedFiles := t.TempDir()
	dataA := t.TempDir()
	dataB := t.TempDir()
	if err := os.Symlink(sharedFiles, filepath.Join(dataA, "files")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(sharedFiles, filepath.Join(dataB, "files")); err != nil {
		t.Fatal(err)
	}

	// Upload via instance A -> stored under shared files/.quark-avatars -> readable from instance B.
	if _, err := avatarutil.Save(avatarutil.SaveParams{
		DataDir: dataA,
		UserID:  42,
		Source:  bytes.NewReader(smallJPEG(t)),
	}); err != nil {
		t.Fatalf("Save on A: %v", err)
	}
	if _, err := os.Stat(filepath.Join(sharedFiles, storageutil.AvatarsDirName, "42.jpg")); err != nil {
		t.Fatalf("avatar not stored in shared files dir: %v", err)
	}
	opened, err := avatarutil.Open(avatarutil.OpenParams{DataDir: dataB, UserID: 42})
	if err != nil {
		t.Fatalf("Open on B: %v", err)
	}
	raw, _ := io.ReadAll(opened.File)
	opened.File.Close()
	if len(raw) == 0 || opened.ContentType != "image/jpeg" {
		t.Fatalf("Open on B returned %d bytes, content-type %q", len(raw), opened.ContentType)
	}

	// Transparent read fallback to legacy <dataDir>/avatars and cleanup on overwrite/remove.
	legacyDir := filepath.Join(dataA, "avatars")
	if err := os.MkdirAll(legacyDir, 0o755); err != nil {
		t.Fatal(err)
	}
	legacyPath := filepath.Join(legacyDir, "99.jpg")
	legacyBytes := smallJPEG(t)
	if err := os.WriteFile(legacyPath, legacyBytes, 0o644); err != nil {
		t.Fatal(err)
	}
	stat, err := avatarutil.Stat(avatarutil.StatParams{DataDir: dataA, UserID: 99})
	if err != nil || !stat.Exists {
		t.Fatalf("legacy Stat = %+v, %v; want Exists=true", stat, err)
	}
	legacyOpen, err := avatarutil.Open(avatarutil.OpenParams{DataDir: dataA, UserID: 99})
	if err != nil {
		t.Fatalf("legacy Open: %v", err)
	}
	gotLegacy, _ := io.ReadAll(legacyOpen.File)
	legacyOpen.File.Close()
	if !bytes.Equal(gotLegacy, legacyBytes) {
		t.Error("legacy Open returned wrong bytes")
	}

	// Saving over a legacy avatar writes to the shared dir and removes the legacy copy.
	if _, err := avatarutil.Save(avatarutil.SaveParams{
		DataDir: dataA,
		UserID:  99,
		Source:  bytes.NewReader(smallJPEG(t)),
	}); err != nil {
		t.Fatalf("Save over legacy: %v", err)
	}
	if _, err := os.Stat(legacyPath); !os.IsNotExist(err) {
		t.Error("legacy avatar was not cleaned up on Save")
	}
	if _, err := os.Stat(filepath.Join(sharedFiles, storageutil.AvatarsDirName, "99.jpg")); err != nil {
		t.Errorf("new avatar missing from shared dir: %v", err)
	}

	// Remove cleans up a legacy-only avatar too.
	legacyOnly := filepath.Join(legacyDir, "100.png")
	if err := os.WriteFile(legacyOnly, []byte("old"), 0o644); err != nil {
		t.Fatal(err)
	}
	removed, err := avatarutil.Remove(avatarutil.RemoveParams{DataDir: dataA, UserID: 100})
	if err != nil || !removed.Removed {
		t.Fatalf("Remove legacy-only = %+v, %v; want Removed=true", removed, err)
	}
	if _, err := os.Stat(legacyOnly); !os.IsNotExist(err) {
		t.Error("legacy-only avatar survived Remove")
	}
}
