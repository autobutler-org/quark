package v0_access

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// revokeAccess godoc
// @Summary Stop sharing a file or folder
// @Description Removes one account's or group's grant on exactly this path and returns the path's grants as they now stand. Only an owner of the path or an admin may. Access a parent folder gives is removed on that folder instead. A non-admin can't remove their own owner row on the path; another owner or an admin may remove the last one. Publishes access_changed for the path.
// @Tags access
// @Accept json
// @Produce json
// @Param body body revokeAccessBody true "The path and one account or group"
// @Success 200 {object} accessutil.GrantsResult
// @Failure 400 {object} serverutil.Response "a path in the trash, not exactly one account or group, or the caller's own owner row"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller can read the path but doesn't own it"
// @Failure 404 {object} serverutil.Response "the caller can't read the path, or that account or group has no access to it"
// @Failure 409 {object} serverutil.Response "the access comes from a parent folder"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /access [delete]
func (r *router) revokeAccess(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body revokeAccessBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := accessutil.RevokeGrant(accessutil.RevokeGrantParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		Access:       access,
		DeviceSerial: body.DeviceSerial,
		Path:         body.RelPath,
		UserID:       body.UserID,
		GroupID:      body.GroupID,
	})
	if err != nil {
		return grantError(err)
	}
	return serverutil.Ok().WithData(result)
}
