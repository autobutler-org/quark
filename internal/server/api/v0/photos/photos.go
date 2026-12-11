// Package v0_photos serves /api/v0/photos: the photo library listing and its file name search, the
// library's photo count per month under GET /photos/timeline, a photo's
// metadata, the video embedded in a motion photo, where photos were taken (GET /photos/locations) and the
// offline map tiles their map is drawn on (GET /photos/map-tiles/{z}/{x}/{y}), likely duplicates and deleting
// a copy into the one kept,
// the space photos and videos take per drive and, for an admin, per account, which content hashes the account
// already holds, rotating or copying a photo, finishing an edit: saving it over the photo or as a copy,
// adjusting its light and color or correcting its perspective and lens on the Quark first and previewing
// either, applying one adjustment to many photos as a job, each account's saved edit presets under
// /photos/presets, blurring regions of it or breaking them into blocks on the Quark first, and reverting a
// photo to its original, exporting the companion clip of a paired photo, exporting photos as new files of a
// chosen size, format, quality and metadata, or as a download, making a collage or an animated GIF from
// several photos, the backup record under /photos/backup-devices: which devices the account copies photos
// from and what each has on the Quark, and each account's archive and private collection (#3499): marking
// photos, and unlocking or locking the private collection on a session. The library index status and pausing
// or resuming the pass behind it, GET /photos/index-status and POST /photos/index/pause and
// /photos/index/resume, are admin-only.
package v0_photos

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/photos router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	FileIndex    *indexutil.FileIndex
	IOSemaphore  *iosemutil.Semaphore
	JobQueue     *jobutil.Queue
	PhotoEdits   *photoeditutil.Store
	PhotoPresets *photopresetutil.Store
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// AdminDeps holds the dependencies for the /api/v0/photos admin index router.
type AdminDeps struct {
	EventBus   *eventbus.Bus
	PhotoIndex *photoutil.IndexControl
}

// NewRouter returns the router for /api/v0/photos.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoEdits == nil {
		deps.PhotoEdits = photoeditutil.NewStore()
	}
	if deps.PhotoPresets == nil {
		deps.PhotoPresets = photopresetutil.NewStore()
	}
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

// NewAdminRouter returns the photo library index routes. Mount it behind
// middleware.RequireAdmin: the status names failed files on every device, and
// a pause holds the pass for everyone.
func NewAdminRouter(deps AdminDeps) serverutil.Router {
	if deps.PhotoIndex == nil {
		deps.PhotoIndex = photoutil.NewIndexControl()
	}
	return &adminRouter{deps: deps}
}
