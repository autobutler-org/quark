package system

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/takeout"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"path"
	"strconv"
)

func (r *jobsRouter) cancelJob(c *gin.Context) *serverutil.Response {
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

func (r *jobsRouter) getJob(c *gin.Context) *serverutil.Response {
	access, job, resp := r.loadJob(c)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(access.RedactJob(job))
}

// parseJobID reads the :id path parameter.
func parseJobID(c *gin.Context) (int64, error) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return 0, fmt.Errorf("invalid job id %q", c.Param("id"))
	}
	return id, nil
}

// loadJob loads the caller's access and the job the :id path parameter names.
// A job the caller may not see answers 404, the same as one that doesn't
// exist, so ids can't be probed (#1979).
func (r *jobsRouter) loadJob(c *gin.Context) (accessutil.Access, jobutil.Job, *serverutil.Response) {
	id, err := parseJobID(c)
	if err != nil {
		return accessutil.Access{}, jobutil.Job{}, serverutil.BadRequest(err)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return accessutil.Access{}, jobutil.Job{}, resp
	}
	result, err := r.deps.JobQueue.Get(c.Request.Context(), jobutil.GetParams{ID: id})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return accessutil.Access{}, jobutil.Job{}, serverutil.NotFound(err)
	case err != nil:
		return accessutil.Access{}, jobutil.Job{}, serverutil.InternalServerError(err)
	case !access.CanSeeJob(result.Job):
		return accessutil.Access{}, jobutil.Job{}, serverutil.NotFound(jobutil.ErrJobNotFound)
	}
	return access, result.Job, nil
}

// JobsDeps holds the dependencies used by the jobs jobsRouter.
type JobsDeps struct {
	Database *db.DatabaseSqlc
	JobQueue *jobutil.Queue
	Storage  *storageutil.StorageService
}

// NewJobsRouter returns the jobsRouter for /api/v0/jobs, the background job queue.
func NewJobsRouter(deps JobsDeps) serverutil.Router {
	return &jobsRouter{deps: deps}
}

func (r *jobsRouter) listJobs(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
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

var jobsRouteOps = map[string]serverutil.OperationSpec{
	"GET /jobs": {
		Summary:     "List background jobs",
		Description: "Returns the jobs of the requested kinds the caller may see, newest first, finished ones included. An admin sees every job; anyone else sees the jobs they queued whose file they can still read, with error left blank. This is the source of truth for job state; the job_* events are a hint to refresh and can be dropped.",
		Tags:        []string{"jobs"},
		Params: []serverutil.ParamSpec{
			{Name: "kind", In: "query", Type: "array", ItemsType: "string", Required: true, Description: "Job kinds to list; repeat for more than one (kind=video-transcode&kind=...)"},
		},
		Response: []jobutil.Job{},
		Errors:   []int{400, 500},
	},
	"DELETE /jobs/{id}": {
		Summary:     "Cancel a background job",
		Description: "Cancels a pending or running job and returns it, now canceled. A pending job never runs; a running job is stopped and cleans up after itself. Only the account that queued the job, or an admin, may cancel it; any other caller gets 404.",
		Tags:        []string{"jobs"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Job ID"},
		},
		Response: jobutil.Job{},
		Errors:   []int{400, 404, 409, 500},
	},
	"GET /jobs/{id}": {
		Summary:     "Get a background job",
		Description: "Returns one background job by id. A caller who is not an admin gets only a job they queued whose file they can still read, with error left blank; any other job is 404.",
		Tags:        []string{"jobs"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Job ID"},
		},
		Response: jobutil.Job{},
		Errors:   []int{400, 404, 500},
	},
	"POST /jobs/{id}/retry": {
		Summary:     "Retry a background job",
		Description: "Resets a failed job to pending so it runs again. It keeps its id and createdAt; progress, error, startedAt, and finishedAt are cleared, and the returned jobId is the same id. Only the account that queued the job, or an admin, may retry it; any other caller gets 404. The job runs as the account that queued it, which must still be active and able to write the folder of the file the job works on, or the retry is refused with 403. A retry whose inputs no longer exist, such as a transcode of a video that was moved or deleted, is refused with 422. When that input is a video that is there but no longer reads as one, the body's reason names why, as on the /videos routes.",
		Tags:        []string{"jobs"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Job ID"},
		},
		ResponseStatus: 202,
		Response:       retryJobResponse{},
		Errors:         []int{400, 403, 404, 409, 422, 500},
	},
}

// errCreatorReadOnly refuses a retry whose job could not write its output,
// because the account that queued it can no longer write the folder.
var errCreatorReadOnly = errors.New("the account that queued this job can't save files in that folder")

func (r *jobsRouter) retryJob(c *gin.Context) *serverutil.Response {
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
	if serial, relPath := job.Source(); relPath != "" || job.Kind == photos.Kind {
		writeDir := path.Dir(accessutil.Canonical(relPath))
		if job.Kind == photos.Kind || job.Kind == albums.Kind || job.Kind == takeout.Kind || job.Kind == gdrive.Kind || job.Kind == camera.Kind ||
			job.Kind == versions.RetentionKind {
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
			WithData(retryRefusalJSON{Error: err.Error(), Reason: videos.ReasonOf(err)})
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(retryJobResponse{JobID: result.Job.ID})
}

type jobsRouter struct {
	deps JobsDeps
}

func (r *jobsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/jobs", r.listJobs),
		serverutil.ApiRoute("GET", "/jobs/:id", r.getJob),
		serverutil.ApiRoute("DELETE", "/jobs/:id", r.cancelJob),
		serverutil.ApiRoute("POST", "/jobs/:id/retry", r.retryJob),
	}, jobsRouteOps)
}

// retryJobResponse is returned when a retry is queued. JobID is the retried
// job's own id.
type retryJobResponse struct {
	JobID int64 `json:"jobId"`
}

// retryRefusalJSON is the body of a 422 refusing a retry whose inputs no
// longer exist or no longer read as a video.
type retryRefusalJSON struct {
	// Error is the cause in full, for logs.
	Error string `json:"error"`
	// Reason is the cause as videoutil.ReasonOf names it, for a transcode
	// whose source is there but can't be read, or empty when there is none to
	// name, such as a source that was deleted.
	Reason videos.Reason `json:"reason"`
}
