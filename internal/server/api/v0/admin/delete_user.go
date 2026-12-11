package v0_admin

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// deleteUser godoc
// @Summary Delete an account
// @Description Deletes an account, its sessions, its shares and its group memberships. Its files stay where they are, and every path it owned becomes owned by the admin deleting it. An admin cannot delete their own account here, and the only active admin cannot be deleted. Admin-only.
// @Tags admin
// @Produce json
// @Param username path string true "Username to delete"
// @Success 200 {object} deleteUserResponse
// @Failure 400 {object} serverutil.Response "the caller's own account"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no account has that username"
// @Failure 409 {object} serverutil.Response "the only active admin"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/users/{username} [delete]
func (r *router) deleteUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	actorID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}

	result, err := authutil.DeleteUser(c.Request.Context(), authutil.DeleteUserParams{
		Database:    r.deps.Database,
		ActorUserID: actorID,
		Username:    c.Param("username"),
	})
	if err != nil {
		return accountErrorResponse(err)
	}
	// After the account: SQLite can hand its id out again, and the next
	// account must not inherit its picture. Its settings went with its row.
	// Its anonymous poll answers name no account, so no cascade finds them
	// (#3942), and the next account given its id would inherit them.
	if _, err := avatarutil.Remove(avatarutil.RemoveParams{DataDir: storageutil.GetDataDir(), UserID: result.UserID}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := chatutil.DeleteAnonymousPollAnswers(chatutil.DeleteAnonymousPollAnswersParams{
		Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, DataDir: storageutil.GetDataDir(), UserID: result.UserID,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok().WithData(deleteUserResponse{OwnerRowsReassigned: result.OwnerRowsReassigned})
}
