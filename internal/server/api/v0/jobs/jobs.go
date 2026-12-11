// Package v0_jobs serves /api/v0/jobs: listing background jobs, and getting, canceling or retrying one.
package v0_jobs

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// Deps holds the dependencies used by the jobs router.
type Deps struct {
	Database *db.DatabaseSqlc
	JobQueue *jobutil.Queue
	Storage  *storageutil.StorageService
}

// NewRouter returns the router for /api/v0/jobs, the background job queue.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
