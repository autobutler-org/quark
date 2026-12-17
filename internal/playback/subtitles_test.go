// cspell:ignore WEBVTT sbtl

package playback_test

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func files(names ...string) []vfs.FileInfo {
	entries := []vfs.FileInfo{}
	for _, name := range names {
		entries = append(entries, vfs.FileInfo{Name: name, Size: int64(len(name))})
	}
	return entries
}

func TestSidecars_Names(t *testing.T) {
	entries := append(files(
		"Movie.mkv",
		"Movie.srt",
		"Movie.en.srt",
		"Movie.forced.en.vtt",
		"movie.FR.SRT",
		"Movie.eng.sdh.ass",
		"Movie.pt-BR.ssa",
		"Movie.hi.srt",
		"Movie.en.hi.srt",
		"Movie.Director Commentary.en.srt",
		"Movie.default.de.vtt",
		"Movie 2.srt",
		"Movie2.en.srt",
		"Movie.en.sub",
		"Movie.en.txt",
		"Other.en.srt",
	), vfs.FileInfo{Name: "Movie.en.srt.d", IsDir: true}, vfs.FileInfo{Name: "Movie.dir.srt", IsDir: true})

	got := playback.Sidecars("Films", "Movie.mkv", entries)
	want := []playback.Subtitle{
		{RelPath: "Films/Movie.Director Commentary.en.srt", Name: "Movie.Director Commentary.en.srt", Format: "srt", Language: "en", Label: "Director Commentary"},
		{RelPath: "Films/Movie.default.de.vtt", Name: "Movie.default.de.vtt", Format: "vtt", Language: "de"},
		{RelPath: "Films/Movie.en.hi.srt", Name: "Movie.en.hi.srt", Format: "srt", Language: "en", HearingImpaired: true},
		{RelPath: "Films/Movie.en.srt", Name: "Movie.en.srt", Format: "srt", Language: "en"},
		{RelPath: "Films/Movie.eng.sdh.ass", Name: "Movie.eng.sdh.ass", Format: "ass", Language: "en", HearingImpaired: true},
		{RelPath: "Films/Movie.forced.en.vtt", Name: "Movie.forced.en.vtt", Format: "vtt", Language: "en", Forced: true},
		{RelPath: "Films/Movie.hi.srt", Name: "Movie.hi.srt", Format: "srt", Language: "hi"},
		{RelPath: "Films/Movie.pt-BR.ssa", Name: "Movie.pt-BR.ssa", Format: "ssa", Language: "pt-br"},
		{RelPath: "Films/Movie.srt", Name: "Movie.srt", Format: "srt"},
		{RelPath: "Films/movie.FR.SRT", Name: "movie.FR.SRT", Format: "srt", Language: "fr"},
	}
	if len(got) != len(want) {
		t.Fatalf("Sidecars = %d files %+v, want %d", len(got), got, len(want))
	}
	for i := range want {
		want[i].Size = int64(len(want[i].Name))
		if got[i] != want[i] {
			t.Errorf("Sidecars[%d] = %+v, want %+v", i, got[i], want[i])
		}
	}
}

func TestSidecars_RootFolderAndNoExtension(t *testing.T) {
	got := playback.Sidecars("", "clip", files("clip.vtt", "clip.mp4", "clips.vtt"))
	if len(got) != 1 || got[0].RelPath != "clip.vtt" {
		t.Errorf("Sidecars in the root for a video with no extension = %+v, want [clip.vtt]", got)
	}
	if got := playback.Sidecars("a", "Movie.mkv", nil); got == nil || len(got) != 0 {
		t.Errorf("Sidecars with nothing beside it = %#v, want an empty list, not nil", got)
	}
}

// newSubtitleHarness serves the playback routes over a folder holding one
// video and its subtitles, with bob allowed to read the video and only the
// English track.
func newSubtitleHarness(t *testing.T) playbackHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	user := testkit.CreateUser(t, database, "bob")
	for rel, body := range map[string]string{
		"Films/Movie.mkv":      "not really a video",
		"Films/Movie.en.srt":   "1\n00:00:01,000 --> 00:00:02,000\nHello\n",
		"Films/Movie.fr.vtt":   "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nBonjour\n",
		"Films/Movie.notes.md": "not a subtitle",
		"Private/Secret.mkv":   "not really a video",
		"Private/Secret.srt":   "1\n00:00:01,000 --> 00:00:02,000\nShh\n",
	} {
		if err := store.Files.Write(ctx, rel, strings.NewReader(body), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	testkit.GrantPathAccess(t, database, user.ID, "Films/Movie.mkv", accessutil.Read)
	testkit.GrantPathAccess(t, database, user.ID, "Films/Movie.en.srt", accessutil.Read)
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

// subtitles lists the subtitle files beside the video at relPath by name.
func (h playbackHarness) subtitles(t *testing.T, relPath string) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/playback/subtitles?relPath="+relPath, "")
	var listed []playback.Subtitle
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET subtitles for %s = %d %s: %v", relPath, w.Code, w.Body.String(), err)
	}
	names := []string{}
	for _, s := range listed {
		names = append(names, s.Name+":"+s.Language)
	}
	return names
}

