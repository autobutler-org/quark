// Package v0_albums serves /api/v0/albums: the caller's photo albums, as a list or a nested tree, and the photos in
// them. POST /albums/exports queues a photo-export job copying albums, or the whole library, into a folder,
// and GET /albums/exports/{jobId} summarizes one. PUT and DELETE /albums/{id}/auto-add set and remove the rule an
// album fills itself by (#3568).
package v0_albums

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/albums router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	FileIndex    *indexutil.FileIndex
	JobQueue     *jobutil.Queue
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for /api/v0/albums.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}
