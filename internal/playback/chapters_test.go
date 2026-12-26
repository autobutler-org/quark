// cspell:ignore WEBVTT ufeff matroskachapters Casse chpl

package playback_test

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

const ogmChapters = "\ufeffCHAPTER01=00:00:00.000\nCHAPTER01NAME=Opening\nCHAPTER02=00:05:30.500\nCHAPTER02NAME=The Heist\r\n" +
	"CHAPTER03=01:02:03.000\nCHAPTER03NAME=\nCHAPTER04NAME=No time\nIGNORED=1\n"

const vttChapters = "WEBVTT\n\nNOTE written by hand\n\n1\n00:00.000 --> 05:30.500\nOpening\n\n" +
	"chapter-2\n00:05:30.500 --> 01:02:03.000 align:start\nThe\nHeist\n\n01:02:03.000 --> 01:10:00.000\n\n"

const matroskaChapters = `<?xml version="1.0"?>
<!-- <!DOCTYPE Chapters SYSTEM "matroskachapters.dtd"> -->
<Chapters>
  <EditionEntry>
    <EditionFlagHidden>1</EditionFlagHidden>
    <ChapterAtom><ChapterTimeStart>00:00:01.000000000</ChapterTimeStart></ChapterAtom>
  </EditionEntry>
  <EditionEntry>
    <EditionFlagDefault>1</EditionFlagDefault>
    <ChapterAtom>
      <ChapterTimeStart>00:05:30.500000000</ChapterTimeStart>
      <ChapterDisplay><ChapterString>The Heist</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay>
      <ChapterDisplay><ChapterString>Le Casse</ChapterString><ChapterLanguage>fre</ChapterLanguage></ChapterDisplay>
      <ChapterAtom><ChapterTimeStart>00:06:00.000000000</ChapterTimeStart></ChapterAtom>
    </ChapterAtom>
    <ChapterAtom>
      <ChapterTimeStart>00:00:00.000000000</ChapterTimeStart>
      <ChapterDisplay><ChapterString>Opening</ChapterString></ChapterDisplay>
    </ChapterAtom>
    <ChapterAtom>
      <ChapterTimeStart>00:30:00.000000000</ChapterTimeStart>
      <ChapterFlagHidden>1</ChapterFlagHidden>
    </ChapterAtom>
    <ChapterAtom>
      <ChapterTimeStart>00:40:00.000000000</ChapterTimeStart>
      <ChapterFlagEnabled>0</ChapterFlagEnabled>
    </ChapterAtom>
    <ChapterAtom><ChapterTimeStart>01:02:03.000000000</ChapterTimeStart></ChapterAtom>
  </EditionEntry>
</Chapters>
`

func readChapters(t *testing.T, body, format string) []playback.Chapter {
	t.Helper()
	chapters, err := playback.ReadChapters(strings.NewReader(body), format)
	if err != nil {
		t.Fatalf("ReadChapters(%s) = %v", format, err)
	}
	return chapters
}

func TestReadChapters_Formats(t *testing.T) {
	want := []playback.Chapter{
		{StartMs: 0, Title: "Opening"},
		{StartMs: 330500, Title: "The Heist"},
		{StartMs: 3723000},
	}
	for format, body := range map[string]string{"txt": ogmChapters, "vtt": vttChapters, "xml": matroskaChapters} {
		if got := readChapters(t, body, format); !slices.Equal(got, want) {
			t.Errorf("ReadChapters(%s) = %+v, want %+v", format, got, want)
		}
	}
}

func TestReadChapters_EmptyIsNotNil(t *testing.T) {
	for format, body := range map[string]string{"txt": "", "vtt": "WEBVTT\n", "xml": "<Chapters/>"} {
		if got := readChapters(t, body, format); got == nil || len(got) != 0 {
			t.Errorf("ReadChapters(%s) of no chapters = %#v, want an empty list", format, got)
		}
	}
}

