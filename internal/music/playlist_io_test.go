package music_test

// cspell:ignore Antonín Dvořák

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/text/unicode/norm"
)

func TestPlaylistIO_ParseSampleFormats(t *testing.T) {
	t.Run("M3U8 with BOM, attributes, and CP1252 fallback", func(t *testing.T) {
		// Include UTF-8 BOM, CRLF endings, EXTINF attributes, and a CP1252 "Café" line.
		var raw bytes.Buffer
		raw.WriteString("\xef\xbb\xbf#EXTM3U\r\n")
		raw.WriteString("#PLAYLIST:Late Night\r\n")
		raw.WriteString("#EXTINF:215.4 tvg-id=\"1\",Miles Davis - So What\r\n")
		raw.WriteString("..\\Music\\Miles Davis\\01 So What.flac\r\n")
		raw.WriteString("#EXTINF:180,Cafe Band - Caf")
		raw.WriteByte(0xe9) // CP1252 'é'
		raw.WriteString("\r\n")
		raw.WriteString("Music/Caf")
		raw.WriteByte(0xe9)
		raw.WriteString(".mp3\r\n")

		parsed, err := music.ParsePlaylistFile(&raw, "sample.m3u", "")
		if err != nil {
			t.Fatalf("ParsePlaylistFile: %v", err)
		}
		if parsed.Format != music.PlaylistFormatM3U {
			t.Errorf("format = %q, want m3u", parsed.Format)
		}
		if parsed.Title != "Late Night" {
			t.Errorf("title = %q, want Late Night", parsed.Title)
		}
		if len(parsed.Entries) != 2 {
			t.Fatalf("len(entries) = %d, want 2", len(parsed.Entries))
		}
		if parsed.Entries[0].Artist != "Miles Davis" || parsed.Entries[0].Title != "So What" || parsed.Entries[0].DurationMs != 215000 {
			t.Errorf("entry[0] = %+v", parsed.Entries[0])
		}
		if parsed.Entries[1].Title != "Café" || parsed.Entries[1].RawPath != "Music/Café.mp3" {
			t.Errorf("entry[1] = %+v, want CP1252 decoded Café", parsed.Entries[1])
		}
	})

	t.Run("PLS preserves numeric slot order", func(t *testing.T) {
		pls := "[playlist]\n" +
			"File10=Music/Tenth.flac\n" +
			"Title10=Artist Ten - Song Ten\n" +
			"Length10=200\n" +
			"File2=Music/Second.flac\n" +
			"Title2=Artist Two - Song Two\n" +
			"Length2=120\n" +
			"File1=C:\\Users\\Alice\\Music\\First.mp3\n" +
			"Title1=First Song\n" +
			"Length1=-1\n" +
			"NumberOfEntries=3\n" +
			"Version=2\n"

		parsed, err := music.ParsePlaylistFile(strings.NewReader(pls), "classic.pls", "")
		if err != nil {
			t.Fatalf("ParsePlaylistFile PLS: %v", err)
		}
		if parsed.Format != music.PlaylistFormatPLS {
			t.Errorf("format = %q, want pls", parsed.Format)
		}
		if len(parsed.Entries) != 3 {
			t.Fatalf("len(entries) = %d, want 3", len(parsed.Entries))
		}
		gotPaths := []string{parsed.Entries[0].RawPath, parsed.Entries[1].RawPath, parsed.Entries[2].RawPath}
		wantPaths := []string{`C:\Users\Alice\Music\First.mp3`, "Music/Second.flac", "Music/Tenth.flac"}
		for i := range wantPaths {
			if gotPaths[i] != wantPaths[i] {
				t.Errorf("slot[%d] = %q, want %q", i, gotPaths[i], wantPaths[i])
			}
		}
		if parsed.Entries[0].DurationMs != 0 || parsed.Entries[1].DurationMs != 120000 {
			t.Errorf("durations = [%d, %d], want [0, 120000]", parsed.Entries[0].DurationMs, parsed.Entries[1].DurationMs)
		}
	})

	t.Run("XSPF extracts title, location, creator, album, and duration", func(t *testing.T) {
		xspf := `<?xml version="1.0" encoding="UTF-8"?>
<playlist version="1" xmlns="http://xspf.org/ns/0/">
  <title>Jazz Classics</title>
  <trackList>
    <track>
      <location>file:///Users/alice/Music/Miles%20Davis/Kind%20of%20Blue/01%20So%20What.flac</location>
      <title>So What</title>
      <creator>Miles Davis</creator>
      <album>Kind of Blue</album>
      <duration>562000</duration>
    </track>
    <track>
      <location>https://example.org/stream.mp3</location>
      <title>Live Stream</title>
    </track>
  </trackList>
</playlist>`

		parsed, err := music.ParsePlaylistFile(strings.NewReader(xspf), "jazz.xspf", "")
		if err != nil {
			t.Fatalf("ParsePlaylistFile XSPF: %v", err)
		}
		if parsed.Format != music.PlaylistFormatXSPF || parsed.Title != "Jazz Classics" {
			t.Fatalf("parsed = (%q, %q)", parsed.Format, parsed.Title)
		}
		if len(parsed.Entries) != 2 {
			t.Fatalf("len(entries) = %d, want 2", len(parsed.Entries))
		}
		e0 := parsed.Entries[0]
		if e0.Title != "So What" || e0.Artist != "Miles Davis" || e0.Album != "Kind of Blue" || e0.DurationMs != 562000 {
			t.Errorf("entry[0] = %+v", e0)
		}
	})
}

