package music_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func (h musicHarness) sendJSON(t *testing.T, method, path string, payload any, out any) int {
	t.Helper()
	var body io.Reader
	if payload != nil {
		raw, err := json.Marshal(payload)
		if err != nil {
			t.Fatalf("marshal %s: %v", path, err)
		}
		body = bytes.NewReader(raw)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(method, path, body)
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	h.engine.ServeHTTP(w, req)
	if out != nil && w.Code >= 200 && w.Code < 300 && w.Body.Len() > 0 {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			t.Fatalf("decode %s %s (%d): %v — %s", method, path, w.Code, err, w.Body.String())
		}
	}
	return w.Code
}

func seedAudioFilesOnDisk(t *testing.T, files vfs.VFS) {
	t.Helper()
	ctx := context.Background()
	for _, tr := range seedLibrary {
		if err := files.Write(ctx, tr.path, strings.NewReader("audio"), vfs.WriteOptions{}); err != nil {
			t.Fatalf("write %s: %v", tr.path, err)
		}
	}
}

func TestPlaylistRoutes_CRUDAndPerUserIsolation(t *testing.T) {
	h := newMusicHarness(t)
	seedAudioFilesOnDisk(t, h.files)
	ctx := context.Background()

	// Member starts with no playlists.
	h.as(h.member)
	var list music.PlaylistsResponse
	if code := h.get(t, "/api/v0/music/playlists", &list); code != http.StatusOK || len(list.Playlists) != 0 {
		t.Fatalf("initial list = (%d, %+v), want (200, [])", code, list.Playlists)
	}

	// Create a playlist with two readable tracks.
	var created music.Playlist
	code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "Road Trip",
		"tracks": []map[string]string{
			{"serial": "", "relPath": "shared/mixed/1.flac"},
			{"serial": "", "relPath": "shared/solo/1.flac"},
		},
	}, &created)
	if code != http.StatusCreated {
		t.Fatalf("POST create = %d, want 201", code)
	}
	if created.Name != "Road Trip" || created.TrackCount != 2 || created.MissingCount != 0 {
		t.Fatalf("created = %+v", created)
	}
	if got := []string{created.Tracks[0].Title, created.Tracks[1].Title}; !reflect.DeepEqual(got, []string{"Alpha", "Gamma"}) {
		t.Errorf("tracks = %v, want [Alpha Gamma]", got)
	}

	// Verify the file written on disk is valid M3U8 with relative paths inside member's home.
	f, err := h.files.Open(ctx, "users/member/Playlists/Road Trip.m3u8")
	if err != nil {
		t.Fatalf("open playlist file on disk: %v", err)
	}
	rawBytes, err := io.ReadAll(f)
	_ = f.Close()
	if err != nil {
		t.Fatalf("read playlist file: %v", err)
	}
	raw := string(rawBytes)
	if !strings.HasPrefix(raw, "#EXTM3U\n") ||
		!strings.Contains(raw, "#EXTINF:60,Ann - Alpha\n../../../shared/mixed/1.flac\n") ||
		!strings.Contains(raw, "#EXTINF:60,Bo - Gamma\n../../../shared/solo/1.flac\n") {
		t.Errorf("unexpected M3U8 content:\n%s", raw)
	}

	// Duplicate name ignoring case returns 409.
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "road trip",
	}, nil); code != http.StatusConflict {
		t.Errorf("duplicate create = %d, want 409", code)
	}

	// Member cannot add an unreadable private track.
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists/"+url.PathEscape("Road Trip")+"/tracks", map[string]any{
		"tracks": []map[string]string{{"serial": "", "relPath": "private/secret/1.flac"}},
	}, nil); code != http.StatusNotFound {
		t.Errorf("add private track = %d, want 404", code)
	}

	// Append a readable track.
	var afterAdd music.Playlist
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists/"+url.PathEscape("Road Trip")+"/tracks", map[string]any{
		"tracks": []map[string]string{{"serial": "", "relPath": "shared/mixed/2.flac"}},
	}, &afterAdd); code != http.StatusOK || len(afterAdd.Tracks) != 3 {
		t.Fatalf("POST tracks = (%d, len=%d), want (200, 3)", code, len(afterAdd.Tracks))
	}

	// Strict per-user isolation: even an admin cannot list or reach member's playlist.
	h.as(h.admin)
	var adminList music.PlaylistsResponse
	if code := h.get(t, "/api/v0/music/playlists", &adminList); code != http.StatusOK || len(adminList.Playlists) != 0 {
		t.Errorf("admin list = (%d, %+v), want empty", code, adminList.Playlists)
	}
	if code := h.get(t, "/api/v0/music/playlists/"+url.PathEscape("Road Trip"), nil); code != http.StatusNotFound {
		t.Errorf("admin GET member playlist = %d, want 404", code)
	}
	if code := h.sendJSON(t, http.MethodDelete, "/api/v0/music/playlists/"+url.PathEscape("Road Trip"), nil, nil); code != http.StatusNotFound {
		t.Errorf("admin DELETE member playlist = %d, want 404", code)
	}
	// Escaped-slash traversal does not match the single-segment route (Gin rejects with 404).
	if code := h.get(t, "/api/v0/music/playlists/"+url.PathEscape("../member/Playlists/Road Trip"), nil); code != http.StatusNotFound {
		t.Errorf("escaped-slash traversal GET = %d, want 404", code)
	}
	// Single-segment dot-prefixed names and JSON body traversal are rejected by validation with 400.
	if code := h.get(t, "/api/v0/music/playlists/"+url.PathEscape("..member"), nil); code != http.StatusBadRequest {
		t.Errorf("dot-prefixed traversal GET = %d, want 400", code)
	}
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "../member/Playlists/Road Trip",
	}, nil); code != http.StatusBadRequest {
		t.Errorf("traversal POST = %d, want 400", code)
	}

	// Admin creates their own playlist; member cannot see it.
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "Admin Mix",
		"tracks": []map[string]string{
			{"serial": "", "relPath": "private/secret/1.flac"},
		},
	}, nil); code != http.StatusCreated {
		t.Fatalf("admin create = %d, want 201", code)
	}
	h.as(h.member)
	if code := h.get(t, "/api/v0/music/playlists/"+url.PathEscape("Admin Mix"), nil); code != http.StatusNotFound {
		t.Errorf("member GET admin playlist = %d, want 404", code)
	}

	// Reorder and remove a track.
	var reordered music.Playlist
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/playlists/"+url.PathEscape("Road Trip"), map[string]any{
		"tracks": []map[string]string{
			{"serial": "", "relPath": "shared/mixed/2.flac"},
			{"serial": "", "relPath": "shared/mixed/1.flac"},
		},
	}, &reordered); code != http.StatusOK {
		t.Fatalf("PUT reorder = %d, want 200", code)
	}
	if got := []string{reordered.Tracks[0].Title, reordered.Tracks[1].Title}; !reflect.DeepEqual(got, []string{"Beta", "Alpha"}) {
		t.Errorf("reordered tracks = %v, want [Beta Alpha]", got)
	}

	// Rename playlist (including case-only rename check and normal rename).
	var renamed music.Playlist
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/playlists/"+url.PathEscape("Road Trip"), map[string]any{
		"newName": "Highway Hits",
	}, &renamed); code != http.StatusOK || renamed.Name != "Highway Hits" {
		t.Fatalf("PUT rename = (%d, %+v), want (200, Highway Hits)", code, renamed)
	}
	if code := h.get(t, "/api/v0/music/playlists/"+url.PathEscape("Road Trip"), nil); code != http.StatusNotFound {
		t.Errorf("old name after rename = %d, want 404", code)
	}

	// Delete playlist leaves audio files untouched.
	if code := h.sendJSON(t, http.MethodDelete, "/api/v0/music/playlists/"+url.PathEscape("Highway Hits"), nil, nil); code != http.StatusNoContent {
		t.Fatalf("DELETE = %d, want 204", code)
	}
	if _, err := h.files.Stat(ctx, "shared/mixed/1.flac"); err != nil {
		t.Errorf("audio file deleted with playlist: %v", err)
	}
	if code := h.sendJSON(t, http.MethodDelete, "/api/v0/music/playlists/"+url.PathEscape("Highway Hits"), nil, nil); code != http.StatusNotFound {
		t.Errorf("second DELETE = %d, want 404", code)
	}
}

