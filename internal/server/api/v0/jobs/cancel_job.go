package v0_jobs

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) cancelJob(c *gin.Context) *serverutil.Response {
	access, job, resp := r.loadJob(c)
	if resp != nil {
		return resp
	}
	result, err := r.deps.JobQueue.Cancel(c.Request.Context(), jobutil.CancelParams{ID: job.ID})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, jobutil.ErrJobFinished):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(access.RedactJob(result.Job))
}
