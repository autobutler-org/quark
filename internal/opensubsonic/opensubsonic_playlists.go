package opensubsonic

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

func (h *handler) handleCreatePlaylist(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	caller, _ := ctxutil.Get[string](c, "username")
	ctx := c.Request.Context()

	rawPlaylistID := strings.TrimSpace(paramString(c, "playlistId"))
	rawName := strings.TrimSpace(paramString(c, "name"))

	// Validate every requested songId up front against accessutil.Access so no
	// unreadable or nonexistent track can be added and no partial write occurs.
	refs, found, err := h.resolveTrackRefs(ctx, access, paramValues(c, "songId"))
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	var pl music.Playlist
	if rawPlaylistID != "" {
		existingName, valid := parsePlaylistID(rawPlaylistID)
		if !valid {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		pl, err = music.UpdatePlaylist(music.UpdatePlaylistParams{
			Ctx:      ctx,
			DB:       h.deps.Database.Db,
			Registry: h.deps.VFSRegistry,
			Bus:      h.deps.EventBus,
			Access:   access,
			Username: caller,
			Name:     existingName,
			NewName:  rawName,
			Tracks:   &refs,
		})
	} else {
		if rawName == "" {
			h.writeError(c, errCodeMissingParam, "Required parameter name is missing")
			return
		}
		pl, err = music.CreatePlaylist(music.CreatePlaylistParams{
			Ctx:      ctx,
			DB:       h.deps.Database.Db,
			Registry: h.deps.VFSRegistry,
			Bus:      h.deps.EventBus,
			Access:   access,
			Username: caller,
			Name:     rawName,
			Tracks:   refs,
		})
	}
	if err != nil {
		h.writePlaylistError(c, err)
		return
	}

	h.publishMusicLibraryChanged("")
	body, err := h.buildPlaylistBody(ctx, access, caller, pl)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	h.writeOK(c, func(r *response) {
		r.Playlist = &body
	})
}

func (h *handler) handleUpdatePlaylist(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "playlistId"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter playlistId is missing")
		return
	}
	existingName, valid := parsePlaylistID(rawID)
	if !valid {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	caller, _ := ctxutil.Get[string](c, "username")
	pl, err := music.GetPlaylist(music.GetPlaylistParams{
		Ctx:      ctx,
		DB:       h.deps.Database.Db,
		Registry: h.deps.VFSRegistry,
		Access:   access,
		Username: caller,
		Name:     existingName,
	})
	if err != nil {
		h.writePlaylistError(c, err)
		return
	}

	addRefs, found, err := h.resolveTrackRefs(ctx, access, paramValues(c, "songIdToAdd"))
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	removeParams := paramValues(c, "songIndexToRemove")
	var tracksPtr *[]music.PlaylistTrackRef
	if len(removeParams) > 0 || len(addRefs) > 0 {
		// Map 0-based indices of visible (non-missing) entries to their position
		// in pl.Tracks so missing entries stay intact while removing the exact
		// entry the client saw in getPlaylist.
		visibleIdx := make([]int, 0, len(pl.Tracks))
		for i, item := range pl.Tracks {
			if !item.Missing {
				visibleIdx = append(visibleIdx, i)
			}
		}
		drop := make(map[int]bool, len(removeParams))
		for _, raw := range removeParams {
			idx, parseErr := strconv.Atoi(strings.TrimSpace(raw))
			if parseErr != nil || idx < 0 || idx >= len(visibleIdx) {
				h.writeError(c, errCodeGeneric, "Invalid songIndexToRemove")
				return
			}
			drop[visibleIdx[idx]] = true
		}

		next := make([]music.PlaylistTrackRef, 0, len(pl.Tracks)-len(drop)+len(addRefs))
		for i, item := range pl.Tracks {
			if drop[i] {
				continue
			}
			next = append(next, music.PlaylistTrackRef{
				Serial:  item.Serial,
				RelPath: item.RelPath,
			})
		}
		next = append(next, addRefs...)
		tracksPtr = &next
	}

	// OpenSubsonic comment and public parameters are accepted without error:
	// Quark .m3u8 files have no comment field and all playlists remain private
	// to their owner (public=false).
	newName := strings.TrimSpace(paramString(c, "name"))
	if newName == "" && tracksPtr == nil {
		h.writeOK(c, nil)
		return
	}

	if _, err := music.UpdatePlaylist(music.UpdatePlaylistParams{
		Ctx:      ctx,
		DB:       h.deps.Database.Db,
		Registry: h.deps.VFSRegistry,
		Bus:      h.deps.EventBus,
		Access:   access,
		Username: caller,
		Name:     existingName,
		NewName:  newName,
		Tracks:   tracksPtr,
	}); err != nil {
		h.writePlaylistError(c, err)
		return
	}

	h.publishMusicLibraryChanged("")
	h.writeOK(c, nil)
}

func (h *handler) handleDeletePlaylist(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	_ = access
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	name, valid := parsePlaylistID(rawID)
	if !valid {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	caller, _ := ctxutil.Get[string](c, "username")
	if err := music.DeletePlaylist(music.DeletePlaylistParams{
		Ctx:      c.Request.Context(),
		Registry: h.deps.VFSRegistry,
		Bus:      h.deps.EventBus,
		Username: caller,
		Name:     name,
	}); err != nil {
		h.writePlaylistError(c, err)
		return
	}

	h.publishMusicLibraryChanged("")
	h.writeOK(c, nil)
}

func (h *handler) resolveTrackRefs(ctx context.Context, access accessutil.Access, rawIDs []string) ([]music.PlaylistTrackRef, bool, error) {
	refs := make([]music.PlaylistTrackRef, 0, len(rawIDs))
	for _, rawID := range rawIDs {
		id, valid := parseTrackID(strings.TrimSpace(rawID))
		if !valid {
			return nil, false, nil
		}
		tr, found, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
		if err != nil {
			return nil, false, err
		}
		if !found {
			return nil, false, nil
		}
		refs = append(refs, music.PlaylistTrackRef{
			Serial:  tr.Serial,
			RelPath: tr.RelPath,
		})
	}
	return refs, true, nil
}

func (h *handler) writePlaylistError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, music.ErrPlaylistNotFound):
		h.writeError(c, errCodeNotFound, "The requested data was not found")
	case errors.Is(err, music.ErrInvalidPlaylistName),
		errors.Is(err, music.ErrPlaylistExists),
		errors.Is(err, music.ErrTooManyPlaylistEntries),
		errors.Is(err, music.ErrPlaylistTooLarge),
		errors.Is(err, music.ErrInvalidPlaylistTrack):
		h.writeError(c, errCodeGeneric, err.Error())
	default:
		c.AbortWithStatus(http.StatusInternalServerError)
	}
}
