package v0_music

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// getStatus godoc
// @Summary Get the music library's status
// @Description Returns how many tracks the caller can read, when the last full scan finished, and the scan pending or running now, so an empty Music page can say "scanning" rather than "no music".
// @Tags music
// @Produce json
// @Success 200 {object} musicutil.StatusResult
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /music/status [get]
func (r *router) getStatus(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := musicutil.Status(musicutil.StatusParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Jobs:   r.deps.JobQueue,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