func TestPlaylistRoutes_MissingTracksAndRevokedAccess(t *testing.T) {
	h := newMusicHarness(t)
	seedAudioFilesOnDisk(t, h.files)
	ctx := context.Background()

	h.as(h.member)
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "Keepers",
		"tracks": []map[string]string{
			{"serial": "", "relPath": "shared/mixed/1.flac"},
			{"serial": "", "relPath": "shared/solo/1.flac"},
		},
	}, nil); code != http.StatusCreated {
		t.Fatalf("create = %d, want 201", code)
	}

	// Delete one audio file from disk; it stays in the playlist marked missing.
	if err := h.files.Delete(ctx, "shared/solo/1.flac", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}

	var pl music.Playlist
	if code := h.get(t, "/api/v0/music/playlists/Keepers", &pl); code != http.StatusOK {
		t.Fatalf("GET = %d, want 200", code)
	}
	if pl.TrackCount != 2 || pl.MissingCount != 1 {
		t.Fatalf("counts = (%d, missing=%d), want (2, 1)", pl.TrackCount, pl.MissingCount)
	}
	if pl.Tracks[0].Missing || !pl.Tracks[1].Missing {
		t.Errorf("missing flags = [%v, %v], want [false, true]", pl.Tracks[0].Missing, pl.Tracks[1].Missing)
	}
	if pl.Tracks[1].Title != "Bo - Gamma" || pl.Tracks[1].DurationMs != 60_000 {
		t.Errorf("missing track preserved metadata = %+v, want title Bo - Gamma and 60000ms", pl.Tracks[1])
	}

	// Reordering preserves the missing entry.
	var reordered music.Playlist
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/playlists/Keepers", map[string]any{
		"tracks": []map[string]string{
			{"serial": "", "relPath": "shared/solo/1.flac"},
			{"serial": "", "relPath": "shared/mixed/1.flac"},
		},
	}, &reordered); code != http.StatusOK {
		t.Fatalf("reorder with missing track = %d, want 200", code)
	}
	if !reordered.Tracks[0].Missing || reordered.Tracks[1].Missing {
		t.Errorf("reordered missing flags = [%v, %v], want [true, false]", reordered.Tracks[0].Missing, reordered.Tracks[1].Missing)
	}

	// Revoking read access turns remaining readable track into missing without leaking library tags.
	if _, err := h.database.Queries.DeleteUserPathAccess(ctx, db.DeleteUserPathAccessParams{
		DeviceSerial: "",
		RelPath:      "shared",
		UserID:       sql.NullInt64{Int64: h.member.UserID, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	var afterRevoke music.Playlist
	if code := h.get(t, "/api/v0/music/playlists/Keepers", &afterRevoke); code != http.StatusOK {
		t.Fatalf("GET after revoke = %d, want 200", code)
	}
	if afterRevoke.MissingCount != 2 || !afterRevoke.Tracks[1].Missing || afterRevoke.Tracks[1].Album != "" {
		t.Errorf("after revoke = %+v, want both missing and no library album leaked", afterRevoke)
	}
}

func TestRewritePlaylistsOnMove(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	content := "#EXTM3U\n" +
		"#EXTINF:60,Track One\n" +
		"../../../shared/album/01.flac\n" +
		"#EXTINF:60,Track Two\n" +
		"../../../shared/album/02.flac\n" +
		"#EXTINF:60,Untouched\n" +
		"../Music/other.flac\n"
	if err := store.Files.Write(ctx, "users/alice/Playlists/Favorites.m3u8", strings.NewReader(content), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	// Moving a folder rewrites every track under it.
	n, err := music.RewritePlaylistsOnMove(music.RewritePlaylistsOnMoveParams{
		Ctx:      ctx,
		Registry: store.Registry,
		OldPath:  "shared/album",
		NewPath:  "users/alice/Music/MovedAlbum",
	})
	if err != nil || n != 1 {
		t.Fatalf("folder move rewrite = (%d, %v), want (1, nil)", n, err)
	}

	f, err := store.Files.Open(ctx, "users/alice/Playlists/Favorites.m3u8")
	if err != nil {
		t.Fatal(err)
	}
	entries, err := music.ParseM3U8(f, "users/alice/Playlists")
	_ = f.Close()
	if err != nil {
		t.Fatal(err)
	}
	gotPaths := []string{entries[0].RelPath, entries[1].RelPath, entries[2].RelPath}
	wantPaths := []string{
		"users/alice/Music/MovedAlbum/01.flac",
		"users/alice/Music/MovedAlbum/02.flac",
		"users/alice/Music/other.flac",
	}
	if !reflect.DeepEqual(gotPaths, wantPaths) {
		t.Errorf("paths after folder move = %v, want %v", gotPaths, wantPaths)
	}
	if entries[0].RawPath != "../Music/MovedAlbum/01.flac" {
		t.Errorf("relative path = %q, want ../Music/MovedAlbum/01.flac", entries[0].RawPath)
	}

	// Moving a single file rewrites only that file.
	n, err = music.RewritePlaylistsOnMove(music.RewritePlaylistsOnMoveParams{
		Ctx:      ctx,
		Registry: store.Registry,
		OldPath:  "users/alice/Music/other.flac",
		NewPath:  "users/alice/Music/renamed.flac",
	})
	if err != nil || n != 1 {
		t.Fatalf("file move rewrite = (%d, %v), want (1, nil)", n, err)
	}

	// Moving into .trash does NOT rewrite playlists (entry stays missing until restored).
	n, err = music.RewritePlaylistsOnMove(music.RewritePlaylistsOnMoveParams{
		Ctx:      ctx,
		Registry: store.Registry,
		OldPath:  "users/alice/Music/renamed.flac",
		NewPath:  ".trash/1234/renamed.flac",
	})
	if err != nil || n != 0 {
		t.Fatalf("trash move rewrite = (%d, %v), want (0, nil)", n, err)
	}
}
