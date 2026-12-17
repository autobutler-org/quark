package audiobookutil

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func memVFS(t *testing.T, files ...string) vfs.VFS {
	t.Helper()
	fsys := vfstest.NewMemVFS("files")
	ctx := context.Background()
	for _, p := range files {
		if err := fsys.Write(ctx, p, strings.NewReader("audio"), vfs.WriteOptions{}); err != nil {
			t.Fatalf("write %s: %v", p, err)
		}
	}
	return fsys
}

func TestIsSingleFileAudiobook(t *testing.T) {
	cases := []struct {
		path string
		want bool
	}{
		{"Dune.m4b", true},
		{"Music/Pink Floyd/Book.M4B", true},
		{"Audiobooks/Dune.m4b", true},
		{"Audiobooks/ShortStory.mp3", true},
		{"Audio Books/ShortStory.m4a", true},
		{"Books/Lecture.mp3", true},
		{"users/alice/Audiobooks/Story.ogg", true},
		{"Audiobooks/Dune/01.mp3", false}, // subfolder file belongs to folder book
		{"Music/Pink Floyd/01 Breathe.mp3", false},
		{"Downloads/song.mp3", false},
		{".trash/abc/Dune.m4b", false},
		{storageutil.BackupsDir + "/phone/Dune.m4b", false},
		{"Audiobooks/" + storageutil.VersionsDirName + "/Dune.m4b", false},
		{"Audiobooks/cover.jpg", false},
	}
	for _, tc := range cases {
		if got := IsSingleFileAudiobook(tc.path); got != tc.want {
			t.Errorf("IsSingleFileAudiobook(%q) = %v, want %v", tc.path, got, tc.want)
		}
	}
}

func TestHasChapterFilename(t *testing.T) {
	wantTrue := []string{
		"Chapter 1.mp3",
		"Chapter 01 - Arrival.mp3",
		"01 - Chapter 1.mp3",
		"Ch 02.mp3",
		"Ch. 3.mp3",
		"Ch04.mp3",
		"Book_ch12_final.m4a",
		"00 Prologue.mp3",
		"25 - Epilogue.mp3",
	}
	for _, name := range wantTrue {
		if !HasChapterFilename(name) {
			t.Errorf("HasChapterFilename(%q) = false, want true", name)
		}
	}

	wantFalse := []string{
		"01 - Champagne Supernova.mp3",
		"02 Changes.mp3",
		"03 Child in Time.mp3",
		"04 Take Me to Church.mp3",
		"05 Christmas Eve.mp3",
		"01 Part 1.mp3",
		"Track 01.mp3",
		"01 Speak to Me.mp3",
		"Ch.mp3",
	}
	for _, name := range wantFalse {
		if HasChapterFilename(name) {
			t.Errorf("HasChapterFilename(%q) = true, want false", name)
		}
	}
}

func TestNaturalCompare(t *testing.T) {
	input := []string{
		"Chapter 10.mp3",
		"Chapter 2.mp3",
		"Chapter 1.mp3",
		"Chapter 20.mp3",
		"Chapter 3.mp3",
		"chapter 02.mp3",
	}
	slices.SortFunc(input, NaturalCompare)
	want := []string{
		"Chapter 1.mp3",
		"Chapter 2.mp3",
		"chapter 02.mp3",
		"Chapter 3.mp3",
		"Chapter 10.mp3",
		"Chapter 20.mp3",
	}
	if !slices.Equal(input, want) {
		t.Errorf("sorted = %v, want %v", input, want)
	}
}