func TestPlaylistIO_BoundedInputAndSecurityGuards(t *testing.T) {
	t.Run("rejects playlist exceeding MaxPlaylistBytes", func(t *testing.T) {
		oversized := strings.Repeat("# comment line padded to grow quickly\n", (music.MaxPlaylistBytes/38)+10)
		_, err := music.ParsePlaylistFile(strings.NewReader(oversized), "huge.m3u8", "")
		if !errors.Is(err, music.ErrPlaylistTooLarge) {
			t.Fatalf("err = %v, want ErrPlaylistTooLarge", err)
		}
	})

	t.Run("rejects playlist exceeding MaxPlaylistEntries", func(t *testing.T) {
		var sb strings.Builder
		sb.WriteString("#EXTM3U\n")
		for i := range music.MaxPlaylistEntries + 1 {
			fmt.Fprintf(&sb, "track_%d.mp3\n", i)
		}
		_, err := music.ParsePlaylistFile(strings.NewReader(sb.String()), "many.m3u8", "")
		if !errors.Is(err, music.ErrTooManyPlaylistEntries) {
			t.Fatalf("err = %v, want ErrTooManyPlaylistEntries", err)
		}
	})

	t.Run("rejects XSPF DTD and entity declarations", func(t *testing.T) {
		xxe := `<?xml version="1.0"?>
<!DOCTYPE playlist [
  <!ENTITY xxe SYSTEM "file:///etc/passwd">
]>
<playlist version="1"><trackList><track><location>&xxe;</location></track></trackList></playlist>`
		_, err := music.ParsePlaylistFile(strings.NewReader(xxe), "evil.xspf", "")
		if !errors.Is(err, music.ErrMalformedPlaylist) {
			t.Fatalf("err = %v, want ErrMalformedPlaylist", err)
		}
	})

	t.Run("rejects unsupported extension", func(t *testing.T) {
		_, err := music.ParsePlaylistFile(strings.NewReader("hello"), "notes.txt", "")
		if !errors.Is(err, music.ErrUnsupportedPlaylistFormat) {
			t.Fatalf("err = %v, want ErrUnsupportedPlaylistFormat", err)
		}
	})
}