func TestReadChapters_RefusesBadFiles(t *testing.T) {
	for _, tc := range []struct{ name, format, body string }{
		{"unknown format", "srt", ogmChapters},
		{"bad OGM time", "txt", "CHAPTER01=12:99:00.000\n"},
		{"bad cue time", "vtt", "WEBVTT\n\nnope --> 00:01.000\nx\n"},
		{"broken XML", "xml", "<Chapters><EditionEntry>"},
		{"bad XML time", "xml", "<Chapters><EditionEntry><ChapterAtom><ChapterTimeStart>x</ChapterTimeStart></ChapterAtom></EditionEntry></Chapters>"},
		{"past the size bound", "txt", "CHAPTER01=00:00:00.000\n" + strings.Repeat("#", 1<<20)},
		{"one huge line", "vtt", strings.Repeat("x", 2<<20)},
		{"too many chapters", "txt", func() string {
			var b strings.Builder
			for i := range 1001 {
				b.WriteString("CHAPTER" + strconv.Itoa(i) + "=00:00:01.000\n")
			}
			return b.String()
		}()},
	} {
		if _, err := playback.ReadChapters(strings.NewReader(tc.body), tc.format); !errors.Is(err, playback.ErrInvalidChapters) {
			t.Errorf("%s: err = %v, want ErrInvalidChapters", tc.name, err)
		}
	}
}

func TestReadChapters_ClipsLongTitles(t *testing.T) {
	got := readChapters(t, "CHAPTER01=00:00:00.000\nCHAPTER01NAME="+strings.Repeat("é", 300)+"\n", "txt")
	if len(got) != 1 || len(got[0].Title) > 256 || !strings.HasPrefix(got[0].Title, "éé") || !strings.HasSuffix(got[0].Title, "é") {
		t.Errorf("a long title = %q (%d bytes), want it cut on a rune boundary at 256 bytes", got[0].Title, len(got[0].Title))
	}
}

func TestChapterSidecar(t *testing.T) {
	for _, tc := range []struct {
		entries    []vfs.FileInfo
		name, kind string
	}{
		{files("Movie.mkv", "Movie.chapters.vtt", "Movie.CHAPTERS.txt", "Movie.chapters.xml"), "Movie.chapters.xml", "xml"},
		{files("Movie.mkv", "Movie.chapters.vtt", "movie.Chapters.TXT"), "movie.Chapters.TXT", "txt"},
		{files("Movie.mkv", "Movie.chapters.vtt"), "Movie.chapters.vtt", "vtt"},
		{files("Movie.mkv", "Movie.en.chapters.txt", "Movie 2.chapters.txt", "Movie.chapters.srt", "Movie.chapters.txt.bak"), "", ""},
		{append(files("Movie.mkv"), vfs.FileInfo{Name: "Movie.chapters.xml", IsDir: true}), "", ""},
	} {
		name, kind, ok := playback.ChapterSidecar("Movie.mkv", tc.entries)
		if name != tc.name || kind != tc.kind || ok != (tc.name != "") {
			t.Errorf("ChapterSidecar(%v) = %q, %q, %v; want %q, %q", tc.entries, name, kind, ok, tc.name, tc.kind)
		}
	}
}

func TestSidecars_LeavesChapterFilesOut(t *testing.T) {
	got := playback.Sidecars("", "Movie.mkv", files("Movie.chapters.vtt", "Movie.CHAPTERS.vtt", "Movie.en.vtt", "Movie.chapters.srt"))
	names := []string{}
	for _, s := range got {
		names = append(names, s.Name)
	}
	if strings.Join(names, ",") != "Movie.chapters.srt,Movie.en.vtt" {
		t.Errorf("Sidecars = %v, want the chapter .vtt files left out", names)
	}
}

