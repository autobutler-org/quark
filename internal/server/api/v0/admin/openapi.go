package v0_admin

import (
	"github.com/autobutler-org/quark/pkg/util/grouputil"
	"github.com/autobutler-org/quark/pkg/util/requestlogutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /admin/account-requests/history": {
		Summary:     "List account request decisions",
		Description: "Returns the most recent approvals and denials of account requests, newest first: who asked, the outcome, which admin decided and when. The last 100 decisions are kept. Admin-only.",
		Tags:        []string{"admin"},
		Response:    []requestlogutil.Entry{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /admin/approve/{username}": {
		Summary:     "Approve an account request",
		Description: "Turns a pending account request into an active account that can sign in, with a home under users/ on the internal device that it owns. An existing folder of that name under users/ becomes the home. The account starts with a one-time copy of the calling admin's own settings (GET /settings/me), if the admin has any; later changes by either do not reach the other. The approval is added to the account request history. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username of the pending request"},
		},
		Errors: []int{401, 403, 404, 500},
	},
	"PUT /admin/demote/{username}": {
		Summary:     "Demote admin to regular user",
		Description: "Removes admin role from the given username. Refused with 409 while the Quark has at most one active admin. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to demote"},
		},
		Errors: []int{400, 401, 403, 404, 409, 500},
	},
	"PUT /admin/deny/{username}": {
		Summary:     "Deny an account request",
		Description: "Deletes a pending account request. Its username is free again at once. The denial is added to the account request history. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username of the pending request"},
		},
		Errors: []int{401, 403, 404, 500},
	},
	"PUT /admin/disable/{username}": {
		Summary:     "Turn an account off",
		Description: "Stops an account from signing in, and ends its sessions and open event streams. The account keeps its files and shares, so turning it back on restores it. An admin cannot turn off their own account, and the only active admin cannot be turned off. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to turn off"},
		},
		Errors: []int{400, 401, 403, 404, 409, 500},
	},
	"PUT /admin/enable/{username}": {
		Summary:     "Turn an account back on",
		Description: "Lets a disabled account sign in again, with everything it owned when it was turned off. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to turn back on"},
		},
		Errors: []int{401, 403, 404, 500},
	},
	"GET /admin/groups": {
		Summary:     "List groups",
		Description: "Returns every group with its members, the built-in everyone group first and the rest by name. everyone lists no members: it includes every active account. Admin-only.",
		Tags:        []string{"admin"},
		Response:    []grouputil.Group{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/groups": {
		Summary:         "Create a group",
		Description:     "Creates an empty group and its folder in groups on the internal device, named after the group, with one grant giving the group write there; an existing folder of that name is adopted. The name is trimmed, has 1 to 64 characters, no control characters or slashes, isn't . or .., and is unique ignoring case. Publishes account_changed and new_folder. Admin-only.",
		Tags:            []string{"admin"},
		Request:         groupNameBody{},
		RequestRequired: true,
		RequestDesc:     "The group's name",
		ResponseStatus:  201,
		Response:        grouputil.Group{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /admin/groups/{id}": {
		Summary:     "Delete a group",
		Description: "Deletes a group, its memberships and every share made to it, so its members lose what only the group gave them. Its folder in groups and its content stay, admin-only from then on. The everyone group can't be deleted. Publishes access_changed with no path. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Group id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"PUT /admin/groups/{id}": {
		Summary:     "Rename a group",
		Description: "Renames a group under the same rules a new name follows; a group may take its own name in another case. Its folder in groups is renamed to match as an ordinary move does, carrying its shares, favorites and album items, and publishing move and access_changed. The everyone group can't be renamed. The response lists no members. Publishes account_changed. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Group id"},
		},
		Request:         groupNameBody{},
		RequestRequired: true,
		RequestDesc:     "The group's new name",
		Response:        grouputil.Group{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"DELETE /admin/groups/{id}/members/{userId}": {
		Summary:     "Take an account out of a group",
		Description: "Takes an account out of a group, whatever the account's status, so it loses what only the group gave it. Members of the everyone group can't be changed. Publishes access_changed with no path. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Group id"},
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"PUT /admin/groups/{id}/members/{userId}": {
		Summary:     "Add an account to a group",
		Description: "Puts an active account in a group, so it reaches what the group was shared. Adding a member again changes nothing. Members of the everyone group can't be changed. Publishes access_changed with no path when the membership is new. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Group id"},
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"PUT /admin/promote/{username}": {
		Summary:     "Promote user to admin",
		Description: "Grants admin role to the given username. Only an active account can be promoted. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to promote"},
		},
		Errors: []int{400, 401, 403, 404, 500},
	},
	"GET /admin/repair": {
		Summary:     "Get whether the installation can be repaired",
		Description: "Whether restarting Quark would reapply its system setup, and why not when it would not: unsupported_os, not_service, or unit_outdated (the installed unit predates the setup step; a one-time `sudo quark install` fixes that). Admin-only.",
		Tags:        []string{"admin"},
		Response:    repairStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/repair": {
		Summary:     "Repair the installation",
		Description: "Restarts Quark so the service reapplies its system setup as root before it starts again. The response goes out first; the process exits about two seconds later and is unavailable for a few seconds. Admin-only.",
		Tags:        []string{"admin"},
		Errors:      []int{401, 403, 409, 500},
	},
	"GET /admin/restart": {
		Summary:     "Get whether Quark can restart itself",
		Description: "Whether restarting Quark would bring it back, and why not when it would not: not_supervised (it is not the installed service and QUARK_RESTART_SUPERVISED is not set, so nothing would start it again). Admin-only.",
		Tags:        []string{"admin"},
		Response:    restartStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/restart": {
		Summary:     "Restart Quark",
		Description: "Restarts Quark. The response goes out first; the process exits about two seconds later, its supervisor starts it again, and it is unavailable for a few seconds. Admin-only.",
		Tags:        []string{"admin"},
		Errors:      []int{401, 403, 409, 500},
	},
	"GET /admin/users": {
		Summary:     "List all users",
		Description: "Returns all registered users. Admin-only. shortRecoveryPhrase is true for an account whose recovery key's phrase had fewer than 16 words or an unknown count (a key stored before #3183), the accounts still to rotate; an account with no recovery key reads false.",
		Tags:        []string{"admin"},
		Response:    []userSummary{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/users": {
		Summary:         "Add an account",
		Description:     "Creates an active account with authKey: the standard base64 of the 32-byte key the admin's client derived from the password and the salt GET /auth/salt returned for the new username. A body carrying password, the raw password an app from before auth keys sends, is refused with 426 before anything is checked (#2430). The admin never sees a recovery phrase: the account's client gives it one on its first sign-in. The account's home is made under users/ on the internal device, named after the account, and the account owns it. An existing folder of that name under users/ becomes the home, and a top-level folder of that name does not collide. The account starts with a one-time copy of the calling admin's own settings (GET /settings/me), if the admin has any; later changes by either do not reach the other. Admin-only.",
		Tags:            []string{"admin"},
		Request:         createUserBody{},
		RequestRequired: true,
		RequestDesc:     "The account to add",
		ResponseStatus:  201,
		Response:        userSummary{},
		Errors:          []int{400, 401, 403, 409, 426, 500},
	},
	"DELETE /admin/users/{username}": {
		Summary:     "Delete an account",
		Description: "Deletes an account, its sessions, its shares and its group memberships. Its files stay where they are, and every path it owned becomes owned by the admin deleting it. An admin cannot delete their own account here, and the only active admin cannot be deleted. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to delete"},
		},
		Response: deleteUserResponse{},
		Errors:   []int{400, 401, 403, 404, 409, 500},
	},
}