func seedRichPlaylistLibrary(t *testing.T, h musicHarness) {
	t.Helper()
	ctx := context.Background()
	q := db.NewQueries(h.database.Db)

	extra := []struct {
		relPath  string
		title    string
		artist   string
		album    string
		durMs    int64
		onDisk   bool
		grantAll bool
	}{
		{
			relPath:  "shared/Miles Davis/Kind of Blue/01 So What.flac",
			title:    "So What",
			artist:   "Miles Davis",
			album:    "Kind of Blue",
			durMs:    562_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/Antonín Dvořák/New World/01 Allegro.flac",
			title:    "Allegro",
			artist:   "Antonín Dvořák",
			album:    "New World",
			durMs:    480_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/Misc/100% Love.mp3",
			title:    "100% Love",
			artist:   "The Specials",
			album:    "Singles",
			durMs:    210_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/AlbumA/01.flac",
			title:    "Opening A",
			artist:   "Artist A",
			album:    "Album A",
			durMs:    180_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/AlbumB/01.flac",
			title:    "Opening B",
			artist:   "Artist B",
			album:    "Album B",
			durMs:    240_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/Dupes/Blue Moon (Studio).flac",
			title:    "Blue Moon",
			artist:   "Billie Holiday",
			album:    "Solitude",
			durMs:    205_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/Dupes/SameName.flac",
			title:    "SameName Short",
			artist:   "Short Band",
			album:    "One",
			durMs:    150_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "shared/Other/SameName.flac",
			title:    "SameName Long",
			artist:   "Long Band",
			album:    "Two",
			durMs:    310_000,
			onDisk:   true,
			grantAll: true,
		},
		{
			relPath:  "private/Vault/Secret Song.flac",
			title:    "Secret Song",
			artist:   "Hidden Artist",
			album:    "Private Vault",
			durMs:    195_000,
			onDisk:   true,
			grantAll: false,
		},
	}

	for _, tr := range extra {
		if tr.onDisk {
			if err := h.files.Write(ctx, tr.relPath, strings.NewReader("audio"), vfs.WriteOptions{}); err != nil {
				t.Fatalf("write %s: %v", tr.relPath, err)
			}
		}
		if _, err := q.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
			Serial:         "",
			RelPath:        tr.relPath,
			Size:           1000,
			Mtime:          1700000000,
			ScannerVersion: music.ScannerVersion,
			Title:          tr.title,
			Artist:         tr.artist,
			AlbumArtist:    tr.artist,
			Album:          tr.album,
			AlbumKey:       tr.album,
			Genre:          "Jazz",
			DurationMs:     sql.NullInt64{Int64: tr.durMs, Valid: true},
			DurationExact:  1,
		}); err != nil {
			t.Fatalf("upsert %s: %v", tr.relPath, err)
		}
	}
}