func TestClassifyFolderLocation(t *testing.T) {
	ctx := context.Background()
	fsys := memVFS(t,
		"Audiobooks/Dune/Chapter 10.mp3",
		"Audiobooks/Dune/Chapter 2.mp3",
		"Audiobooks/Dune/Chapter 1.mp3",
		"Audiobooks/Dune/cover.jpg",
		"Audiobooks/Frank Herbert/Messiah/01.mp3",
		"Books/The Hobbit/01.mp3",
		"Books/The Hobbit/02.mp3",
		"Audiobooks/SingleM4B/Book.m4b",
		"Audiobooks/Loose.mp3",
	)

	// Subfolder under Audiobooks -> audiobook folder, natural order.
	info, err := ClassifyFolder(ctx, fsys, "Audiobooks/Dune", nil)
	if err != nil || !info.IsAudiobook {
		t.Fatalf("ClassifyFolder(Audiobooks/Dune) = %+v, %v; want audiobook", info, err)
	}
	var names []string
	for _, f := range info.Files {
		names = append(names, f.Name)
	}
	if !slices.Equal(names, []string{"Chapter 1.mp3", "Chapter 2.mp3", "Chapter 10.mp3"}) {
		t.Errorf("order = %v, want natural order", names)
	}

	// Deeply nested under Audiobooks.
	if info, err := ClassifyFolder(ctx, fsys, "Audiobooks/Frank Herbert/Messiah", nil); err != nil || !info.IsAudiobook {
		t.Errorf("nested Audiobooks folder = %+v, %v; want audiobook", info, err)
	}

	// Intermediate author folder with no direct audio files -> not a book folder.
	if info, err := ClassifyFolder(ctx, fsys, "Audiobooks/Frank Herbert", nil); err != nil || info.IsAudiobook {
		t.Errorf("author container folder = %+v, %v; want not audiobook", info, err)
	}

	// Subfolder under Books.
	if info, err := ClassifyFolder(ctx, fsys, "Books/The Hobbit", nil); err != nil || !info.IsAudiobook {
		t.Errorf("Books/The Hobbit = %+v, %v; want audiobook", info, err)
	}

	// Folder with only .m4b -> not a folder book (m4b is indexed as single file).
	if info, err := ClassifyFolder(ctx, fsys, "Audiobooks/SingleM4B", nil); err != nil || info.IsAudiobook {
		t.Errorf("m4b-only folder = %+v, %v; want not folder audiobook", info, err)
	}

	// Library root itself is never a folder audiobook.
	if info, err := ClassifyFolder(ctx, fsys, "Audiobooks", nil); err != nil || info.IsAudiobook {
		t.Errorf("Audiobooks root = %+v, %v; want not folder audiobook", info, err)
	}
}

func TestClassifyFolderMusicAlbumVsAudiobook(t *testing.T) {
	ctx := context.Background()
	fsys := memVFS(t,
		"Music/Pink Floyd/Dark Side/01 Speak to Me.mp3",
		"Music/Pink Floyd/Dark Side/02 Breathe.mp3",
		"Music/Pink Floyd/Dark Side/03 Time.mp3",
		"Downloads/Foundation/Chapter 1.mp3",
		"Downloads/Foundation/Chapter 2.mp3",
		"Downloads/Foundation/Chapter 10.mp3",
		"Media/TaggedBook/01.mp3",
		"Media/TaggedBook/02.mp3",
		"Downloads/Mixed/01.mp3",
		"Downloads/Mixed/02.mp3",
	)

	genreByPath := map[string]string{
		"Music/Pink Floyd/Dark Side/01 Speak to Me.mp3": "Progressive Rock",
		"Music/Pink Floyd/Dark Side/02 Breathe.mp3":     "Progressive Rock",
		"Music/Pink Floyd/Dark Side/03 Time.mp3":        "Progressive Rock",
		"Media/TaggedBook/01.mp3":                       "Audiobook",
		"Media/TaggedBook/02.mp3":                       "Books & Spoken",
		"Downloads/Mixed/01.mp3":                        "Audiobook",
		"Downloads/Mixed/02.mp3":                        "Rock",
	}
	readGenre := func(_ context.Context, fi vfs.FileInfo) string {
		return genreByPath[fi.Path]
	}

	// Ordinary multi-track music album must NEVER be misclassified.
	if info, err := ClassifyFolder(ctx, fsys, "Music/Pink Floyd/Dark Side", readGenre); err != nil || info.IsAudiobook {
		t.Errorf("music album = %+v, %v; want NOT audiobook", info, err)
	}

	// Multi-file chapter-named audiobook outside Audiobooks/ without tags.
	if info, err := ClassifyFolder(ctx, fsys, "Downloads/Foundation", readGenre); err != nil || !info.IsAudiobook {
		t.Errorf("chapter-named folder = %+v, %v; want audiobook", info, err)
	}

	// Genre-tagged audiobook folder outside Audiobooks/.
	if info, err := ClassifyFolder(ctx, fsys, "Media/TaggedBook", readGenre); err != nil || !info.IsAudiobook {
		t.Errorf("genre-tagged folder = %+v, %v; want audiobook", info, err)
	}

	// Mixed folder (1 audiobook + 1 rock song) must NOT become a folder audiobook.
	if info, err := ClassifyFolder(ctx, fsys, "Downloads/Mixed", readGenre); err != nil || info.IsAudiobook {
		t.Errorf("mixed folder = %+v, %v; want NOT audiobook", info, err)
	}
}

func TestClassifyFolderBounds(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS("files")
	for i := range MaxFolderEntries + 2 {
		p := fmt.Sprintf("Audiobooks/Huge/%04d.mp3", i)
		if err := fsys.Write(ctx, p, strings.NewReader("a"), vfs.WriteOptions{}); err != nil {
			t.Fatalf("write %s: %v", p, err)
		}
	}
	if info, err := ClassifyFolder(ctx, fsys, "Audiobooks/Huge", nil); err != nil || info.IsAudiobook {
		t.Errorf("oversized folder = %+v, %v; want NOT audiobook", info, err)
	}
}
