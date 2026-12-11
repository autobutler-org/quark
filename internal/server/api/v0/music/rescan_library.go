package v0_music

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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
