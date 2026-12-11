package v0_admin

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/grouputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// createGroup godoc
// @Summary Create a group
// @Description Creates an empty group and its folder in groups on the internal device, named after the group, with one grant giving the group write there; an existing folder of that name is adopted. The name is trimmed, has 1 to 64 characters, no control characters or slashes, isn't . or .., and is unique ignoring case. Publishes account_changed and new_folder. Admin-only.
// @Tags admin
// @Accept json
// @Produce json
// @Param body body groupNameBody true "The group's name"
// @Success 201 {object} grouputil.Group
// @Failure 400 {object} serverutil.Response "invalid name"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 409 {object} serverutil.Response "a group with that name already exists"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/groups [post]
func (r *router) createGroup(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body groupNameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(grouputil.ErrInvalidGroupName)
	}

	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := grouputil.CreateGroup(c.Request.Context(), grouputil.CreateGroupParams{
		Database: r.deps.Database,
		Files:    files,
		Name:     body.Name,
	})
	if err != nil {
		return groupErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result.Group)
}
