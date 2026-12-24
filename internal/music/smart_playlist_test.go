package music_test

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func TestParseSmartPlaylist_QuarkAndNavidrome(t *testing.T) {
	// Quark v1 format.
	quarkJSON := `{
		"version": 1,
		"match": "all",
		"rules": [
			{"field": "genre", "op": "is", "value": "Jazz"},
			{"field": "lastPlayed", "op": "inLastDays", "value": 30}
		],
		"sort": {"field": "lastPlayed", "order": "desc"},
		"limit": {"tracks": 50}
	}`
	spec, err := music.ParseSmartPlaylist(strings.NewReader(quarkJSON))
	if err != nil {
		t.Fatalf("ParseSmartPlaylist quark: %v", err)
	}
	if spec.Match != "all" || len(spec.Rules) != 2 || spec.Limit.Tracks != 50 {
		t.Fatalf("parsed quark spec = %+v", spec)
	}
	summary := music.FormatSmartPlaylistSummary(spec)
	if !strings.Contains(summary, "Genre is Jazz") || !strings.Contains(summary, "Played in the last 30 days") {
		t.Errorf("summary = %q", summary)
	}

	// Navidrome .nsp subset.
	navidromeJSON := `{
		"all": [
			{"is": {"genre": "Jazz"}},
			{"inTheLast": {"lastPlayed": 30}},
			{"gt": {"rating": 3}},
			{"any": [
				{"is": {"loved": true}},
				{"inTheRange": {"year": [1960, 1975]}}
			]}
		],
		"sort": "dateAdded",
		"order": "desc",
		"limit": 120
	}`
	navSpec, err := music.ParseSmartPlaylist(strings.NewReader(navidromeJSON))
	if err != nil {
		t.Fatalf("ParseSmartPlaylist navidrome: %v", err)
	}
	if navSpec.Match != "all" || len(navSpec.Rules) != 4 || navSpec.Sort.Field != "addedAt" || navSpec.Limit.Tracks != 120 {
		t.Fatalf("parsed navidrome spec = %+v", navSpec)
	}
	if navSpec.Rules[2].Field != "rating" || navSpec.Rules[2].Op != "gte" {
		t.Errorf("rating gt rule = %+v, want gte 4", navSpec.Rules[2])
	}

	// Oversized file rejected cleanly.
	oversized := strings.Repeat(" ", music.MaxSmartPlaylistBytes+10)
	if _, err := music.ParseSmartPlaylist(strings.NewReader(oversized)); !errors.Is(err, music.ErrSmartPlaylistTooLarge) {
		t.Errorf("oversized err = %v, want ErrSmartPlaylistTooLarge", err)
	}
}

