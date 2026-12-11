package v0_jobs

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getJob(c *gin.Context) *serverutil.Response {
	access, job, resp := r.loadJob(c)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(access.RedactJob(job))
}
