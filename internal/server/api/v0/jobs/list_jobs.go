package v0_jobs

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listJobs godoc
// @Summary List background jobs
// @Description Returns the jobs of the requested kinds the caller may see, newest first, finished ones included. An admin sees every job; anyone else sees the jobs they queued whose file they can still read, with error left blank. This is the source of truth for job state; the job_* events are a hint to refresh and can be dropped.
// @Tags jobs
// @Produce json
// @Param kind query []string true "Job kinds to list; repeat for more than one (kind=video-transcode&kind=...)" collectionFormat(multi)
// @Success 200 {array} jobutil.Job
// @Failure 400 {object} serverutil.Response "Bad Request — kind is missing, empty, or not a registered kind"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /jobs [get]
func (r *router) listJobs(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	params := jobutil.ListParams{Kinds: c.QueryArray("kind")}
	if principal := access.Principal(); !principal.IsAdmin {
		params.UserID = principal.UserID
	}
	result, err := r.deps.JobQueue.List(c.Request.Context(), params)
	switch {
	case errors.Is(err, jobutil.ErrKindRequired), errors.Is(err, jobutil.ErrUnknownKind):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	visible := accessutil.VisibleJobs(accessutil.VisibleJobsParams{Access: access, Jobs: result.Jobs})
	return serverutil.Ok().WithData(visible.Jobs)
}
