package admin

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"net/http"
)

func (r *router) listGroups(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	result, err := ListGroups(c.Request.Context(), ListGroupsParams{Database: r.deps.Database})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Groups)
}

func (r *router) createGroup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body groupNameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGroupName)
	}

	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := CreateGroup(c.Request.Context(), CreateGroupParams{
		Database: r.deps.Database,
		Files:    files,
		Name:     body.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result.Group)
}

func (r *router) renameGroup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	groupID, err := idParam(c, "id", ErrGroupNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	var body groupNameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGroupName)
	}

	result, err := RenameGroup(c.Request.Context(), RenameGroupParams{
		Database: r.deps.Database,
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		GroupID:  groupID,
		Name:     body.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok().WithData(result.Group)
}

func (r *router) deleteGroup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	groupID, err := idParam(c, "id", ErrGroupNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	readers, err := GroupFeedReaders(c.Request.Context(), r.deps.Database, groupID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := DeleteGroup(c.Request.Context(), DeleteGroupParams{
		Database: r.deps.Database,
		GroupID:  groupID,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publishGroupChanged(eventbus.FeedChanged{Audience: readers}, len(readers) > 0)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) addGroupMember(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	groupID, err := idParam(c, "id", ErrGroupNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	userID, err := idParam(c, "userId", authutil.ErrUserNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	result, err := AddMember(c.Request.Context(), AddMemberParams{
		Database: r.deps.Database,
		GroupID:  groupID,
		UserID:   userID,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if result.Added {
		return r.memberChanged(c, groupID, userID, audit.ActionGroupMemberAdded)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) removeGroupMember(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	groupID, err := idParam(c, "id", ErrGroupNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	userID, err := idParam(c, "userId", ErrNotMember)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	if err := RemoveMember(c.Request.Context(), RemoveMemberParams{
		Database: r.deps.Database,
		GroupID:  groupID,
		UserID:   userID,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return r.memberChanged(c, groupID, userID, audit.ActionGroupMemberRemoved)
}

// memberChanged answers a membership change: the action in the audit log,
// access_changed for everyone, and feed_changed for the account when the
// group has a published feed, so its Feeds reload (#5175).
func (r *router) memberChanged(c *gin.Context, groupID, userID int64, action string) *serverutil.Response {
	scope := ""
	if group, err := r.deps.Database.Queries.GetGroup(c.Request.Context(), groupID); err == nil {
		scope = "group:" + group.Name
	}
	r.recordAudit(c, action, audit.AccountWithID(c.Request.Context(), r.deps.Database.Queries, userID), scope, nil)
	readers, err := GroupFeedReaders(c.Request.Context(), r.deps.Database, groupID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	r.publishGroupChanged(eventbus.FeedChanged{UserID: userID}, len(readers) > 0)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// publishGroupChanged publishes access_changed, then feed with feed_changed
// when feeds is set.
func (r *router) publishGroupChanged(feed eventbus.FeedChanged, feeds bool) {
	if r.deps.EventBus == nil {
		return
	}
	r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	if feeds {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventFeedChanged, Data: feed})
	}
}

func (r *router) getRestartStatus(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Ok().WithData(restartStatusResponse{
			Available: false,
			Reason:    string(RestartReasonMultiInstance),
			Restarts:  RestartsQuark,
		})
	}
	if r.restartsDevice(c) {
		return serverutil.Ok().WithData(restartStatusResponse{Available: true, Restarts: RestartsDevice})
	}
	result := GetRestartStatus()
	return serverutil.Ok().WithData(restartStatusResponse{
		Available: result.Available,
		Reason:    string(result.Reason),
		Restarts:  RestartsQuark,
	})
}

// restartsDevice reports whether a restart reboots the whole device rather
// than only the Quark process.
func (r *router) restartsDevice(c *gin.Context) bool {
	return r.deps.Updater != nil && r.deps.Updater.CanRebootDevice(c.Request.Context())
}

func (r *router) restart(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrRestartMultiInstance)
	}
	if r.restartsDevice(c) {
		// A refused reboot is an error, never a restart of Quark alone: that
		// would leave a downloaded update unfinished (#5930).
		if err := r.deps.Updater.RebootDevice(c.Request.Context()); err != nil {
			return serverutil.ErrorResponse(err)
		}
		return serverutil.Ok()
	}
	if err := Restart(); err != nil {
		if errors.Is(err, ErrUnsupervised) || errors.Is(err, ErrRestartInProgress) {
			return serverutil.Conflict(err)
		}
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}