func TestSubtitles_List(t *testing.T) {
	h := newSubtitleHarness(t)
	if got := strings.Join(h.subtitles(t, "Films/Movie.mkv"), ","); got != "Movie.en.srt:en,Movie.fr.vtt:fr" {
		t.Errorf("founder's subtitles = %s, want both tracks", got)
	}
	// However the video's path is spelled.
	if got := strings.Join(h.subtitles(t, "/Films/../Films/Movie.mkv"), ","); got != "Movie.en.srt:en,Movie.fr.vtt:fr" {
		t.Errorf("subtitles for an unclean path = %s, want both tracks", got)
	}

	*h.principal = h.user
	if got := strings.Join(h.subtitles(t, "Films/Movie.mkv"), ","); got != "Movie.en.srt:en" {
		t.Errorf("bob's subtitles = %s, want only the track he can read", got)
	}
	// A video the caller cannot read is refused as a missing one, so its
	// subtitles do not say it is there.
	for _, relPath := range []string{"Private/Secret.mkv", "Films/Missing.mkv", "Films", ""} {
		want := http.StatusNotFound
		if relPath == "" {
			want = http.StatusBadRequest
		}
		if w := h.do(http.MethodGet, "/api/v0/playback/subtitles?relPath="+relPath, ""); w.Code != want {
			t.Errorf("bob's subtitles for %q = %d %s, want %d", relPath, w.Code, w.Body.String(), want)
		}
	}
}

func TestSubtitles_File(t *testing.T) {
	h := newSubtitleHarness(t)
	w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Movie.fr.vtt", "")
	if w.Code != http.StatusOK || !strings.HasPrefix(w.Body.String(), "WEBVTT") {
		t.Fatalf("GET the French track = %d %q, want the file", w.Code, w.Body.String())
	}
	if got := w.Header().Get("Content-Type"); got != "text/vtt" {
		t.Errorf("Content-Type of a .vtt = %q, want text/vtt", got)
	}
	w = h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Movie.en.srt", "")
	if got := w.Header().Get("Content-Type"); w.Code != http.StatusOK || got != "text/plain" {
		t.Errorf("GET an .srt = %d with Content-Type %q, want 200 text/plain", w.Code, got)
	}

	// Only subtitle files: the endpoint does not serve the video or anything
	// else beside it.
	for _, relPath := range []string{"Films/Movie.mkv", "Films/Movie.notes.md"} {
		if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath="+relPath, ""); w.Code != http.StatusBadRequest {
			t.Errorf("GET %s = %d, want 400", relPath, w.Code)
		}
	}

	*h.principal = h.user
	if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Movie.en.srt", ""); w.Code != http.StatusOK {
		t.Errorf("bob GET the English track = %d %s, want 200", w.Code, w.Body.String())
	}
	for _, relPath := range []string{"Films/Movie.fr.vtt", "Private/Secret.srt", "Films/Missing.srt", "../../etc/x.srt"} {
		if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath="+relPath, ""); w.Code != http.StatusNotFound {
			t.Errorf("bob GET %s = %d %s, want 404", relPath, w.Code, w.Body.String())
		}
	}
}

