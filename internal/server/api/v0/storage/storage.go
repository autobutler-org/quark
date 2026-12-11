// Package v0_storage serves /api/v0/storage: the storage devices Quark manages, their snapshot backups, and how
// protected the files are. Reading device status, a backup's progress, and protection status is open to any user;
// renaming a device, setting its role, enabling or disabling a USB device, starting or verifying a backup, listing
// and deleting the backups on a drive, reading and setting its backup schedule, and restoring the vaults, the chat,
// albums and favorites, or the files from one are admin-only.
package v0_storage

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/storage routers.
type Deps struct {
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	JobQueue    *jobutil.Queue
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the read-only router for /api/v0/storage.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the routes that change the Quark's drives. Mount it
// behind middleware.RequireAdmin: they affect every account on the Quark.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}
