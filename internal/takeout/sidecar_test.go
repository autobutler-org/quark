package takeout

// cspell:ignore Fotos metad bearbeitet Metadaten

import (
	"strings"
	"testing"
	"time"
)

// TestSidecarNamingVariants covers every way Takeout names a sidecar that the
// import knows: each photo finds its own, never a neighbor's.
func TestSidecarNamingVariants(t *testing.T) {
	long := "Screenshot_20190704-121314_A very long app name.jpg"
	sidecars := []string{
		"IMG_0001.jpg.json",                                  // the plain form
		"IMG_0002.json",                                      // older exports: no extension
		"IMG_0003.jpg(1).json",                               // duplicate, mark at the end
		"IMG_0003.jpg.json",                                  // the first of that name
		"IMG_0004.jpg.json",                                  // shared with its edited copy
		"IMG_0005.jpg.supplemental-metadata.json",            // 2024 on
		"IMG_0006.jpg.supplemental-metad.json",               // that suffix cut short
		"IMG_0007.jpg.supplemental-metadata(1).json",         // and duplicated
		"IMG_0008.HEIC.json",                                 // a Live Photo's, shared with its video
		"IMG_0009(1).jpg.json",                               // duplicate, mark kept in place
		long[:len(long)-len(".jpg")-4] + ".json",             // a long name, truncated
		"IMG_0010-bearbeitet.jpg.supplemental-metadata.json", // its own, for an edited copy that has one
		"metadata.json",                                      // an album's, never a photo's
	}
	idx := newSidecarIndex(sidecars)
	for media, want := range map[string]string{
		"IMG_0001.jpg":            "IMG_0001.jpg.json",
		"IMG_0002.jpg":            "IMG_0002.json",
		"IMG_0003.jpg":            "IMG_0003.jpg.json",
		"IMG_0003(1).jpg":         "IMG_0003.jpg(1).json",
		"IMG_0004.jpg":            "IMG_0004.jpg.json",
		"IMG_0004-edited.jpg":     "IMG_0004.jpg.json",
		"IMG_0005.jpg":            "IMG_0005.jpg.supplemental-metadata.json",
		"IMG_0006.jpg":            "IMG_0006.jpg.supplemental-metad.json",
		"IMG_0007(1).jpg":         "IMG_0007.jpg.supplemental-metadata(1).json",
		"IMG_0007.jpg":            "",
		"IMG_0008.HEIC":           "IMG_0008.HEIC.json",
		"IMG_0008.MP4":            "IMG_0008.HEIC.json",
		"IMG_0009(1).jpg":         "IMG_0009(1).jpg.json",
		long:                      long[:len(long)-len(".jpg")-4] + ".json",
		"IMG_0010-bearbeitet.jpg": "IMG_0010-bearbeitet.jpg.supplemental-metadata.json",
		"IMG_0011.jpg":            "",
		"IMG_0001.png.jpg":        "",
	} {
		if got := idx.find(media); got != want {
			t.Errorf("sidecar of %q: got %q, want %q", media, got, want)
		}
	}
}

// TestAlbumMetadataIsNotASidecar: an album folder's metadata file, in any of
// the names Takeout gives it, is read for the title and never as a photo's.
func TestAlbumMetadataIsNotASidecar(t *testing.T) {
	for name, want := range map[string]bool{
		"metadata.json": true, "metadata(1).json": true, "Metadaten.json": true,
		"metadata.jpg.json": false, "IMG_1.jpg.json": false,
	} {
		if got := isAlbumMetadata(name); got != want {
			t.Errorf("isAlbumMetadata(%q) = %v, want %v", name, got, want)
		}
	}
}

// TestReadSidecar reads photoTakenTime, written as a string or a number, and
// reads anything else as no date.
func TestReadSidecar(t *testing.T) {
	for raw, want := range map[string]time.Time{
		`{"title":"a.jpg","photoTakenTime":{"timestamp":"1546300800","formatted":"…"}}`: time.Unix(1546300800, 0).UTC(),
		`{"photoTakenTime":{"timestamp":1546300800}}`:                                   time.Unix(1546300800, 0).UTC(),
		`{"title":"a.jpg"}`:                    {},
		`{"photoTakenTime":{"timestamp":"0"}}`: {},
		`not json`:                             {},
		`{"photoTakenTime":{"timestamp":"1546300800"},"pad":"` + strings.Repeat("x", maxJSONBytes) + `"}`: {},
	} {
		if got := readSidecar(strings.NewReader(raw)); !got.Equal(want) {
			t.Errorf("readSidecar(%.60q) = %v, want %v", raw, got, want)
		}
	}
}

// TestFolderKinds: year folders and the archive are in no album, the trash is
// left out, and every other folder is an album.
func TestFolderKinds(t *testing.T) {
	for dir, want := range map[string]folderKind{
		"Takeout/Google Photos/Photos from 2019": folderPlain,
		"Takeout/Google Photos/Fotos von 2019":   folderPlain,
		"Takeout/Google Photos/Archive":          folderPlain,
		"Takeout/Google Photos":                  folderPlain,
		".":                                      folderPlain,
		"Takeout/Google Photos/Trash":            folderTrash,
		"Takeout/Google Photos/Trip to Rome":     folderAlbum,
		"Takeout/Google Photos/Photos from Rome": folderAlbum,
	} {
		if got := kindOf(dir); got != want {
			t.Errorf("kindOf(%q) = %v, want %v", dir, got, want)
		}
	}
}
