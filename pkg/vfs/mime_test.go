package vfs_test

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestMimeTypeForName_EveryImageExtension walks both of storageutil's image
// lists (#4200). Photos keeps a file only when its MIME type starts with
// image/, so an extension that is an image but has no such type is a photo
// Photos never shows; a new extension that forgets its type fails here.
func TestMimeTypeForName_EveryImageExtension(t *testing.T) {
	for _, exts := range [][]string{storageutil.RawImageExtensions(), storageutil.RasterImageExtensions()} {
		for _, lower := range exts {
			for _, ext := range []string{lower, strings.ToUpper(lower)} {
				if got := vfs.MimeTypeForName("photo" + ext); !strings.HasPrefix(got, "image/") {
					t.Errorf("MimeTypeForName(photo%s) = %q; want an image/ type", ext, got)
				}
			}
		}
	}
}

// TestMimeType_SameInEveryNamespace: a local namespace asked the host's MIME
// database, which knows no camera RAW format, while the storage service asked
// storageutil's table, so the same file was a photo in one and not the other
// (#4200).
func TestMimeType_SameInEveryNamespace(t *testing.T) {
	ctx := context.Background()
	const name = "a.raf"
	const want = "image/x-fuji-raf"

	localRoot := t.TempDir()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{localRoot, filesDir} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("x"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	local, err := vfstest.NewLocalVFS(localRoot, "local")
	if err != nil {
		t.Fatal(err)
	}
	mem := vfstest.NewMemVFS("mem")
	if err := mem.Write(ctx, name, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(&conformanceDetector{mountPoint: mountPoint})

	for label, fsys := range map[string]vfs.VFS{
		"LocalVFS":          local,
		"MemVFS":            mem,
		"StorageServiceVFS": vfs.NewStorageServiceVFS(svc, "files"),
	} {
		info, err := fsys.Stat(ctx, name)
		if err != nil {
			t.Fatalf("%s: Stat: %v", label, err)
		}
		if info.MimeType != want {
			t.Errorf("%s: MimeType = %q; want %q", label, info.MimeType, want)
		}
	}
}
