package storageutil

import (
	"slices"
	"testing"
)

func TestArchiveExt(t *testing.T) {
	cases := []struct {
		path string
		want string
	}{
		{"archive.zip", ".zip"},
		{"archive.tar.gz", ".tar.gz"},
		{"ARCHIVE.TAR.GZ", ".tar.gz"},
		{"archive.tgz", ".tgz"},
		{"archive.tar.bz2", ".tar.bz2"},
		{"archive.tar.zst", ".tar.zst"},
		{"archive.cbz", ".cbz"},
		{"archive.cbr", ".cbr"},
		{"archive.cb7", ".cb7"},
		{"archive.cbt", ".cbt"},
		{"archive.rar", ".rar"},
		{"archive.7z", ".7z"},
		{"archive.tar", ".tar"},
		{"archive.gz", ".gz"},
		{"file.txt", ".txt"},
	}
	for _, c := range cases {
		got := archiveExt(c.path)
		if got != c.want {
			t.Errorf("archiveExt(%q) = %q; want %q", c.path, got, c.want)
		}
	}
}

func TestArchiveStem_StripsDoubleExtensions(t *testing.T) {
	cases := map[string]string{
		"foo.tar.gz":     "foo",
		"FOO.TAR.GZ":     "FOO",
		"foo.tgz":        "foo",
		"foo.zip":        "foo",
		"a/b/foo.tar":    "foo",
		"foo.rar":        "foo",
		"foo.7z":         "foo",
		"notes.txt.gz":   "notes.txt",
		"foo.bar.zip":    "foo.bar",
		"no-extension":   "no-extension",
		"dir/photos.ZIP": "photos",
		"foo.tar.zst":    "foo",
		"foo.tar.xz":     "foo",
		"foo.tbz2":       "foo",
		"notes.txt.zst":  "notes.txt",
		"comic.cbz":      "comic",
		"comic.cbr":      "comic",
		"comic.cb7":      "comic",
		"comic.cbt":      "comic",
		"app.apk":        "app",
	}
	for name, want := range cases {
		if got := ArchiveStem(name); got != want {
			t.Errorf("ArchiveStem(%q) = %q; want %q", name, got, want)
		}
	}
}

func TestIsSupportedArchive(t *testing.T) {
	for _, name := range []string{
		"a.zip", "a.TAR.GZ", "a.tgz", "a.gz", "a.rar", "a.7z", "a.tar",
		"a.tar.bz2", "a.tbz2", "a.tbz", "a.bz2", "a.tar.xz", "a.txz", "a.xz",
		"a.tar.zst", "a.tzst", "a.zst", "a.cbz", "a.cbr", "a.cb7", "a.cbt", "a.jar", "a.apk", "a.whl",
	} {
		if !IsSupportedArchive(name) {
			t.Errorf("IsSupportedArchive(%q) = false, want true", name)
		}
	}
	for _, name := range []string{"a.txt", "zip", "a.iso", "a.deb", "a.rpm"} {
		if IsSupportedArchive(name) {
			t.Errorf("IsSupportedArchive(%q) = true, want false", name)
		}
	}
}

func TestSupportedArchiveExts_ContainsExpected(t *testing.T) {
	supported := SupportedArchiveExts()
	for _, ext := range []string{".7z", ".gz", ".rar", ".tar", ".tar.gz", ".tgz", ".zip"} {
		if !slices.Contains(supported, ext) {
			t.Errorf("SupportedArchiveExts() missing %q", ext)
		}
	}
}

func TestIsZipArchive(t *testing.T) {
	for _, name := range []string{"a.zip", "a.CBZ", "a.jar", "a.apk", "a.whl"} {
		if !IsZipArchive(name) {
			t.Errorf("IsZipArchive(%q) = false, want true", name)
		}
	}
	for _, name := range []string{"a.7z", "a.cb7", "a.cbr", "a.cbt", "a.tar.gz", "a.rar", "a.zip.txt"} {
		if IsZipArchive(name) {
			t.Errorf("IsZipArchive(%q) = true, want false", name)
		}
	}
}