// FuzzReadChapters feeds every parser arbitrary bytes: none may panic, and
// whatever comes back is bounded and in order.
func FuzzReadChapters(f *testing.F) {
	for _, seed := range []string{ogmChapters, vttChapters, matroskaChapters, "", "CHAPTER=", "-->", "<Chapters><EditionEntry><ChapterAtom>"} {
		f.Add(seed)
	}
	f.Fuzz(func(t *testing.T, body string) {
		for _, format := range playback.ChapterFormats {
			chapters, err := playback.ReadChapters(strings.NewReader(body), format)
			if err != nil {
				if !errors.Is(err, playback.ErrInvalidChapters) {
					t.Fatalf("ReadChapters(%s) = %v, want ErrInvalidChapters on failure", format, err)
				}
				continue
			}
			if len(chapters) > 1000 {
				t.Fatalf("ReadChapters(%s) gave %d chapters", format, len(chapters))
			}
			for i, chapter := range chapters {
				if chapter.StartMs < 0 || len(chapter.Title) > 256 || (i > 0 && chapter.StartMs < chapters[i-1].StartMs) {
					t.Fatalf("ReadChapters(%s)[%d] = %+v", format, i, chapter)
				}
			}
		}
	})
}

// newChapterHarness serves the playback routes over a folder of videos with
// chapter files, bob allowed to read the videos but only one chapter file.
func newChapterHarness(t *testing.T) playbackHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	user := testkit.CreateUser(t, database, "bob")
	for rel, body := range map[string]string{
		"Films/Heist.mkv":              "not really a video",
		"Films/Heist.chapters.xml":     matroskaChapters,
		"Films/Heist.chapters.txt":     "CHAPTER01=00:00:09.000\n",
		"Films/Plain.mp4":              "not really a video",
		"Films/Broken.mp4":             "not really a video",
		"Films/Broken.chapters.txt":    "CHAPTER01=not a time\n",
		"Films/Private.mp4":            "not really a video",
		"Films/Private.chapters.vtt":   vttChapters,
		"Films/Readable.mp4":           "not really a video",
		"Films/Readable.chapters.vtt":  vttChapters,
		"Films/Tracked.mp4":            mp4WithChapterTrack("", "Cold Open", "Act One"),
		"Films/Edited.mkv":             mkvWithChapters(matroskaFixture),
		"Films/Corrected.mkv":          mkvWithChapters(matroskaFixture),
		"Films/Corrected.chapters.txt": "CHAPTER01=00:00:00.000\nCHAPTER01NAME=Fixed by hand\n",
		"Books/Tagged.m4b":             m4bWithChapters("Prologue", "Part One"),
		"Books/Sidecar.mp3":            "not really audio",
		"Books/Sidecar.chapters.txt":   "CHAPTER01=00:00:00.000\nCHAPTER01NAME=From the sidecar\n",
		"Books/Garbage.mp3":            "not really audio",
	} {
		if err := store.Files.Write(ctx, rel, strings.NewReader(body), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	for _, rel := range []string{"Films/Heist.mkv", "Films/Private.mp4", "Films/Readable.mp4", "Films/Readable.chapters.vtt"} {
		testkit.GrantPathAccess(t, database, user.ID, rel, accessutil.Read)
	}
	h := playbackHarness{
		queries:   database.Queries,
		principal: &accessutil.Principal{},
		founder:   accessutil.Principal{UserID: founder.ID, IsAdmin: true},
		user:      accessutil.Principal{UserID: user.ID},
	}
	*h.principal = h.founder
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *h.principal }),
		testkit.WithRouter(playback.NewRouter(playback.Deps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)
	return h
}

// chapters lists the chapter titles of the video at relPath.
func (h playbackHarness) chapters(t *testing.T, relPath string) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/playback/chapters?relPath="+relPath, "")
	var listed []playback.Chapter
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil || listed == nil {
		t.Fatalf("GET chapters for %s = %d %s: %v", relPath, w.Code, w.Body.String(), err)
	}
	titles := []string{}
	for _, c := range listed {
		titles = append(titles, c.Title)
	}
	return titles
}

