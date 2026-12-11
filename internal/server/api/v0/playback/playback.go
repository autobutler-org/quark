// Package v0_playback serves /api/v0/playback: reading and saving how far the
// caller has watched a video, and marking one watched or unwatched. The state
// belongs to the caller's account; no route is admin-only.
package v0_playback

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies required by the playback router.
type Deps struct {
	Database      *db.DatabaseSqlc
	MetadataStore vfs.MetadataStore
	Storage       *storageutil.StorageService
	VFSRegistry   vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
