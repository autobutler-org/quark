package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func listAlbumExclusions(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	album, resp := loadExcluding(c, deps, id)
	if resp != nil {
		return resp
	}
	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	listed, err := collectionutil.ListExclusions(collectionutil.ListExclusionsParams{
		Ctx:        c.Request.Context(),
		Queries:    deps.Database().Queries,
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
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(result)
}

var listAlbumExclusionsRoute = serverutil.ApiRoute(
	"GET", "/albums/:id/exclusions", listAlbumExclusions,
)