func TestSmartPlaylistRoutes_CRUDPreviewSnapshotExportRatingAndIsolation(t *testing.T) {
	h := newMusicHarness(t)
	seedAudioFilesOnDisk(t, h.files)
	ctx := context.Background()

	// Member rates and favorites a readable shared track, and records a play.
	h.as(h.member)
	var rated music.TrackRatingResult
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/tracks/rating", map[string]any{
		"serial":  "",
		"relPath": "shared/mixed/1.flac",
		"rating":  5,
		"loved":   true,
	}, &rated); code != http.StatusOK {
		t.Fatalf("PUT track rating = %d, want 200", code)
	}
	if rated.Rating != 5 || !rated.Loved {
		t.Fatalf("rated = %+v, want rating=5 loved=true", rated)
	}

	// Member cannot rate an unreadable private track.
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/tracks/rating", map[string]any{
		"serial":  "",
		"relPath": "private/secret/1.flac",
		"rating":  5,
	}, nil); code != http.StatusNotFound {
		t.Errorf("rate private track = %d, want 404", code)
	}

	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/plays", map[string]any{
		"serial":  "",
		"relPath": "shared/mixed/1.flac",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("record play = %d, want 204", code)
	}

	// Preview unsaved rules ("Songs I played in the last month").
	var preview music.SmartPlaylistPreviewResult
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/smart-playlists/preview", map[string]any{
		"spec": map[string]any{
			"version": 1,
			"match":   "all",
			"rules": []map[string]any{
				{"field": "lastPlayed", "op": "inLastDays", "value": 30},
			},
		},
	}, &preview); code != http.StatusOK {
		t.Fatalf("POST preview = %d, want 200", code)
	}
	if preview.Total != 1 || len(preview.Tracks) != 1 || preview.Tracks[0].Title != "Alpha" {
		t.Fatalf("preview = %+v, want 1 track (Alpha)", preview)
	}
	if preview.Tracks[0].Rating != 5 || !preview.Tracks[0].Loved || preview.Tracks[0].PlayCount != 1 {
		t.Errorf("preview track state = %+v, want rating=5 loved=true playCount=1", preview.Tracks[0])
	}

	// Create a smart playlist saved to users/member/Playlists/Recent Favorites.nsp.
	var created music.SmartPlaylistDetail
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/smart-playlists", map[string]any{
		"name": "Recent Favorites",
		"spec": map[string]any{
			"version": 1,
			"match":   "all",
			"rules": []map[string]any{
				{"field": "rating", "op": "gte", "value": 4},
				{"field": "lastPlayed", "op": "inLastDays", "value": 30},
			},
			"sort":  map[string]any{"field": "lastPlayed", "order": "desc"},
			"limit": map[string]any{"tracks": 100},
		},
	}, &created); code != http.StatusCreated {
		t.Fatalf("POST create smart playlist = %d, want 201", code)
	}
	if created.Name != "Recent Favorites" || created.Total != 1 || len(created.Tracks) != 1 {
		t.Fatalf("created = %+v", created)
	}

	// Verify the .nsp file exists on disk in member's Playlists folder.
	f, err := h.files.Open(ctx, "users/member/Playlists/Recent Favorites.nsp")
	if err != nil {
		t.Fatalf("open .nsp file: %v", err)
	}
	rawNSP, err := io.ReadAll(f)
	_ = f.Close()
	if err != nil || !strings.Contains(string(rawNSP), `"inLastDays"`) {
		t.Fatalf("unexpected .nsp content: %s (%v)", string(rawNSP), err)
	}

	// Unified GET /music/playlists includes the smart playlist with kind="smart" and ruleSummary.
	var list music.PlaylistsResponse
	if code := h.get(t, "/api/v0/music/playlists", &list); code != http.StatusOK || len(list.Playlists) != 1 {
		t.Fatalf("GET playlists = (%d, %+v), want 1 smart playlist", code, list.Playlists)
	}
	if list.Playlists[0].Kind != music.PlaylistKindSmart || list.Playlists[0].RuleSummary == "" {
		t.Errorf("summary = %+v, want kind=smart and non-empty ruleSummary", list.Playlists[0])
	}

	// Creating a static playlist with the same name (ignoring case) returns 409 Conflict.
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/playlists", map[string]any{
		"name": "recent favorites",
	}, nil); code != http.StatusConflict {
		t.Errorf("static duplicate of smart playlist = %d, want 409", code)
	}

	// GET smart playlist evaluates paginated results and honors non-admin isolation.
	var fetched music.SmartPlaylistDetail
	if code := h.get(t, "/api/v0/music/smart-playlists/"+url.PathEscape("Recent Favorites")+"?offset=0&limit=50", &fetched); code != http.StatusOK {
		t.Fatalf("GET smart playlist = %d, want 200", code)
	}
	if fetched.Total != 1 || fetched.Tracks[0].Title != "Alpha" {
		t.Errorf("fetched = %+v", fetched)
	}

	// Export smart playlist as .nsp rules and as .m3u8 tracks.
	for _, tc := range []struct {
		format string
		expect string
	}{
		{"nsp", `"lastPlayed"`},
		{"m3u8", "#EXTM3U\n"},
	} {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/api/v0/music/playlists/"+url.PathEscape("Recent Favorites")+"/export?format="+tc.format, nil)
		h.engine.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("export format=%s status=%d", tc.format, w.Code)
		}
		if !strings.Contains(w.Body.String(), tc.expect) {
			t.Errorf("export format=%s body = %q, want substring %q", tc.format, w.Body.String(), tc.expect)
		}
	}

	// Snapshot smart playlist into a static .m3u8 playlist.
	var snap music.Playlist
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/smart-playlists/"+url.PathEscape("Recent Favorites")+"/snapshot", map[string]any{
		"targetName": "Frozen Favorites",
	}, &snap); code != http.StatusCreated {
		t.Fatalf("POST snapshot = %d, want 201", code)
	}
	if snap.Name != "Frozen Favorites" || snap.TrackCount != 1 || snap.Tracks[0].Title != "Alpha" {
		t.Errorf("snapshot = %+v", snap)
	}

	// Rename & update smart playlist rules.
	var updated music.SmartPlaylistDetail
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/smart-playlists/"+url.PathEscape("Recent Favorites"), map[string]any{
		"newName": "All Jazz",
		"spec": map[string]any{
			"version": 1,
			"match":   "all",
			"rules":   []map[string]any{{"field": "genre", "op": "is", "value": "Jazz"}},
		},
	}, &updated); code != http.StatusOK {
		t.Fatalf("PUT update smart playlist = %d, want 200", code)
	}
	if updated.Name != "All Jazz" || updated.Total != 1 || updated.Tracks[0].Title != "Gamma" {
		t.Errorf("updated = %+v, want [Gamma]", updated)
	}

	// Another account (admin) cannot see or open member's smart playlist.
	h.as(h.admin)
	if code := h.get(t, "/api/v0/music/smart-playlists/"+url.PathEscape("All Jazz"), nil); code != http.StatusNotFound {
		t.Errorf("admin opening member smart playlist = %d, want 404", code)
	}
	var adminList music.PlaylistsResponse
	if code := h.get(t, "/api/v0/music/playlists", &adminList); code != http.StatusOK || len(adminList.Playlists) != 0 {
		t.Errorf("admin playlists = (%d, %+v), want empty", code, adminList.Playlists)
	}

	// Invalid rule returns 400.
	if code := h.sendJSON(t, http.MethodPost, "/api/v0/music/smart-playlists", map[string]any{
		"name": "Bad",
		"spec": map[string]any{
			"version": 1,
			"match":   "all",
			"rules":   []map[string]any{{"field": "drop_table", "op": "is", "value": "x"}},
		},
	}, nil); code != http.StatusBadRequest {
		t.Errorf("invalid smart playlist = %d, want 400", code)
	}

	// Member deletes smart playlist without deleting audio files.
	h.as(h.member)
	if code := h.sendJSON(t, http.MethodDelete, "/api/v0/music/smart-playlists/"+url.PathEscape("All Jazz"), nil, nil); code != http.StatusNoContent {
		t.Fatalf("DELETE smart playlist = %d, want 204", code)
	}
	if _, err := h.files.Stat(ctx, "shared/solo/1.flac"); err != nil {
		t.Errorf("audio file should remain after deleting smart playlist: %v", err)
	}

	// MovePath preserves play history, ratings, and favorites on moved tracks.
	if err := h.files.Move(ctx, "shared/mixed/1.flac", "shared/mixed/renamed.flac"); err != nil {
		// Create destination dir if needed; in-mem VFS moves directly.
		_ = h.files.Write(ctx, "shared/mixed/renamed.flac", strings.NewReader("audio"), vfs.WriteOptions{})
	}
	if _, err := music.MovePath(music.MovePathParams{
		Ctx:     ctx,
		DB:      h.database.Db,
		Serial:  "",
		OldPath: "shared/mixed/1.flac",
		NewPath: "shared/mixed/renamed.flac",
	}); err != nil {
		t.Fatalf("MovePath: %v", err)
	}
	state, err := db.NewQueries(h.database.Db).GetMusicTrackUserState(ctx, db.GetMusicTrackUserStateParams{
		UserID:  h.member.UserID,
		Serial:  "",
		RelPath: "shared/mixed/renamed.flac",
	})
	if err != nil {
		t.Fatalf("GetMusicTrackUserState after move: %v", err)
	}
	if state.Rating != 5 || !state.Loved || state.PlayCount != 1 {
		t.Errorf("user state after MovePath = %+v, want rating=5 loved=true playCount=1", state)
	}

	// Verify Navidrome .nsp dropped directly into Playlists/ appears in ListPlaylists.
	dropped := map[string]any{
		"all": []map[string]any{{"is": map[string]any{"genre": "Rock"}}},
	}
	rawDrop, _ := json.Marshal(dropped)
	if err := h.files.Write(ctx, "users/member/Playlists/Dropped.nsp", strings.NewReader(string(rawDrop)), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write dropped .nsp: %v", err)
	}
	var afterDrop music.PlaylistsResponse
	if code := h.get(t, "/api/v0/music/playlists", &afterDrop); code != http.StatusOK {
		t.Fatalf("GET playlists after drop = %d", code)
	}
	names := make([]string, len(afterDrop.Playlists))
	for i, p := range afterDrop.Playlists {
		names[i] = p.Name + ":" + p.Kind
	}
	if !slices.Contains(names, "Dropped:smart") {
		t.Errorf("dropped Navidrome .nsp not listed: %v", names)
	}
}
