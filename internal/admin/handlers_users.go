package admin

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"io"
	"net/http"
	"time"
)

func (r *router) listUsers(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	rows, err := r.deps.Database.Queries.ListUsers(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(fmt.Errorf("list users: %w", err))
	}
	appsByUser, err := authutil.ListAllUserApps(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(fmt.Errorf("list user apps: %w", err))
	}

	summaries := make([]userSummary, 0, len(rows))
	for _, u := range rows {
		apps := appsByUser[u.ID]
		if apps == nil {
			apps = []string{}
		}
		summaries = append(summaries, userSummary{
			ID:                  u.ID,
			Username:            u.Username,
			IsAdmin:             u.IsAdmin != 0,
			Status:              u.Status,
			CreatedAt:           u.CreatedAt.Format(time.RFC3339),
			ShortRecoveryPhrase: authutil.IsShortRecoveryPhrase(u.HasRecoveryKey, u.RecoveryPhraseWords),
			Apps:                apps,
			AppsCustomized:      u.AppsCustomized,
			LandingApp:          authutil.LandingAppFromNull(u.LandingApp),
			PinnedApps:          authutil.ParsePinnedApps(u.PinnedApps),
		})
	}

	return serverutil.Ok().WithData(summaries)
}

func (r *router) createUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req createUserBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.Password); err != nil {
		return serverutil.UpgradeRequired(err)
	}
	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	var pinnedApps []string
	if req.PinnedApps != nil {
		pinnedApps = *req.PinnedApps
	}
	result, err := authutil.CreateUser(c.Request.Context(), authutil.CreateUserParams{
		Database:   r.deps.Database,
		Username:   req.Username,
		AuthKey:    req.AuthKey,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
		Files:      files,
		Apps:       req.Apps,
		LandingApp: req.LandingApp,
		PinnedApps: pinnedApps,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.copyCallerSettings(c, result.UserID)
	r.recordAudit(c, audit.ActionAccountCreated, audit.AccountWithID(c.Request.Context(), r.deps.Database.Queries, result.UserID), "", nil)

	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(userSummary{
		ID:             result.UserID,
		Username:       req.Username,
		Status:         authutil.StatusActive,
		CreatedAt:      result.CreatedAt.Format(time.RFC3339),
		Apps:           result.Apps,
		AppsCustomized: result.AppsCustomized,
		LandingApp:     result.LandingApp,
		PinnedApps:     result.PinnedApps,
	})
}

func (r *router) deleteUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	actorID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}

	result, err := authutil.DeleteUser(c.Request.Context(), authutil.DeleteUserParams{
		Database:    r.deps.Database,
		ActorUserID: actorID,
		Username:    c.Param("username"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	// The account is gone, so the event keeps its name and no id.
	r.recordAudit(c, audit.ActionAccountDeleted, audit.Account{Username: c.Param("username")}, "", map[string]any{
		"ownerRowsReassigned": result.OwnerRowsReassigned,
	})
	// After the account: SQLite can hand its id out again, and the next
	// account must not inherit its picture. Its settings went with its row.
	// Its anonymous poll answers name no account, so no cascade finds them
	// (#3942), and the next account given its id would inherit them.
	if _, err := avatarutil.Remove(avatarutil.RemoveParams{DataDir: storageutil.GetDataDir(), UserID: result.UserID}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := chat.DeleteAnonymousPollAnswers(chat.DeleteAnonymousPollAnswersParams{
		Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, DataDir: storageutil.GetDataDir(), UserID: result.UserID,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok().WithData(deleteUserResponse{OwnerRowsReassigned: result.OwnerRowsReassigned})
}

func (r *router) approveUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req approveUserBody
	if err := c.ShouldBindJSON(&req); err != nil && !errors.Is(err, io.EOF) {
		return serverutil.BadRequest(err)
	}
	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	var pinnedApps []string
	if req.PinnedApps != nil {
		pinnedApps = *req.PinnedApps
	}
	result, err := authutil.ApproveRequest(c.Request.Context(), authutil.ApproveRequestParams{
		Database:   r.deps.Database,
		Username:   c.Param("username"),
		Files:      files,
		Apps:       req.Apps,
		LandingApp: req.LandingApp,
		PinnedApps: pinnedApps,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordDecision(c, c.Param("username"), OutcomeApproved)
	r.recordAudit(c, audit.ActionAccountApproved, audit.AccountWithID(c.Request.Context(), r.deps.Database.Queries, result.UserID), "", nil)
	r.copyCallerSettings(c, result.UserID)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.Ok()
}

func (r *router) setUserApps(c *gin.Context) *serverutil.Response {
	target := c.Param("username")
	if target == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req setUserAppsBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	// Without apps only the landing and pinned apps change, so an account that
	// follows the default apps keeps following them (#5132).
	if req.Apps == nil && !req.LandingApp.Set && !req.PinnedApps.Set {
		return serverutil.BadRequest(errors.New("apps, landingApp or pinnedApps is required"))
	}
	var apps []string
	if req.Apps != nil {
		apps = *req.Apps
	}
	result, err := authutil.SetUserApps(c.Request.Context(), authutil.SetUserAppsParams{
		Database:      r.deps.Database,
		Username:      target,
		Apps:          apps,
		KeepApps:      req.Apps == nil,
		SetLandingApp: req.LandingApp.Set,
		LandingApp:    req.LandingApp.Value,
		SetPinnedApps: req.PinnedApps.Set,
		PinnedApps:    req.PinnedApps.Value,
	})
	return r.userAppsChanged(c, result, err)
}

func (r *router) resetUserApps(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := authutil.ResetUserApps(c.Request.Context(), r.deps.Database, c.Param("username"))
	return r.userAppsChanged(c, result, err)
}

// userAppsChanged answers a change to one account's apps.
func (r *router) userAppsChanged(c *gin.Context, result authutil.SetUserAppsResult, err error) *serverutil.Response {
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordAudit(c, audit.ActionAccountAppsChanged, audit.AccountWithID(c.Request.Context(), r.deps.Database.Queries, result.UserID), "", map[string]any{
		"apps":           result.Apps,
		"appsCustomized": result.AppsCustomized,
	})
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok().WithData(setUserAppsResponse{
		Apps:           result.Apps,
		AppsCustomized: result.AppsCustomized,
		LandingApp:     result.LandingApp,
		PinnedApps:     result.PinnedApps,
	})
}

func (r *router) getDefaultApps(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	apps, err := authutil.DefaultApps(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(defaultAppsBody{Apps: &apps})
}

func (r *router) setDefaultApps(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req defaultAppsBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if req.Apps == nil {
		return serverutil.BadRequest(errors.New("apps is required"))
	}
	apps, err := authutil.SetDefaultApps(c.Request.Context(), r.deps.Database, *req.Apps)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok().WithData(defaultAppsBody{Apps: &apps})
}

func (r *router) denyUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if _, err := authutil.DenyRequest(c.Request.Context(), r.deps.Database.Queries, authutil.DenyRequestParams{
		Username: c.Param("username"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordDecision(c, c.Param("username"), OutcomeDenied)
	// The request is deleted, so the event keeps its name and no id.
	r.recordAudit(c, audit.ActionAccountDenied, audit.Account{Username: c.Param("username")}, "", nil)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

func (r *router) promoteUser(c *gin.Context) *serverutil.Response {
	target := c.Param("username")
	if target == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if err := authutil.PromoteToAdmin(c.Request.Context(), r.deps.Database.Queries, target); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return r.adminChanged(c, target, audit.ActionAccountPromotedAdmin)
}

func (r *router) demoteUser(c *gin.Context) *serverutil.Response {
	target := c.Param("username")
	if target == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if err := authutil.DemoteFromAdmin(c.Request.Context(), r.deps.Database, target); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return r.adminChanged(c, target, audit.ActionAccountDemotedAdmin)
}

func (r *router) enableUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if _, err := authutil.EnableUser(c.Request.Context(), r.deps.Database.Queries, authutil.EnableUserParams{
		Username: c.Param("username"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return r.statusChanged(c, audit.ActionAccountEnabled)
}

func (r *router) disableUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	actorID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}

	if _, err := authutil.DisableUser(c.Request.Context(), authutil.DisableUserParams{
		Database:    r.deps.Database,
		ActorUserID: actorID,
		Username:    c.Param("username"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return r.statusChanged(c, audit.ActionAccountDisabled)
}

// statusChanged answers turning an account off or on: the action in the audit
// log, and account_changed for everyone.
func (r *router) statusChanged(c *gin.Context, action string) *serverutil.Response {
	r.recordAudit(c, action, audit.AccountNamed(c.Request.Context(), r.deps.Database.Queries, c.Param("username")), "", nil)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

func (r *router) listAccountRequestHistory(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := List(c.Request.Context(), ListParams{Queries: r.deps.Database.Queries})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Entries)
}

// adminChanged answers a promote or demote: the action in the audit log,
// account_changed for everyone, and feed_changed for the account when a feed
// is published, so its Feeds reload with or without every published feed
// (#5175).
func (r *router) adminChanged(c *gin.Context, username, action string) *serverutil.Response {
	r.recordAudit(c, action, audit.AccountNamed(c.Request.Context(), r.deps.Database.Queries, username), "", nil)
	reader, err := AdminFeedReader(c.Request.Context(), r.deps.Database, username)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		if reader != 0 {
			r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventFeedChanged, Data: eventbus.FeedChanged{UserID: reader}})
		}
	}
	return serverutil.Ok()
}
