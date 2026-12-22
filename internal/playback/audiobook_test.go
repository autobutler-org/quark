package playback_test

// cspell:ignore ALBUMARTIST

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func newPlaybackHarnessWithFiles(t *testing.T, files map[string]string) playbackHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	user := testkit.CreateUser(t, database, "bob")
	testkit.GrantPathAccess(t, database, user.ID, "shared", accessutil.Read)
	for rel, content := range files {
		if err := store.Files.Write(ctx, rel, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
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

func flacTrack(durationSec uint64, comments ...string) string {
	var out bytes.Buffer
	out.WriteString("fLaC")
	si := make([]byte, 34)
	const rate = 44100
	samples := rate * durationSec
	si[10] = byte(rate >> 12)
	si[11] = byte((rate >> 4) & 0xFF)
	si[12] = byte((rate & 0x0F) << 4)
	si[13] = byte((samples >> 32) & 0x0F)
	binary.BigEndian.PutUint32(si[14:18], uint32(samples))
	writeBlock := func(kind byte, last bool, body []byte) {
		b0 := kind & 0x7F
		if last {
			b0 |= 0x80
		}
		n := len(body)
		out.Write([]byte{b0, byte(n >> 16), byte(n >> 8), byte(n)})
		out.Write(body)
	}
	writeBlock(0, false, si)
	var vc bytes.Buffer
	_ = binary.Write(&vc, binary.LittleEndian, uint32(4))
	vc.WriteString("test")
	_ = binary.Write(&vc, binary.LittleEndian, uint32(len(comments)))
	for _, c := range comments {
		_ = binary.Write(&vc, binary.LittleEndian, uint32(len(c)))
		vc.WriteString(c)
	}
	writeBlock(4, true, vc.Bytes())
	return out.String()
}

func TestPlayback_InProgressSeparatesVideosFromAudio(t *testing.T) {
	h := newPlaybackHarnessWithFiles(t, map[string]string{
		"shared/movie.mp4":                "video",
		"shared/HailMary.m4b":             m4bWithChapters("Prologue", "Chapter 1"),
		"shared/Audiobooks/Dune/01.flac":  flacTrack(60, "TITLE=Opening", "ALBUM=Dune", "ARTIST=Frank Herbert"),
		"shared/Audiobooks/Dune/02.flac":  flacTrack(90, "TITLE=Arrival", "ALBUM=Dune", "ARTIST=Frank Herbert"),
		"shared/OrdinaryFolder/notes.txt": "not an audiobook",
	})

	// Save playback state for a video, an .m4b, and a folder audiobook.
	h.state(t, http.MethodPut, "/api/v0/playback", `{"relPath":"shared/movie.mp4","positionMs":15000,"durationMs":120000}`)
	h.state(t, http.MethodPut, "/api/v0/playback", `{"relPath":"shared/HailMary.m4b","positionMs":20000,"durationMs":300000}`)
	h.state(t, http.MethodPut, "/api/v0/playback", `{"relPath":"shared/Audiobooks/Dune","positionMs":75000,"durationMs":150000}`)

	// Ordinary non-audiobook folders are still refused with 404.
	if w := h.do(http.MethodPut, "/api/v0/playback", `{"relPath":"shared/OrdinaryFolder","positionMs":1000,"durationMs":5000}`); w.Code != http.StatusNotFound {
		t.Fatalf("PUT playback on non-audiobook folder = %d, want 404", w.Code)
	}

	// Default (kind omitted) and kind=video return ONLY videos (Continue watching).
	for _, target := range []string{"/api/v0/playback/in-progress", "/api/v0/playback/in-progress?kind=video"} {
		w := h.do(http.MethodGet, target, "")
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s = %d %s", target, w.Code, w.Body.String())
		}
		var entries []playback.InProgress
		if err := json.Unmarshal(w.Body.Bytes(), &entries); err != nil {
			t.Fatalf("decode %s: %v", target, err)
		}
		if len(entries) != 1 || entries[0].RelPath != "shared/movie.mp4" {
			t.Errorf("GET %s = %+v, want only shared/movie.mp4", target, entries)
		}
	}

	// kind=audio returns ONLY audiobooks/audio (Continue listening), marking folder books with isFolder=true.
	w := h.do(http.MethodGet, "/api/v0/playback/in-progress?kind=audio", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET in-progress?kind=audio = %d %s", w.Code, w.Body.String())
	}
	var audioEntries []playback.InProgress
	if err := json.Unmarshal(w.Body.Bytes(), &audioEntries); err != nil {
		t.Fatalf("decode audio in-progress: %v", err)
	}
	byPath := map[string]playback.InProgress{}
	for _, e := range audioEntries {
		byPath[e.RelPath] = e
	}
	if len(byPath) != 2 {
		t.Fatalf("audio in-progress = %+v, want 2 items (HailMary.m4b and Dune)", audioEntries)
	}
	if byPath["shared/HailMary.m4b"].IsFolder {
		t.Errorf("HailMary.m4b IsFolder = true, want false")
	}
	if !byPath["shared/Audiobooks/Dune"].IsFolder {
		t.Errorf("Dune IsFolder = false, want true")
	}

	// Invalid kind is 400.
	if w := h.do(http.MethodGet, "/api/v0/playback/in-progress?kind=podcast", ""); w.Code != http.StatusBadRequest {
		t.Errorf("invalid kind = %d, want 400", w.Code)
	}
}

func TestPlayback_AudiobookManifestAndFolderChapters(t *testing.T) {
	h := newPlaybackHarnessWithFiles(t, map[string]string{
		"shared/Audiobooks/Dune/Chapter 10.flac": flacTrack(120, "TITLE=The Desert", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert"),
		"shared/Audiobooks/Dune/Chapter 2.flac":  flacTrack(90, "TITLE=Arrival", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert"),
		"shared/Audiobooks/Dune/Chapter 1.flac":  flacTrack(60, "TITLE=Prologue", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert"),
		"shared/Audiobooks/Dune/cover.jpg":       "jpeg",
		"shared/Books/Tagged.m4b":                m4bWithChapters("Opening", "Part One"),
	})

	// Folder audiobook manifest orders tracks naturally and accumulates startMs.
	w := h.do(http.MethodGet, "/api/v0/playback/audiobook?relPath="+url.QueryEscape("shared/Audiobooks/Dune"), "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET audiobook folder = %d %s", w.Code, w.Body.String())
	}
	var manifest playback.AudiobookManifest
	if err := json.Unmarshal(w.Body.Bytes(), &manifest); err != nil {
		t.Fatalf("decode manifest: %v", err)
	}
	if !manifest.IsFolder || manifest.Title != "Dune" || !slices.Equal(manifest.Authors, []string{"Frank Herbert"}) || !manifest.HasCover {
		t.Errorf("manifest header = %+v", manifest)
	}
	if manifest.DurationMs != 270_000 {
		t.Errorf("DurationMs = %d, want 270000", manifest.DurationMs)
	}
	if len(manifest.Tracks) != 3 || len(manifest.Chapters) != 3 {
		t.Fatalf("tracks=%d chapters=%d, want 3 each", len(manifest.Tracks), len(manifest.Chapters))
	}
	wantTrackPaths := []string{
		"shared/Audiobooks/Dune/Chapter 1.flac",
		"shared/Audiobooks/Dune/Chapter 2.flac",
		"shared/Audiobooks/Dune/Chapter 10.flac",
	}
	wantStarts := []int64{0, 60_000, 150_000}
	for i := range 3 {
		if manifest.Tracks[i].RelPath != wantTrackPaths[i] || manifest.Tracks[i].StartMs != wantStarts[i] {
			t.Errorf("track[%d] = %+v, want path=%s startMs=%d", i, manifest.Tracks[i], wantTrackPaths[i], wantStarts[i])
		}
		if manifest.Chapters[i].TrackIndex != i || manifest.Chapters[i].BookMs != wantStarts[i] {
			t.Errorf("chapter[%d] = %+v, want trackIndex=%d bookMs=%d", i, manifest.Chapters[i], i, wantStarts[i])
		}
	}

	// A corrected book is named as the library names it (#5228).
	if err := h.queries.SaveBookEdit(context.Background(), db.SaveBookEditParams{
		RelPath: "shared/Audiobooks/Dune",
		Title:   sql.NullString{String: "Dune, read aloud", Valid: true},
		Authors: sql.NullString{String: `["F. Herbert"]`, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	w = h.do(http.MethodGet, "/api/v0/playback/audiobook?relPath="+url.QueryEscape("shared/Audiobooks/Dune"), "")
	var corrected playback.AudiobookManifest
	if err := json.Unmarshal(w.Body.Bytes(), &corrected); err != nil || corrected.Title != "Dune, read aloud" || !slices.Equal(corrected.Authors, []string{"F. Herbert"}) {
		t.Errorf("corrected manifest = %d %+v, %v", w.Code, corrected, err)
	}

	// Opening a chapter file inside the folder promotes to the enclosing folder audiobook.
	w2 := h.do(http.MethodGet, "/api/v0/playback/audiobook?relPath="+url.QueryEscape("shared/Audiobooks/Dune/Chapter 2.flac"), "")
	if w2.Code != http.StatusOK {
		t.Fatalf("GET audiobook via chapter file = %d %s", w2.Code, w2.Body.String())
	}
	var promoted playback.AudiobookManifest
	if err := json.Unmarshal(w2.Body.Bytes(), &promoted); err != nil {
		t.Fatalf("decode promoted: %v", err)
	}
	if !promoted.IsFolder || promoted.RelPath != "shared/Audiobooks/Dune" || len(promoted.Tracks) != 3 {
		t.Errorf("promoted manifest = %+v, want folder manifest for shared/Audiobooks/Dune", promoted)
	}

	// GET /playback/chapters on the folder audiobook returns unified chapters in natural order.
	chResp := h.do(http.MethodGet, "/api/v0/playback/chapters?relPath="+url.QueryEscape("shared/Audiobooks/Dune"), "")
	if chResp.Code != http.StatusOK {
		t.Fatalf("GET folder chapters = %d %s", chResp.Code, chResp.Body.String())
	}
	var folderChapters []playback.Chapter
	if err := json.Unmarshal(chResp.Body.Bytes(), &folderChapters); err != nil {
		t.Fatalf("decode folder chapters: %v", err)
	}
	if len(folderChapters) != 3 || folderChapters[0].Title != "Prologue" || folderChapters[1].StartMs != 60_000 || folderChapters[2].StartMs != 150_000 {
		t.Errorf("folder chapters = %+v", folderChapters)
	}

	// Single-file .m4b audiobook manifest returns its embedded chapters.
	m4bResp := h.do(http.MethodGet, "/api/v0/playback/audiobook?relPath="+url.QueryEscape("shared/Books/Tagged.m4b"), "")
	if m4bResp.Code != http.StatusOK {
		t.Fatalf("GET m4b audiobook = %d %s", m4bResp.Code, m4bResp.Body.String())
	}
	var m4bManifest playback.AudiobookManifest
	if err := json.Unmarshal(m4bResp.Body.Bytes(), &m4bManifest); err != nil {
		t.Fatalf("decode m4b manifest: %v", err)
	}
	if m4bManifest.IsFolder || len(m4bManifest.Tracks) != 1 || len(m4bManifest.Chapters) != 2 || m4bManifest.Chapters[0].Title != "Opening" || m4bManifest.Chapters[1].Title != "Part One" {
		t.Errorf("m4b manifest = %+v", m4bManifest)
	}
}
