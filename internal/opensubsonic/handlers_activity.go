package opensubsonic

// cspell:ignore scrobble

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

func (h *handler) publishMusicLibraryChanged(serial string) {
	if h.deps.EventBus == nil {
		return
	}
	h.deps.EventBus.Publish(eventbus.Event{
		Kind:         eventbus.EventMusicLibraryChanged,
		DeviceSerial: serial,
	})
}

func (h *handler) handleScrobble(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	ids := paramValues(c, "id")
	if len(ids) == 0 {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}

	ctx := c.Request.Context()
	tracks := make([]music.CatalogTrack, 0, len(ids))
	for _, rawID := range ids {
		id, valid := parseTrackID(strings.TrimSpace(rawID))
		if !valid {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		tr, found, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !found {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		tracks = append(tracks, tr)
	}

	subRaw := strings.ToLower(strings.TrimSpace(paramString(c, "submission")))
	submission := subRaw != "false" && subRaw != "0"

	userID := access.Principal().UserID
	if submission {
		times := paramValues(c, "time")
		changedSerials := map[string]struct{}{}
		for i, tr := range tracks {
			var playedAt time.Time
			if i < len(times) {
				if ms, parseErr := strconv.ParseInt(strings.TrimSpace(times[i]), 10, 64); parseErr == nil && ms > 0 {
					playedAt = time.UnixMilli(ms).UTC()
				}
			}
			if err := music.RecordPlay(music.RecordPlayParams{
				Ctx:      ctx,
				DB:       h.deps.Database.Db,
				UserID:   userID,
				Serial:   tr.Serial,
				RelPath:  tr.RelPath,
				PlayedAt: playedAt,
			}); err != nil {
				c.AbortWithStatus(http.StatusInternalServerError)
				return
			}
			changedSerials[tr.Serial] = struct{}{}
		}
		for serial := range changedSerials {
			h.publishMusicLibraryChanged(serial)
		}
	} else if h.deps.NowPlaying != nil {
		last := tracks[len(tracks)-1]
		np, err := music.DescribeNowPlaying(music.DescribeNowPlayingParams{
			Ctx:        ctx,
			DB:         h.deps.Database.Db,
			Serial:     last.Serial,
			RelPath:    last.RelPath,
			DurationMs: last.DurationMs,
		})
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		h.deps.NowPlaying.Set(userID, np)
	}

	h.writeOK(c, nil)
}

func (h *handler) handleGetPlaylists(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	caller, _ := ctxutil.Get[string](c, "username")
	if wantUser := strings.TrimSpace(paramString(c, "username")); wantUser != "" && !strings.EqualFold(wantUser, caller) {
		h.writeError(c, errCodeNotAuthorized, "User is not authorized for the given operation")
		return
	}

	ctx := c.Request.Context()
	summaries, err := music.ListPlaylists(music.ListPlaylistsParams{
		Ctx:      ctx,
		DB:       h.deps.Database.Db,
		Registry: h.deps.VFSRegistry,
		Access:   access,
		Username: caller,
	})
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	out := make([]playlistBody, 0, len(summaries))
	for _, s := range summaries {
		updated := s.UpdatedAt.UTC().Format(time.RFC3339)
		var coverArt string
		if s.CoverPath != "" {
			coverArt = playlistID(s.Name)
		}
		out = append(out, playlistBody{
			ID:        playlistID(s.Name),
			Name:      s.Name,
			Owner:     caller,
			Public:    false,
			SongCount: max(s.TrackCount-s.MissingCount, 0),
			Duration:  s.DurationMs / 1000,
			Created:   updated,
			Changed:   updated,
			CoverArt:  coverArt,
		})
	}
	h.writeOK(c, func(r *response) {
		r.Playlists = &playlistsBody{Playlist: out}
	})
}

func (h *handler) handleGetPlaylist(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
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

	ctx := c.Request.Context()
	caller, _ := ctxutil.Get[string](c, "username")
	pl, err := music.GetPlaylist(music.GetPlaylistParams{
		Ctx:      ctx,
		DB:       h.deps.Database.Db,
		Registry: h.deps.VFSRegistry,
		Access:   access,
		Username: caller,
		Name:     name,
	})
	if errors.Is(err, music.ErrPlaylistNotFound) || errors.Is(err, music.ErrInvalidPlaylistName) {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	body, err := h.buildPlaylistBody(ctx, access, caller, pl)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	h.writeOK(c, func(r *response) {
		r.Playlist = &body
	})
}

func (h *handler) buildPlaylistBody(ctx context.Context, access accessutil.Access, caller string, pl music.Playlist) (playlistBody, error) {
	state, err := h.loadWireState(ctx, access.Principal().UserID, true)
	if err != nil {
		return playlistBody{}, err
	}
	entries := make([]child, 0, len(pl.Tracks))
	var durationMs int64
	hasCover := false
	for _, item := range pl.Tracks {
		if item.Missing {
			continue
		}
		row, rowErr := h.deps.Database.Queries.GetMusicTrack(ctx, db.GetMusicTrackParams{
			Serial:  item.Serial,
			RelPath: item.RelPath,
		})
		if errors.Is(rowErr, sql.ErrNoRows) {
			continue
		}
		if rowErr != nil {
			return playlistBody{}, rowErr
		}
		tr, found, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, row.ID)
		if err != nil {
			return playlistBody{}, err
		}
		if !found {
			continue
		}
		if tr.HasCover {
			hasCover = true
		}
		durationMs += tr.DurationMs
		entries = append(entries, trackToChild(tr, albumID(tr.AlbumKey), state))
	}

	updated := pl.UpdatedAt.UTC().Format(time.RFC3339)
	var coverArt string
	if hasCover {
		coverArt = playlistID(pl.Name)
	}
	return playlistBody{
		ID:        playlistID(pl.Name),
		Name:      pl.Name,
		Owner:     caller,
		Public:    false,
		SongCount: len(entries),
		Duration:  durationMs / 1000,
		Created:   updated,
		Changed:   updated,
		CoverArt:  coverArt,
		Entry:     entries,
	}, nil
}
