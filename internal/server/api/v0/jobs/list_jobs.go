package v0_jobs

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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
