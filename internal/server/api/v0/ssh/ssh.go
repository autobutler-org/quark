// Package v0_ssh serves the admin-only /api/v0/ssh routes: turning SSH access on and off, setting or clearing its
// password, and managing its authorized keys.
package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"
)

// Deps holds the dependencies required by the SSH router.
type Deps struct {
	SSHSystem sshutil.System
}

// NewRouter returns the SSH access routes. Mount it behind
// middleware.RequireAdmin: they open a shell login to the device (#2131).
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
