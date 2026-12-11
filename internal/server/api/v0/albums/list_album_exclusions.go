package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"

	"github.com/gin-gonic/gin"
)

// listAlbumExclusions godoc
// @Summary List the photos taken out of a collection
// @Description Returns the photos the caller took out of one of their rule-based collections (#3570), or out of an album that fills itself (#3568), most recent first, that they can still open. An album's auto-add rule never puts these back.
// @Tags albums
// @Produce json
// @Param id path int true "Album ID"
// @Success 200 {array} AlbumExclusionJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found: no collection or self-filling album of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/exclusions [get]
func (r *router) listAlbumExclusions(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	album, resp := r.loadExcluding(c, id)
	if resp != nil {
		return resp
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	listed, err := collectionutil.ListExclusions(collectionutil.ListExclusionsParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Access:     access,
		Visibility: view,
		AlbumID:    album.ID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result := make([]AlbumExclusionJSON, 0, len(listed.Exclusions))
	for _, row := range listed.Exclusions {
		result = append(result, AlbumExclusionJSON{
			DeviceSerial: row.DeviceSerial,
			RelPath:      row.RelPath,
			ExcludedAt:   sqlutil.FormatTime(row.CreatedAt),
		})
	}
	return serverutil.Ok().WithData(result)
}
