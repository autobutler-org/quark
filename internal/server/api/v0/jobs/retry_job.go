package v0_jobs

// cspell:ignore photoexportutil

import (
	"errors"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/gin-gonic/gin"
)

// errCreatorReadOnly refuses a retry whose job could not write its output,
// because the account that queued it can no longer write the folder.
var errCreatorReadOnly = errors.New("the account that queued this job can't save files in that folder")

// retryJob godoc
// @Summary Retry a background job
// @Description Resets a failed job to pending so it runs again. It keeps its id and createdAt; progress, error, startedAt, and finishedAt are cleared, and the returned jobId is the same id. Only the account that queued the job, or an admin, may retry it; any other caller gets 404. The job runs as the account that queued it, which must still be active and able to write the folder of the file the job works on, or the retry is refused with 403. A retry whose inputs no longer exist, such as a transcode of a video that was moved or deleted, is refused with 422. When that input is a video that is there but no longer reads as one, the body's reason names why, as on the /videos routes.
// @Tags jobs
// @Produce json
// @Param id path int true "Job ID"
// @Success 202 {object} retryJobResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden — the account that queued the job can no longer sign in or write the folder"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "Conflict — only a failed job can be retried, and a job already reset by a retry is no longer failed"
// @Failure 422 {object} retryRefusalJSON "Unprocessable Entity — the job's inputs no longer exist or no longer read as a video"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /jobs/{id}/retry [post]
func (r *router) retryJob(c *gin.Context) *serverutil.Response {
	_, job, resp := r.loadJob(c)
	if resp != nil {
		return resp
	}
	creator, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Storage:  r.deps.Storage,
		UserID:   job.UserID,
	})
	switch {
	case errors.Is(err, accessutil.ErrCreatorInactive):
		return serverutil.Forbidden(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	if serial, relPath := job.Source(); relPath != "" || job.Kind == photoexportutil.Kind {
		writeDir := path.Dir(accessutil.Canonical(relPath))
		if job.Kind == photoexportutil.Kind || job.Kind == albumexportutil.Kind {
			writeDir = accessutil.Canonical(relPath)
		}
		if !creator.Access.Check(serial, writeDir, accessutil.Write).Allowed {
			return serverutil.Forbidden(errCreatorReadOnly)
		}
	}

	result, err := r.deps.JobQueue.Retry(c.Request.Context(), jobutil.RetryParams{ID: job.ID})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, jobutil.ErrJobNotRetryable):
		return serverutil.Conflict(err)
	case errors.Is(err, jobutil.ErrRetryRejected):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).
			WithData(retryRefusalJSON{Error: err.Error(), Reason: videoutil.ReasonOf(err)})
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(retryJobResponse{JobID: result.Job.ID})
}
