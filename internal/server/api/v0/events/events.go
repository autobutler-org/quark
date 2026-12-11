// Package v0_events serves /api/v0/events, the WebSocket that streams event-bus events to open clients, filtered to
// what each user can read, so every client refreshes when the file tree changes.
package v0_events

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// Deps holds the dependencies required by the /api/v0/events router.
type Deps struct {
	AccessCache *accessutil.Cache
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	Storage     *storageutil.StorageService
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
