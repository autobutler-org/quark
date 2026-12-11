// Package v0_trash serves /api/v0/trash: listing a device's trash and the
// photos in it, restoring items to where they were deleted from, and deleting
// them for good.
package v0_trash

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/trash router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for the trash routes.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}
