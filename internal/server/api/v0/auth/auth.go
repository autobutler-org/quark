// Package v0_auth serves /api/v0/auth: first-boot setup, login and logout, account recovery, requests for an
// account, the salt a client derives its auth key with, the caller's recovery key and password, and the caller's sessions and
// account. Setup, login, salt, recover, recover/keys, recover/vault-key, request-account and status are exempt from
// the session check. A raw password or recovery phrase is taken only to move a legacy account to keys, once each: the
// password beside an authKey at login, and the phrase at recover/keys, recover/vault-key and, beside both new keys, at
// recover. Any other body shaped like an app from before auth keys gets 426 (#2430).
package v0_auth

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies for the /api/v0/auth router.
type Deps struct {
	AuthRateLimiter *ratelimitutil.Limiter
	Database        *db.DatabaseSqlc
	EventBus        *eventbus.Bus
	LoginGuard      *ratelimitutil.LoginGuard
	Settings        *settingsutil.Store
	Storage         *storageutil.StorageService
	VFSRegistry     vfs.Registry
}

// NewRouter returns the router for /api/v0/auth.
func NewRouter(deps Deps) serverutil.Router {
	if deps.AuthRateLimiter == nil {
		deps.AuthRateLimiter = ratelimitutil.New()
	}
	if deps.LoginGuard == nil {
		deps.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{})
	}
	if deps.Settings == nil && deps.Database != nil {
		deps.Settings = settingsutil.NewStore(deps.Database.Queries)
	}
	return &router{deps: deps}
}
