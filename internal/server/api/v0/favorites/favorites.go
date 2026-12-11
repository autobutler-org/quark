// Package v0_favorites serves the photo favorites, which sit under /api/v0/photos (/photos/favorite and
// /photos/favorites): marking a photo as a favorite, checking whether one is, and listing them.
package v0_favorites

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// Deps holds the dependencies used by the favorites router.
type Deps struct {
	Database     *db.DatabaseSqlc
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