func TestPlaylistIO_TrickyPathMatchingTable(t *testing.T) {
	h := newMusicHarness(t)
	seedAudioFilesOnDisk(t, h.files)
	seedRichPlaylistLibrary(t, h)
	ctx := context.Background()

	nfdDvorak := norm.NFD.String("D:\\Classical\\Antonín Dvořák\\New World\\01 Allegro.flac")

	cases := []struct {
		name           string
		format         string
		body           string
		wantMatched    int
		wantUnmatched  int
		wantRelPath    string
		wantExact      int
		wantRelocated  int
		wantByTags     int
		wantRemote     int
		wantMissReason string
	}{
		{
			name:        "POSIX relative path from Playlists dir",
			format:      "m3u8",
			body:        "#EXTM3U\n#EXTINF:562,Miles Davis - So What\n../../../shared/Miles Davis/Kind of Blue/01 So What.flac\n",
			wantMatched: 1,
			wantExact:   1,
			wantRelPath: "shared/Miles Davis/Kind of Blue/01 So What.flac",
		},
		{
			name:          "Windows drive letter and backslash separators",
			format:        "m3u",
			body:          "#EXTM3U\r\n#EXTINF:562,Miles Davis - So What\r\nC:\\Users\\Alice\\Music\\Miles Davis\\Kind of Blue\\01 So What.flac\r\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Miles Davis/Kind of Blue/01 So What.flac",
		},
		{
			name:          "UNC Windows share path",
			format:        "m3u",
			body:          "#EXTM3U\n\\\\nas\\audio\\Miles Davis\\Kind of Blue\\01 So What.flac\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Miles Davis/Kind of Blue/01 So What.flac",
		},
		{
			name:          "URL-encoded file URI",
			format:        "xspf",
			body:          `<?xml version="1.0"?><playlist version="1"><trackList><track><location>file://localhost/Users/alice/Music/Miles%20Davis/Kind%20of%20Blue/01%20So%20What.flac</location></track></trackList></playlist>`,
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Miles Davis/Kind of Blue/01 So What.flac",
		},
		{
			name:          "macOS NFD decomposed diacritics match Linux NFC path",
			format:        "m3u8",
			body:          "#EXTM3U\n" + nfdDvorak + "\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Antonín Dvořák/New World/01 Allegro.flac",
		},
		{
			name:          "literal percent sign in filename survives decoding",
			format:        "m3u8",
			body:          "#EXTM3U\nD:\\OldDrive\\Misc\\100% Love.mp3\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Misc/100% Love.mp3",
		},
		{
			name:          "format upgrade mp3 to flac with duration match",
			format:        "m3u8",
			body:          "#EXTM3U\n#EXTINF:563,Miles Davis - So What\n/old/Kind of Blue/01 So What.mp3\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Miles Davis/Kind of Blue/01 So What.flac",
		},
		{
			name:          "duplicate basename disambiguated by duration",
			format:        "pls",
			body:          "[playlist]\nFile1=Z:\\Portable\\SameName.flac\nTitle1=SameName Long\nLength1=311\nNumberOfEntries=1\nVersion=2\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/Other/SameName.flac",
		},
		{
			name:           "generic filename 01.flac not falsely matched without folder or tags",
			format:         "m3u8",
			body:           "#EXTM3U\n/random/unknown_folder/01.flac\n",
			wantMatched:    0,
			wantUnmatched:  1,
			wantMissReason: "Not on this Quark",
		},
		{
			name:          "generic filename 01.flac matches with parent album folder",
			format:        "m3u8",
			body:          "#EXTM3U\nC:\\Music\\AlbumB\\01.flac\n",
			wantMatched:   1,
			wantRelocated: 1,
			wantRelPath:   "shared/AlbumB/01.flac",
		},
		{
			name:        "tag and duration match with remaster noise when path differs completely",
			format:      "xspf",
			body:        `<?xml version="1.0"?><playlist version="1"><trackList><track><location>/completely/gone/track_99.m4a</location><title>Blue Moon (Remastered 2011)</title><creator>Billie Holiday</creator><album>Solitude</album><duration>206000</duration></track></trackList></playlist>`,
			wantMatched: 1,
			wantByTags:  1,
			wantRelPath: "shared/Dupes/Blue Moon (Studio).flac",
		},
		{
			name:           "tag match rejected when duration differs by more than 30s",
			format:         "xspf",
			body:           `<?xml version="1.0"?><playlist version="1"><trackList><track><location>/gone/live.mp3</location><title>Blue Moon</title><creator>Billie Holiday</creator><duration>540000</duration></track></trackList></playlist>`,
			wantMatched:    0,
			wantUnmatched:  1,
			wantMissReason: "Not on this Quark",
		},
		{
			name:           "missing file reported cleanly",
			format:         "m3u8",
			body:           "#EXTM3U\n#EXTINF:240,No Such Artist - Missing Song\n../Music/Missing Song.flac\n",
			wantMatched:    0,
			wantUnmatched:  1,
			wantMissReason: "Not on this Quark",
		},
		{
			name:           "remote stream URL skipped cleanly",
			format:         "m3u8",
			body:           "#EXTM3U\n#EXTINF:-1,Jazz FM\nhttps://stream.example.com/jazz.mp3\n",
			wantMatched:    0,
			wantUnmatched:  1,
			wantRemote:     1,
			wantMissReason: "Remote stream URLs are not supported",
		},
		{
			name:           "private track unreadable by member never matches by path or tags",
			format:         "xspf",
			body:           `<?xml version="1.0"?><playlist version="1"><trackList><track><location>../../../private/Vault/Secret Song.flac</location><title>Secret Song</title><creator>Hidden Artist</creator><album>Private Vault</album><duration>195000</duration></track></trackList></playlist>`,
			wantMatched:    0,
			wantUnmatched:  1,
			wantMissReason: "Not on this Quark",
		},
	}

	h.as(h.member)
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			playlistName := fmt.Sprintf("Case %d", i)
			q := url.Values{
				"name":   {playlistName},
				"format": {tc.format},
			}
			w := httptest.NewRecorder()
			req := httptest.NewRequest(http.MethodPost, "/api/v1/music/playlists/import?"+q.Encode(), strings.NewReader(tc.body))
			req.Header.Set("Content-Type", "text/plain")
			h.engine.ServeHTTP(w, req)
			if w.Code != http.StatusCreated {
				t.Fatalf("POST import = %d (%s), want 201", w.Code, w.Body.String())
			}

			var res music.ImportPlaylistResult
			if err := json.Unmarshal(w.Body.Bytes(), &res); err != nil {
				t.Fatalf("decode response: %v", err)
			}
			if res.MatchedCount != tc.wantMatched || res.UnmatchedCount != tc.wantUnmatched {
				t.Errorf("matched/unmatched = (%d, %d), want (%d, %d); unmatched=%+v",
					res.MatchedCount, res.UnmatchedCount, tc.wantMatched, tc.wantUnmatched, res.Unmatched)
			}
			if res.MatchedExact != tc.wantExact || res.MatchedRelocated != tc.wantRelocated ||
				res.MatchedByTags != tc.wantByTags || res.SkippedRemote != tc.wantRemote {
				t.Errorf("buckets = (exact=%d, reloc=%d, tags=%d, remote=%d), want (%d, %d, %d, %d)",
					res.MatchedExact, res.MatchedRelocated, res.MatchedByTags, res.SkippedRemote,
					tc.wantExact, tc.wantRelocated, tc.wantByTags, tc.wantRemote)
			}
			if tc.wantRelPath != "" {
				if len(res.Playlist.Tracks) != 1 || res.Playlist.Tracks[0].RelPath != tc.wantRelPath || res.Playlist.Tracks[0].Missing {
					t.Errorf("playlist tracks = %+v, want matched %q", res.Playlist.Tracks, tc.wantRelPath)
				}
			}
			if tc.wantMissReason != "" {
				if len(res.Unmatched) != 1 || res.Unmatched[0].Reason != tc.wantMissReason {
					t.Errorf("unmatched = %+v, want reason %q", res.Unmatched, tc.wantMissReason)
				}
			}
		})
	}

	// Confirm the saved file lives only in member's folder.
	if _, err := h.files.Stat(ctx, "users/member/Playlists/Case 0.m3u8"); err != nil {
		t.Errorf("expected saved playlist in member home: %v", err)
	}
}

