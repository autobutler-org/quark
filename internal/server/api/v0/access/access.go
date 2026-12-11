// Package v0_access serves /api/v0/access: the path-based grants that share a folder with a user or group —
// listing, setting and revoking them — and what has been shared with the caller.
package v0_access

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// Deps holds the dependencies required by the /api/v0/access router.
type Deps struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Storage  *storageutil.StorageService
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
