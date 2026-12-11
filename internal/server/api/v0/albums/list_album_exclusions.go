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