func TestPlaylistIO_ExportRoundTripAndIsolation(t *testing.T) {
	h := newMusicHarness(t)
	seedAudioFilesOnDisk(t, h.files)
	seedRichPlaylistLibrary(t, h)

	h.as(h.member)
	if code := h.sendJSON(t, http.MethodPost, "/api/v1/music/playlists", map[string]any{
		"name": "Road Trip",
		"tracks": []map[string]string{
			{"serial": "", "relPath": "shared/Miles Davis/Kind of Blue/01 So What.flac"},
			{"serial": "", "relPath": "shared/mixed/1.flac"},
		},
	}, nil); code != http.StatusCreated {
		t.Fatalf("create playlist = %d, want 201", code)
	}

	// Export as M3U8, M3U, PLS, and XSPF and verify each re-imports cleanly.
	for _, tc := range []struct {
		format          string
		wantContentType string
		wantExt         string
		wantSubstring   string
	}{
		{"m3u8", "application/vnd.apple.mpegurl", ".m3u8", "../../../shared/Miles Davis/Kind of Blue/01 So What.flac"},
		{"m3u", "audio/x-mpegurl", ".m3u", "#EXTM3U"},
		{"pls", "audio/x-scpls", ".pls", "File1=../../../shared/Miles Davis/Kind of Blue/01 So What.flac"},
		{"xspf", "application/xspf+xml", ".xspf", "../../../shared/Miles%20Davis/Kind%20of%20Blue/01%20So%20What.flac"},
	} {
		t.Run("export_"+tc.format, func(t *testing.T) {
			w := httptest.NewRecorder()
			req := httptest.NewRequest(
				http.MethodGet,
				"/api/v1/music/playlists/"+url.PathEscape("Road Trip")+"/export?format="+tc.format,
				nil,
			)
			h.engine.ServeHTTP(w, req)
			if w.Code != http.StatusOK {
				t.Fatalf("GET export %s = %d (%s), want 200", tc.format, w.Code, w.Body.String())
			}
			if ct := w.Header().Get("Content-Type"); !strings.Contains(ct, tc.wantContentType) {
				t.Errorf("Content-Type = %q, want %q", ct, tc.wantContentType)
			}
			if cd := w.Header().Get("Content-Disposition"); !strings.Contains(cd, tc.wantExt) {
				t.Errorf("Content-Disposition = %q, want %q", cd, tc.wantExt)
			}
			body := w.Body.String()
			if !strings.Contains(body, tc.wantSubstring) {
				t.Errorf("export body missing %q:\n%s", tc.wantSubstring, body)
			}

			// Re-import the exported file under a new name and verify 2 of 2 matched.
			reimportName := "Reimported " + tc.format
			iw := httptest.NewRecorder()
			importReq := httptest.NewRequest(
				http.MethodPost,
				"/api/v1/music/playlists/import?name="+url.QueryEscape(reimportName)+"&filename="+url.QueryEscape("Road Trip"+tc.wantExt),
				strings.NewReader(body),
			)
			h.engine.ServeHTTP(iw, importReq)
			if iw.Code != http.StatusCreated {
				t.Fatalf("re-import %s = %d (%s), want 201", tc.format, iw.Code, iw.Body.String())
			}
			var res music.ImportPlaylistResult
			if err := json.Unmarshal(iw.Body.Bytes(), &res); err != nil {
				t.Fatalf("decode re-import: %v", err)
			}
			if res.TotalCount != 2 || res.MatchedCount != 2 || res.UnmatchedCount != 0 {
				t.Errorf("round-trip %s = (%d/%d matched, %d unmatched), want 2/2",
					tc.format, res.MatchedCount, res.TotalCount, res.UnmatchedCount)
			}
		})
	}

	// Unsupported format returns 400.
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v1/music/playlists/"+url.PathEscape("Road Trip")+"/export?format=csv", nil))
	if w.Code != http.StatusBadRequest {
		t.Errorf("unsupported export format = %d, want 400", w.Code)
	}

	// Duplicate playlist name on import returns 409.
	dupW := httptest.NewRecorder()
	h.engine.ServeHTTP(dupW, httptest.NewRequest(
		http.MethodPost,
		"/api/v1/music/playlists/import?name="+url.QueryEscape("road trip")+"&format=m3u8",
		strings.NewReader("#EXTM3U\n../../../shared/mixed/1.flac\n"),
	))
	if dupW.Code != http.StatusConflict {
		t.Errorf("duplicate import = %d, want 409", dupW.Code)
	}

	// Oversized upload returns 413 Request Entity Too Large.
	bigW := httptest.NewRecorder()
	bigBody := strings.Repeat("# padded comment line for size limit check\n", (music.MaxPlaylistBytes/43)+10)
	h.engine.ServeHTTP(bigW, httptest.NewRequest(http.MethodPost, "/api/v1/music/playlists/import?name=TooBig&format=m3u8", strings.NewReader(bigBody)))
	if bigW.Code != http.StatusRequestEntityTooLarge {
		t.Errorf("oversized import = %d, want 413", bigW.Code)
	}

	// Admin cannot export member's playlist (strict per-user isolation).
	h.as(h.admin)
	isoW := httptest.NewRecorder()
	h.engine.ServeHTTP(isoW, httptest.NewRequest(http.MethodGet, "/api/v1/music/playlists/"+url.PathEscape("Road Trip")+"/export?format=m3u8", nil))
	if isoW.Code != http.StatusNotFound {
		t.Errorf("admin export of member playlist = %d, want 404", isoW.Code)
	}
}
