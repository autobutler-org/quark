package admin

import (
	"context"
	"crypto/tls"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log/slog"
	"strconv"
	"time"
)

// Deps holds the dependencies required by the /api/v1/admin router.
type Deps struct {
	Certificate   func(*tls.ClientHelloInfo) (*tls.Certificate, error)
	Database      *db.DatabaseSqlc
	EventBus      *eventbus.Bus
	LANAddresses  func() []string
	Now           func() time.Time
	QuarkName     func(context.Context) string
	VFSRegistry   vfs.Registry
	Settings      *settingsutil.Store
	MultiInstance bool
	// Updater reboots the device where Quark manages its updates. Nil restarts
	// only the Quark process.
	Updater *system.AutoUpdater
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /admin/account-requests/history": {
		Summary:     "List account request decisions",
		Description: "Returns the most recent approvals and denials of account requests, newest first: who asked, the outcome, which admin decided and when. The last 100 decisions are kept. Admin-only.",
		Tags:        []string{"admin"},
		Response:    []Entry{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /admin/approve/{username}": {
		Summary:     "Approve an account request",
		Description: "Turns a pending account request into an active account that can sign in, with a home under users/ on the internal device that it owns. An existing folder of that name under users/ becomes the home. The account starts with the optional apps grant set (the default apps, which the account then follows, when omitted; a list customizes the account), optional landingApp (empty when omitted; non-empty must be in apps), optional pinnedApps (empty when omitted; every id must be in apps), and a one-time copy of the calling admin's own settings (GET /settings/me), if the admin has any; later changes by either do not reach the other. The approval is added to the account request history. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username of the pending request"},
		},
		Request:     approveUserBody{},
		RequestDesc: "Optional list of grantable app ids (the default apps, which the account then follows, when omitted; a list customizes the account), optional landingApp, and optional pinnedApps",
		Errors:      []int{400, 401, 403, 404, 500},
	},
	"PUT /admin/demote/{username}": {
		Summary:     "Demote admin to regular user",
		Description: "Removes admin role from the given username. Refused with 409 while the Quark has at most one active admin. Publishes account_changed, and feed_changed to the account when any feed is published, since admins see every published feed. Admin-only.",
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
		Response:    []Group{},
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
		Response:        Group{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /admin/groups/{id}": {
		Summary:     "Delete a group",
		Description: "Deletes a group, its memberships and every share made to it, so its members lose what only the group gave them. Its folder in groups and its content stay, admin-only from then on. A feed published only to it goes back to its publisher as a personal feed, entries and read state kept, and one published to other groups too just loses it. The everyone group can't be deleted. Publishes access_changed with no path, and feed_changed to everyone who saw a feed published to it. Admin-only.",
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
		Response:        Group{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"DELETE /admin/groups/{id}/members/{userId}": {
		Summary:     "Take an account out of a group",
		Description: "Takes an account out of a group, whatever the account's status, so it loses what only the group gave it. Members of the everyone group can't be changed. Publishes access_changed with no path, and feed_changed to the account when a feed is published to the group. Admin-only.",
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
		Description: "Puts an active account in a group, so it reaches what the group was shared. Adding a member again changes nothing. Members of the everyone group can't be changed. Publishes access_changed with no path when the membership is new, and then feed_changed to the account when a feed is published to the group. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Group id"},
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"GET /admin/invitations": {
		Summary:     "List pending invitations",
		Description: "Returns every non-expired family member invitation waiting to be accepted, newest first (#4450). Secret codes are hashed at rest and never returned again. Admin-only.",
		Tags:        []string{"admin"},
		Response:    []invitationSummary{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/invitations": {
		Summary:         "Create a family member invitation",
		Description:     "Creates a single-use invitation valid for 7 days for a named account (#4450). Returns the one-time code, the Quark's local hosts and certificate fingerprint so the admin can show a QR code or share a link, and reserves the username until accepted, canceled or expired. Works even when account requests are turned off. Admin-only.",
		Tags:            []string{"admin"},
		Request:         createInvitationBody{},
		RequestRequired: true,
		RequestDesc:     "The username to invite, and optional apps and landingApp",
		ResponseStatus:  201,
		Response:        invitationCreated{},
		Errors:          []int{400, 401, 403, 409, 429, 500},
	},
	"DELETE /admin/invitations/{id}": {
		Summary:     "Cancel a pending invitation",
		Description: "Deletes a pending invitation so its link and code stop working and its username is free again (#4450). Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Invitation id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 500},
	},
	"PUT /admin/promote/{username}": {
		Summary:     "Promote user to admin",
		Description: "Grants admin role to the given username. Only an active account can be promoted. Publishes account_changed, and feed_changed to the account when any feed is published, since admins see every published feed. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to promote"},
		},
		Errors: []int{400, 401, 403, 404, 500},
	},
	"GET /admin/restart": {
		Summary:     "Get whether and what a restart restarts",
		Description: "Whether restarting Quark would bring it back, and why not when it would not: not_supervised (it is not running under systemd and QUARK_RESTART_SUPERVISED is not set, so nothing would start it again) or multi_instance (container restarts are managed by the orchestrator). restarts says what goes down: device where Quark can reboot the device it runs on, or quark where only the Quark process restarts. Admin-only.",
		Tags:        []string{"admin"},
		Response:    restartStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/restart": {
		Summary:     "Restart the device, or Quark where it cannot reboot the device",
		Description: "Restarts what GET /admin/restart names. device: the whole device reboots through systemd-logind, which also finishes a staged update, and it is unreachable for a few minutes; a refused reboot answers 500 and restarts nothing. quark: the response goes out first, the process exits about two seconds later, its supervisor starts it again, and it is unavailable for a few seconds. Answers 409 when a restart is unavailable or already in progress, or while an update is being checked for or downloaded. Admin-only.",
		Tags:        []string{"admin"},
		Errors:      []int{401, 403, 409, 500},
	},
	"GET /admin/users": {
		Summary:     "List all users",
		Description: "Returns all registered users, including each account's granted apps, appsCustomized (false while it follows the default apps), preferred landingApp (or null), and pinnedApps. Admin-only. shortRecoveryPhrase is true for an account whose recovery key's phrase had fewer than 16 words or an unknown count (a key stored before #3183), the accounts still to rotate; an account with no recovery key reads false.",
		Tags:        []string{"admin"},
		Response:    []userSummary{},
		Errors:      []int{401, 403, 500},
	},
	"POST /admin/users": {
		Summary:         "Add an account",
		Description:     "Creates an active account with authKey: the standard base64 of the 32-byte key the admin's client derived from the password and the salt GET /auth/salt returned for the new username. Optionally accepts apps naming which grantable apps the account can open (the default apps, which the account then follows, when omitted; a list customizes the account), landingApp (must be empty or present in apps), and pinnedApps (every id must be in apps). A body carrying password, the raw password an app from before auth keys sends, is refused with 426 before anything is checked (#2430). The admin never sees a recovery phrase: the account's client gives it one on its first sign-in. The account's home is made under users/ on the internal device, named after the account, and the account owns it. An existing folder of that name under users/ becomes the home, and a top-level folder of that name does not collide. The account starts with a one-time copy of the calling admin's own settings (GET /settings/me), if the admin has any; later changes by either do not reach the other. Admin-only.",
		Tags:            []string{"admin"},
		Request:         createUserBody{},
		RequestRequired: true,
		RequestDesc:     "The account to add",
		ResponseStatus:  201,
		Response:        userSummary{},
		Errors:          []int{400, 401, 403, 409, 426, 500},
	},
	"PUT /admin/users/{username}/apps": {
		Summary:     "Set an account's granted apps",
		Description: "Replaces the set of grantable apps the named account can open (files, photos, music, videos, calendar, docs, sheets, slides, books, chat, vault, feeds) without changing its admin role. The account is then customized: it stops following the default apps until DELETE /admin/users/{username}/apps. Optionally updates landingApp and/or pinnedApps when explicitly present (leaving omitted fields untouched). With apps omitted, only landingApp and/or pinnedApps change, checked against the apps the account can open now, and an account that follows the default apps keeps following them; at least one of the three is required. Publishes account_changed. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to update"},
		},
		Request:         setUserAppsBody{},
		RequestRequired: true,
		RequestDesc:     "The replacement list of grantable app ids (empty array revokes all grantable apps; omitted keeps the account's apps) and optional landingApp / pinnedApps",
		Response:        setUserAppsResponse{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"DELETE /admin/users/{username}/apps": {
		Summary:     "Reset an account's apps to the default",
		Description: "Has the named account follow the Quark-wide default apps again (#5132): it can open exactly the default apps now and follows every later change to them. Its landingApp and pinnedApps are kept; the response leaves out pinned apps it can no longer open. Publishes account_changed. Admin-only.",
		Tags:        []string{"admin"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "path", Required: true, Description: "Username to reset"},
		},
		Response: setUserAppsResponse{},
		Errors:   []int{401, 403, 404, 500},
	},
	"GET /admin/apps/default": {
		Summary:     "Get the default apps",
		Description: "Returns the Quark-wide default apps (#5132): the grantable app ids every account that is not customized can open. Every app until an admin sets them. Admin-only.",
		Tags:        []string{"admin"},
		Response:    defaultAppsBody{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /admin/apps/default": {
		Summary:         "Set the default apps",
		Description:     "Replaces the Quark-wide default apps (#5132). Every account that follows the default can open exactly these apps from now on; customized accounts keep their own. An account's landingApp and pinnedApps are kept: GET /auth/status leaves out pinned apps it can no longer open, and the app falls back from a landing app it cannot open. Publishes account_changed. Admin-only.",
		Tags:            []string{"admin"},
		Request:         defaultAppsBody{},
		RequestRequired: true,
		RequestDesc:     "The default list of grantable app ids (an empty array is allowed)",
		Response:        defaultAppsBody{},
		Errors:          []int{400, 401, 403, 500},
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

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/admin/users", r.listUsers),
		serverutil.ApiRoute("POST", "/admin/users", r.createUser),
		serverutil.ApiRoute("PUT", "/admin/users/:username/apps", r.setUserApps),
		serverutil.ApiRoute("DELETE", "/admin/users/:username/apps", r.resetUserApps),
		serverutil.ApiRoute("GET", "/admin/apps/default", r.getDefaultApps),
		serverutil.ApiRoute("PUT", "/admin/apps/default", r.setDefaultApps),
		serverutil.ApiRoute("GET", "/admin/invitations", r.listInvitations),
		serverutil.ApiRoute("POST", "/admin/invitations", r.createInvitation),
		serverutil.ApiRoute("DELETE", "/admin/invitations/:id", r.cancelInvitation),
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
		serverutil.ApiRoute("GET", "/admin/restart", r.getRestartStatus),
		serverutil.ApiRoute("POST", "/admin/restart", r.restart),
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
	// Apps names which grantable apps the account can open (#4116), which
	// customizes it. Omitted, it follows the default apps (#5132).
	Apps *[]string `json:"apps,omitempty"`
	// LandingApp sets the account's preferred landing app id (#4120).
	LandingApp *string `json:"landingApp,omitempty"`
	// PinnedApps sets the account's ordered pinned drawer app ids (#4662).
	PinnedApps *[]string `json:"pinnedApps,omitempty"`
}

// approveUserBody carries the optional grant list, landing app, and pinned
// apps when approving an account request (#4116, #4120, #4662).
type approveUserBody struct {
	Apps       *[]string `json:"apps,omitempty"`
	LandingApp *string   `json:"landingApp,omitempty"`
	PinnedApps *[]string `json:"pinnedApps,omitempty"`
}

// setUserAppsBody replaces an account's granted apps (#4116) and optionally
// updates its preferred landing app (#4120) and pinned drawer apps (#4662).
type setUserAppsBody struct {
	Apps       *[]string                      `json:"apps,omitempty"`
	LandingApp apiutil.OptionalNullableString `json:"landingApp,omitempty"`
	PinnedApps apiutil.OptionalStringSlice    `json:"pinnedApps,omitempty"`
}

type setUserAppsResponse struct {
	Apps []string `json:"apps"`
	// AppsCustomized is false when the account follows the default apps (#5132).
	AppsCustomized bool     `json:"appsCustomized"`
	LandingApp     *string  `json:"landingApp"`
	PinnedApps     []string `json:"pinnedApps"`
}

// defaultAppsBody is the Quark-wide default apps (#5132).
type defaultAppsBody struct {
	Apps *[]string `json:"apps"`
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
	// Apps lists the grantable apps the account can open (#4116).
	Apps []string `json:"apps"`
	// AppsCustomized is false when the account follows the default apps, and
	// true when an admin gave it its own (#5132).
	AppsCustomized bool `json:"appsCustomized"`
	// LandingApp is the account's preferred landing app id, or null when unset (#4120).
	LandingApp *string `json:"landingApp"`
	// PinnedApps lists the account's ordered pinned drawer app ids (#4662).
	PinnedApps []string `json:"pinnedApps"`
}

// restartStatusResponse is whether restarting Quark from Settings will bring
// it back.
type restartStatusResponse struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: not_supervised or
	// multi_instance. Empty when available.
	Reason string `json:"reason"`
	// Restarts is what a restart takes down: device or quark.
	Restarts string `json:"restarts"`
}

// idParam reads a numeric id from the URL. One that is not a number names
// nothing, so it is notFound.
func idParam(c *gin.Context, name string, notFound error) (int64, error) {
	id, err := strconv.ParseInt(c.Param(name), 10, 64)
	if err != nil {
		return 0, notFound
	}
	return id, nil
}

// recordDecision adds an approval or a denial to the account request history
// (#2730). The decision has already been made and cannot be taken back, so a
// history that cannot be written is logged rather than failing the request.
func (r *router) recordDecision(c *gin.Context, username, outcome string) {
	decidedBy, _ := ctxutil.Get[string](c, "username")
	err := apiutil.ErrDatabaseUnavailable
	if r.deps.Database != nil {
		err = Append(c.Request.Context(), AppendParams{
			Queries: r.deps.Database.Queries,
			Entry: Entry{
				Username:  username,
				Outcome:   outcome,
				DecidedBy: decidedBy,
				DecidedAt: time.Now().UTC(),
			},
		})
	}
	if err != nil {
		slog.Error("admin: could not record account request decision", "username", username, "outcome", outcome, "err", err)
	}
}

// recordAudit adds what the acting admin did to target to the audit log
// (#5416).
func (r *router) recordAudit(c *gin.Context, action string, target audit.Account, scope string, metadata map[string]any) {
	audit.Log(c.Request.Context(), r.deps.Database.Queries, audit.Entry{
		Actor:    audit.Caller(c),
		Target:   target,
		Action:   action,
		Scope:    scope,
		Metadata: metadata,
	})
}

// copyCallerSettings starts a new account from the acting admin's settings
// (#1914). The account exists either way, so a copy that fails is logged
// rather than failing the request.
func (r *router) copyCallerSettings(c *gin.Context, toUserID int64) {
	fromUserID := apiutil.OptionalCallerID(c)
	if _, err := usersettingsutil.Copy(c.Request.Context(), usersettingsutil.CopyParams{
		Queries:    r.deps.Database.Queries,
		FromUserID: fromUserID,
		ToUserID:   toUserID,
	}); err != nil {
		slog.Warn("admin: could not copy the admin's settings to a new account", "from", fromUserID, "to", toUserID, "err", err)
	}
}
