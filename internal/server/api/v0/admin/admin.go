// Package v0_admin serves the admin-only /api/v0/admin routes: creating, approving, denying, promoting, demoting,
// disabling, enabling and deleting users, groups and their members, listing the history of account request decisions,
// repairing the installation, and restarting Quark.
package v0_admin

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/repairutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies required by the /api/v0/admin router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	RepairSystem repairutil.System
	VFSRegistry  vfs.Registry
	Settings     *settingsutil.Store
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
