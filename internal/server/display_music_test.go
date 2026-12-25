package server

import (
	"context"
	"net/http"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// TestDisplaySession_MusicIsReadOnly: a photo frame's display session browses
// its account's music library, streams the tracks and fetches their covers
// (#5463), but still cannot read documents, SVGs or the trash, nor change the
// library.
func TestDisplaySession_MusicIsReadOnly(t *testing.T) {
	h := newAppGrantHarness(t)
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "drawing.svg"), []byte("<svg/>"))
	owner := h.account(t, "frame-owner", false, []string{authutil.AppMusic, authutil.AppPhotos})
	display, err := authutil.NewDisplaySession(context.Background(), h.database.Queries, owner.id)
	if err != nil {
		t.Fatal(err)
	}

	for _, target := range []string{
		"/api/v0/music/tracks",
		"/api/v0/music/albums",
		"/api/v0/music/artists",
		"/api/v0/music/playlists",
		"/api/v0/files/download?filePath=shared/song.mp3",
	} {
		if w := h.doJSON(http.MethodGet, target, display, nil); w.Code != http.StatusOK {
			t.Errorf("display GET %s = %d, want 200; body = %s", target, w.Code, w.Body.String())
		}
	}
	// These answer for the file or playlist named, so only the gate is pinned.
	for _, target := range []string{
		"/api/v0/music/playlists/missing",
		"/api/v0/music/gain?relPath=shared/song.mp3",
		"/api/v0/thumbnails/shared/song.mp3",
	} {
		if w := h.doJSON(http.MethodGet, target, display, nil); w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
			t.Errorf("display GET %s = %d, want past the display gate; body = %s", target, w.Code, w.Body.String())
		}
	}

	refused := []struct{ method, target string }{
		{http.MethodGet, "/api/v0/files/download?filePath=shared/note.docx"},
		{http.MethodGet, "/api/v0/files/download?filePath=shared/drawing.svg"},
		{http.MethodGet, "/api/v0/files/download?filePath=.trash/song.mp3/song.mp3"},
		{http.MethodGet, "/api/v0/thumbnails/shared/note.docx"},
		{http.MethodGet, "/api/v0/thumbnails/shared/drawing.svg"},
		{http.MethodGet, "/api/v0/thumbnails/.trash/song.mp3/song.mp3"},
		{http.MethodPost, "/api/v0/music/playlists"},
		{http.MethodPut, "/api/v0/music/playlists/mix"},
		{http.MethodDelete, "/api/v0/music/playlists/mix"},
		{http.MethodPatch, "/api/v0/music/tags"},
		{http.MethodPost, "/api/v0/music/rescan"},
		{http.MethodPut, "/api/v0/music/now-playing"},
	}
	for _, r := range refused {
		if w := h.doJSON(r.method, r.target, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display %s %s = %d, want 403; body = %s", r.method, r.target, w.Code, w.Body.String())
		}
	}
}
