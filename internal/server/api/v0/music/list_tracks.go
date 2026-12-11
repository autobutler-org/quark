package v0_music

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listTracks(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	var descending bool
	switch c.Query("order") {
	case "", "asc":
	case "desc":
		descending = true
	default:
		return serverutil.BadRequest(errors.New("order must be asc or desc"))
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := musicutil.ListTracks(musicutil.ListTracksParams{
		Ctx:        c.Request.Context(),
		DB:         r.deps.Database.Db,
		Access:     access,
		AlbumKey:   c.Query("albumKey"),
		Artist:     optionalQuery(c, "artist"),
		Genre:      optionalQuery(c, "genre"),
		Sort:       musicutil.TrackSort(c.Query("sort")),
		Descending: descending,
		Offset:     offset,
		Limit:      limit,
	})
	if errors.Is(err, musicutil.ErrInvalidSort) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(TracksResponse{Tracks: result.Tracks, Total: result.Total})
}