func TestSubtitles_EmbeddedListAndServe(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	bob := testkit.CreateUser(t, database, "bob")

	mp4Video := mp4WithSubtitles(true, mp4SubSpec{
		id:         2,
		handler:    "sbtl",
		entryCodec: "tx3g",
		lang3:      "eng",
		samples:    []mp4SubSample{{dur: 2000, data: textSample("From MP4")}},
	})
	for rel, body := range map[string]string{
		"Films/Show.mkv":    mkvMultiTrackFixture(),
		"Films/Show.de.srt": "1\n00:00:01,000 --> 00:00:02,000\nHallo\n",
		"Films/Clip.mp4":    mp4Video,
		"Private/Lock.mkv":  mkvMultiTrackFixture(),
	} {
		if err := store.Files.Write(ctx, rel, strings.NewReader(body), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	testkit.GrantPathAccess(t, database, bob.ID, "Films/Show.mkv", accessutil.Read)

	principal := accessutil.Principal{UserID: founder.ID, IsAdmin: true}
	h := playbackHarness{
		queries:   database.Queries,
		principal: &principal,
		founder:   principal,
		user:      accessutil.Principal{UserID: bob.ID},
		engine: testkit.NewTestEngine(
			testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
			testkit.WithRouter(playback.NewRouter(playback.Deps{
				Database:    database,
				Storage:     store.Service,
				VFSRegistry: store.Registry,
			})),
		),
	}

	// Listing returns sidecar first, then embedded tracks in container order.
	w := h.do(http.MethodGet, "/api/v0/playback/subtitles?relPath=Films/Show.mkv", "")
	var listed []playback.Subtitle
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET subtitles = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if len(listed) != 6 {
		t.Fatalf("listed %d tracks %+v, want 1 sidecar + 5 embedded", len(listed), listed)
	}
	if listed[0].Embedded || listed[0].Name != "Show.de.srt" {
		t.Errorf("listed[0] = %+v, want sidecar first", listed[0])
	}
	if !listed[1].Embedded || listed[1].Track != 1 || listed[1].Language != "en" || listed[1].Format != "vtt" || listed[1].Codec != "srt" || !listed[1].Default {
		t.Errorf("listed[1] = %+v, want embedded English SRT", listed[1])
	}
	if !listed[2].Embedded || listed[2].Track != 2 || listed[2].Language != "fr" || listed[2].Label != "Commentary" || !listed[2].Forced {
		t.Errorf("listed[2] = %+v, want embedded French ASS Commentary", listed[2])
	}
	if !listed[4].Embedded || listed[4].Track != 4 || !listed[4].Unavailable || listed[4].Format != "" || listed[4].Codec != "pgs" {
		t.Errorf("listed[4] = %+v, want unavailable PGS track", listed[4])
	}

	// Serving embedded SRT and ASS tracks streams WebVTT.
	w = h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track=1", "")
	if w.Code != http.StatusOK || !strings.HasPrefix(w.Header().Get("Content-Type"), "text/vtt") || !strings.Contains(w.Body.String(), "Hello there.") {
		t.Fatalf("GET track 1 = %d %q %q", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
	w = h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track=2", "")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "Bonjour,\nmon ami!") {
		t.Fatalf("GET track 2 = %d %q", w.Code, w.Body.String())
	}

	// Serving MP4 embedded track streams WebVTT.
	w = h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Clip.mp4&track=1", "")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "From MP4") {
		t.Fatalf("GET MP4 track 1 = %d %q", w.Code, w.Body.String())
	}

	// Unavailable PGS track -> 400; out-of-range -> 404; bad track param -> 400.
	if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track=4", ""); w.Code != http.StatusBadRequest {
		t.Errorf("GET PGS track = %d, want 400", w.Code)
	}
	if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track=9", ""); w.Code != http.StatusNotFound {
		t.Errorf("GET missing track = %d, want 404", w.Code)
	}
	for _, bad := range []string{"0", "-1", "abc"} {
		if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track="+bad, ""); w.Code != http.StatusBadRequest {
			t.Errorf("GET track=%s = %d, want 400", bad, w.Code)
		}
	}

	// Access control: bob can read Show.mkv's embedded tracks (not its unreadable sidecar),
	// and gets 404 on Private/Lock.mkv.
	principal = h.user
	w = h.do(http.MethodGet, "/api/v0/playback/subtitles?relPath=Films/Show.mkv", "")
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil || len(listed) != 5 || !listed[0].Embedded {
		t.Fatalf("bob GET Show.mkv subtitles = %d %+v (%v), want 5 embedded tracks only", w.Code, listed, err)
	}
	if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Films/Show.mkv&track=1", ""); w.Code != http.StatusOK {
		t.Errorf("bob GET Show.mkv track 1 = %d, want 200", w.Code)
	}
	if w := h.do(http.MethodGet, "/api/v0/playback/subtitles/file?relPath=Private/Lock.mkv&track=1", ""); w.Code != http.StatusNotFound {
		t.Errorf("bob GET Private/Lock.mkv track 1 = %d, want 404", w.Code)
	}
}
