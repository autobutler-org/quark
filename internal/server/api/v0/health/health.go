// Package v0_health serves /api/v0/health, the device metrics the Health page shows and whether the
// database answers.
package v0_health

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/healthutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Deps holds the dependencies used by the health router.
type Deps struct {
	Collector *healthutil.Collector
	Database  *db.DatabaseSqlc
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
