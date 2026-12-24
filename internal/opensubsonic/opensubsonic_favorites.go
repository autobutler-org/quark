package opensubsonic

// cspell:ignore unstar starred2

import (
	"context"
	"net/http"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/gin-gonic/gin"
)

type resolvedMusicTarget struct {
	kind    music.MusicItemKind
	serial  string
	itemKey string
}

type targetResolver struct {
	h             *handler
	ctx           context.Context
	access        accessutil.Access
	artistsLoaded bool
	artists       []music.CatalogArtist
}

func (r *targetResolver) resolveArtist(rawID string) (resolvedMusicTarget, bool, error) {
	targetID, ok := parseArtistID(rawID)
	if !ok {
		return resolvedMusicTarget{}, false, nil
	}
	if !r.artistsLoaded {
		artists, err := music.ListCatalogArtists(r.ctx, r.h.deps.Database.Db, r.access)
		if err != nil {
			return resolvedMusicTarget{}, false, err
		}
		r.artists = artists
		r.artistsLoaded = true
	}
	for _, a := range r.artists {
		if artistID(a.Name) == targetID {
			return resolvedMusicTarget{
				kind:    music.MusicItemArtist,
				itemKey: a.Name,
			}, true, nil
		}
	}
	return resolvedMusicTarget{}, false, nil
}

func (r *targetResolver) resolveAlbum(rawID string) (resolvedMusicTarget, bool, error) {
	albumKey, ok := parseAlbumID(rawID)
	if !ok {
		return resolvedMusicTarget{}, false, nil
	}
	album, _, found, err := music.GetAlbumByKey(r.ctx, r.h.deps.Database.Db, r.access, albumKey)
	if err != nil || !found {
		return resolvedMusicTarget{}, false, err
	}
	return resolvedMusicTarget{
		kind:    music.MusicItemAlbum,
		itemKey: album.AlbumKey,
	}, true, nil
}

func (r *targetResolver) resolveTrack(rawID string) (resolvedMusicTarget, bool, error) {
	id, ok := parseTrackID(rawID)
	if !ok {
		return resolvedMusicTarget{}, false, nil
	}
	tr, found, err := music.GetTrackByID(r.ctx, r.h.deps.Database.Db, r.access, id)
	if err != nil || !found {
		return resolvedMusicTarget{}, false, err
	}
	return resolvedMusicTarget{
		kind:    music.MusicItemTrack,
		serial:  tr.Serial,
		itemKey: tr.RelPath,
	}, true, nil
}

// resolveAny resolves a typed OpenSubsonic ID (tr-, al-, or ar-) while
// enforcing accessutil.Access visibility.
func (r *targetResolver) resolveAny(rawID string) (resolvedMusicTarget, bool, error) {
	trimmed := strings.TrimSpace(rawID)
	switch {
	case strings.HasPrefix(trimmed, prefixTrack):
		return r.resolveTrack(trimmed)
	case strings.HasPrefix(trimmed, prefixAlbum):
		return r.resolveAlbum(trimmed)
	case strings.HasPrefix(trimmed, prefixArtist):
		return r.resolveArtist(trimmed)
	default:
		return resolvedMusicTarget{}, false, nil
	}
}

func (h *handler) handleStar(c *gin.Context, star bool) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}

	rawIDs := paramValues(c, "id")
	rawAlbumIDs := paramValues(c, "albumId")
	rawArtistIDs := paramValues(c, "artistId")
	if len(rawIDs) == 0 && len(rawAlbumIDs) == 0 && len(rawArtistIDs) == 0 {
		h.writeError(c, errCodeMissingParam, "Required parameter id, albumId, or artistId is missing")
		return
	}

	ctx := c.Request.Context()
	resolver := &targetResolver{h: h, ctx: ctx, access: access}
	targets := make([]resolvedMusicTarget, 0, len(rawIDs)+len(rawAlbumIDs)+len(rawArtistIDs))

	for _, raw := range rawIDs {
		t, found, err := resolver.resolveAny(raw)
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !found {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		targets = append(targets, t)
	}
	for _, raw := range rawAlbumIDs {
		t, found, err := resolver.resolveAlbum(strings.TrimSpace(raw))
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !found {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		targets = append(targets, t)
	}
	for _, raw := range rawArtistIDs {
		t, found, err := resolver.resolveArtist(strings.TrimSpace(raw))
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !found {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		targets = append(targets, t)
	}

	userID := access.Principal().UserID
	changedSerials := map[string]struct{}{}
	for _, t := range targets {
		params := music.MusicItemTargetParams{
			Ctx:     ctx,
			DB:      h.deps.Database.Db,
			UserID:  userID,
			Kind:    t.kind,
			Serial:  t.serial,
			ItemKey: t.itemKey,
		}
		var err error
		if star {
			err = music.StarMusicItem(params)
		} else {
			err = music.UnstarMusicItem(params)
		}
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		changedSerials[t.serial] = struct{}{}
	}
	for serial := range changedSerials {
		h.publishMusicLibraryChanged(serial)
	}
	h.writeOK(c, nil)
}

func (h *handler) handleGetStarred2(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	if folderParam := strings.TrimSpace(paramString(c, "musicFolderId")); folderParam != "" && folderParam != "1" {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	userID := access.Principal().UserID
	starred, userState, err := music.ListStarredCatalog(ctx, h.deps.Database.Db, access, userID)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	var stats map[music.TrackLocation]music.TrackPlayStat
	if len(starred.Songs) > 0 {
		stats, err = music.GetTrackPlayStats(ctx, h.deps.Database.Db, userID)
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
	}
	state := &wireState{stats: stats, music: userState}

	body := &starred2Body{}
	for _, a := range starred.Artists {
		body.Artist = append(body.Artist, catalogArtistToWire(a, state))
	}
	for _, a := range starred.Albums {
		body.Album = append(body.Album, catalogAlbumToWire(a, state))
	}
	for _, tr := range starred.Songs {
		body.Song = append(body.Song, trackToChild(tr, albumID(tr.AlbumKey), state))
	}

	h.writeOK(c, func(r *response) {
		r.Starred2 = body
	})
}

func (h *handler) handleSetRating(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	rawRating := strings.TrimSpace(paramString(c, "rating"))
	if rawID == "" || rawRating == "" {
		h.writeError(c, errCodeMissingParam, "Required parameters id and rating are missing")
		return
	}
	rating, err := strconv.Atoi(rawRating)
	if err != nil || rating < 0 || rating > 5 {
		h.writeError(c, errCodeGeneric, "Rating must be an integer between 0 and 5")
		return
	}

	ctx := c.Request.Context()
	resolver := &targetResolver{h: h, ctx: ctx, access: access}
	target, found, err := resolver.resolveAny(rawID)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	if err := music.SetMusicItemRating(music.SetMusicRatingParams{
		Ctx:     ctx,
		DB:      h.deps.Database.Db,
		UserID:  access.Principal().UserID,
		Kind:    target.kind,
		Serial:  target.serial,
		ItemKey: target.itemKey,
		Rating:  rating,
	}); err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	h.publishMusicLibraryChanged(target.serial)
	h.writeOK(c, nil)
}
