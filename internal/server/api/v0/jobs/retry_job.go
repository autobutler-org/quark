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
