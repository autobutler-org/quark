// cspell:ignore phototagutil

// Package v0_tags serves photo tags, which sit under /api/v0/photos/tags (#4550, designed in #3707): listing,
// creating, renaming and deleting the caller's own tags, applying them to photos, and reading every account's tags
// on one photo. Each account has its own tags, admins included; no route is admin-only and none takes a user id.
// The logic is phototagutil's.
package v0_tags

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// Deps holds the dependencies required by the photo tags router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
}

// NewRouter returns the photo tag routes.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
