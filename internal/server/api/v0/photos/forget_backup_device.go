package v0_photos

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// forgetBackupDevice godoc
// @Summary Forget a device the account copied photos from
// @Description Drops one of the signed-in account's devices from its backup record, for a phone that was replaced. The photos it copied stay on the Quark.
// @Tags photos
// @Produce json
// @Param id path string true "The device's own id"
// @Success 204 {object} serverutil.Response "No Content"
// @Failure 404 {object} serverutil.Response "Not Found: the account has no device with that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/backup-devices/{id} [delete]
func (r *router) forgetBackupDevice(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := photoutil.ForgetBackupDevice(photoutil.ForgetBackupDeviceParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   access.Principal().UserID,
		ClientID: c.Param("id"),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return serverutil.NotFound(errors.New("no such backup device"))
	}
	return serverutil.Ok().WithStatusCode(204)
}
