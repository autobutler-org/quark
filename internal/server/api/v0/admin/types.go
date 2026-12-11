package v0_admin

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/admin/users", r.listUsers),
		serverutil.ApiRoute("POST", "/admin/users", r.createUser),
		serverutil.ApiRoute("PUT", "/admin/promote/:username", r.promoteUser),
		serverutil.ApiRoute("PUT", "/admin/demote/:username", r.demoteUser),
		serverutil.ApiRoute("PUT", "/admin/approve/:username", r.approveUser),
		serverutil.ApiRoute("PUT", "/admin/deny/:username", r.denyUser),
		serverutil.ApiRoute("GET", "/admin/account-requests/history", r.listAccountRequestHistory),
		serverutil.ApiRoute("PUT", "/admin/disable/:username", r.disableUser),
		serverutil.ApiRoute("PUT", "/admin/enable/:username", r.enableUser),
		serverutil.ApiRoute("DELETE", "/admin/users/:username", r.deleteUser),
		serverutil.ApiRoute("GET", "/admin/groups", r.listGroups),
		serverutil.ApiRoute("POST", "/admin/groups", r.createGroup),
		serverutil.ApiRoute("PUT", "/admin/groups/:id", r.renameGroup),
		serverutil.ApiRoute("DELETE", "/admin/groups/:id", r.deleteGroup),
		serverutil.ApiRoute("PUT", "/admin/groups/:id/members/:userId", r.addGroupMember),
		serverutil.ApiRoute("DELETE", "/admin/groups/:id/members/:userId", r.removeGroupMember),
		serverutil.ApiRoute("GET", "/admin/repair", r.getRepairStatus),
		serverutil.ApiRoute("POST", "/admin/repair", r.repairInstallation),
		serverutil.ApiRoute("GET", "/admin/restart", r.getRestartStatus),
		serverutil.ApiRoute("POST", "/admin/restart", r.restartQuark),
	}, routeOps)
}

// groupNameBody names a group being created or renamed.
type groupNameBody struct {
	Name string `json:"name"`
}

// deleteUserResponse reports how many owned paths the deleting admin inherited.
type deleteUserResponse struct {
	OwnerRowsReassigned int64 `json:"ownerRowsReassigned"`
}

// createUserBody is an account an admin adds. Every account gets a home named
// after it, so there is nothing to ask for here (#1908).
type createUserBody struct {
	Username string `json:"username" binding:"required"`
	// Password is the raw password an app from before auth keys sends. It is
	// refused with 426 (#2430).
	Password string `json:"password,omitempty"`
	// AuthKey is the standard base64 of the 32-byte key derived from the
	// password (#2430).
	AuthKey string `json:"authKey,omitempty"`
}

type userSummary struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
	IsAdmin  bool   `json:"isAdmin"`
	// Status is pending, active or disabled.
	Status    string `json:"status"`
	CreatedAt string `json:"createdAt"`
	// ShortRecoveryPhrase is true when the account has a recovery key whose
	// phrase had fewer than 16 words or an unknown count, one stored before
	// #3183: the same rule GET /auth/status prompts the owner with. The key's
	// hash itself is never returned.
	ShortRecoveryPhrase bool `json:"shortRecoveryPhrase"`
}

// repairStatusResponse is whether repairing the installation will work.
type repairStatusResponse struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: unsupported_os,
	// not_service or unit_outdated. Empty when available.
	Reason string `json:"reason"`
}

// restartStatusResponse is whether restarting Quark from Settings will bring
// it back.
type restartStatusResponse struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: not_supervised. Empty when
	// available.
	Reason string `json:"reason"`
}
