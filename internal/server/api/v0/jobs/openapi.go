package v0_jobs

import (
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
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
