// Package v0_thumbnails serves /api/v0/thumbnails, the cached image previews the photo and file views load,
// and takes the thumbnails clients render for files the device cannot decode (PUT). No route is admin-only.
package v0_thumbnails

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/thumbnails router.
type Deps struct {
	Database     *db.DatabaseSqlc
	IOSemaphore  *iosemutil.Semaphore
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for /api/v0/thumbnails.
func NewRouter(deps Deps) serverutil.Router {
	if deps.IOSemaphore == nil {
		deps.IOSemaphore = iosemutil.New()
	}
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}