func TestChapters_Route(t *testing.T) {
	h := newChapterHarness(t)
	// The XML wins over the text file beside it.
	if got := strings.Join(h.chapters(t, "Films/Heist.mkv"), ","); got != "Opening,The Heist," {
		t.Errorf("Heist chapters = %q, want the XML's three", got)
	}
	for _, relPath := range []string{"Films/Plain.mp4", "Films/Broken.mp4"} {
		if got := h.chapters(t, relPath); len(got) != 0 {
			t.Errorf("chapters for %s = %v, want none", relPath, got)
		}
	}

	// A video with no chapter file gives the chapters stored inside it.
	for relPath, want := range map[string]string{"Films/Tracked.mp4": "Cold Open,Act One", "Films/Edited.mkv": "Opening,The Heist"} {
		if got := strings.Join(h.chapters(t, relPath), ","); got != want {
			t.Errorf("embedded chapters of %s = %q, want %q", relPath, got, want)
		}
	}
	// A chapter file beside the video wins over the chapters inside it.
	if got := strings.Join(h.chapters(t, "Films/Corrected.mkv"), ","); got != "Fixed by hand" {
		t.Errorf("Corrected chapters = %q, want the sidecar's", got)
	}

	*h.principal = h.user
	if got := h.chapters(t, "Films/Private.mp4"); len(got) != 0 {
		t.Errorf("bob's chapters from a file he cannot read = %v, want none", got)
	}
	if got := h.chapters(t, "Films/Readable.mp4"); len(got) != 3 {
		t.Errorf("bob's chapters from a readable file = %v, want three", got)
	}
	for relPath, want := range map[string]int{"Films/Plain.mp4": 404, "Films/Missing.mp4": 404, "": 400} {
		if w := h.do(http.MethodGet, "/api/v1/playback/chapters?relPath="+relPath, ""); w.Code != want {
			t.Errorf("bob's chapters for %q = %d, want %d", relPath, w.Code, want)
		}
	}
}

// box is an MP4 box called name holding body.
func box(name string, body ...string) string {
	b := strings.Join(body, "")
	return string(binary.BigEndian.AppendUint32(nil, uint32(8+len(b)))) + name + b
}

// m4bWithChapters is a minimal M4B whose Nero chapter list (version 0) holds
// titles, a minute apart.
func m4bWithChapters(titles ...string) string {
	list := "\x00\x00\x00\x00" + string(rune(len(titles)))
	for i, title := range titles {
		start := binary.BigEndian.AppendUint64(nil, uint64(i)*60*10_000_000)
		list += string(start) + string(rune(len(title))) + title
	}
	mvhd := box("mvhd", strings.Repeat("\x00", 12)+"\x00\x00\x03\xe8"+"\x00\x00\x00\x78"+strings.Repeat("\x00", 80))
	return box("ftyp", "M4B \x00\x00\x00\x00M4B isom") + box("moov", mvhd, box("udta", box("chpl", list))) + box("mdat", strings.Repeat("\x00", 64))
}

func TestChapters_RouteAudio(t *testing.T) {
	h := newChapterHarness(t)
	// An audiobook with no chapter file gives the chapters in its tags.
	if got := strings.Join(h.chapters(t, "Books/Tagged.m4b"), ","); got != "Prologue,Part One" {
		t.Errorf("tagged chapters = %q, want Prologue,Part One", got)
	}
	// A chapter file beside the audio wins over its tags.
	if got := strings.Join(h.chapters(t, "Books/Sidecar.mp3"), ","); got != "From the sidecar" {
		t.Errorf("sidecar chapters = %q, want the sidecar's", got)
	}
	// Tags that cannot be read give no chapters, not an error.
	if got := h.chapters(t, "Books/Garbage.mp3"); len(got) != 0 {
		t.Errorf("chapters of unreadable tags = %v, want none", got)
	}
	*h.principal = h.user
	if w := h.do(http.MethodGet, "/api/v1/playback/chapters?relPath=Books/Tagged.m4b", ""); w.Code != http.StatusNotFound {
		t.Errorf("bob's chapters for an audiobook he cannot read = %d, want 404", w.Code)
	}
}
