package v0_music

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// rescanLibrary godoc
// @Summary Rescan the music library
// @Description Queues a full scan of every device, which reads each changed audio file and drops the tracks whose files are gone. Its progress shows as a music_rescan job. Admin only.
// @Tags music
// @Produce json
// @Success 202 {object} jobutil.Job
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /music/rescan [post]
func (r *adminRouter) rescanLibrary(c *gin.Context) *serverutil.Response {
	result, err := musicutil.Rescan(musicutil.RescanParams{
		Ctx:    c.Request.Context(),
		Jobs:   r.deps.JobQueue,
		UserID: v0.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(result.Job)
}
