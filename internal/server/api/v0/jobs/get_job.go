package v0_jobs

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// getJob godoc
// @Summary Get a background job
// @Description Returns one background job by id. A caller who is not an admin gets only a job they queued whose file they can still read, with error left blank; any other job is 404.
// @Tags jobs
// @Produce json
// @Param id path int true "Job ID"
// @Success 200 {object} jobutil.Job
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /jobs/{id} [get]
func (r *router) getJob(c *gin.Context) *serverutil.Response {
	access, job, resp := r.loadJob(c)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(access.RedactJob(job))
}
