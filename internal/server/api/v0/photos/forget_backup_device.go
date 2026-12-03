package v0_photos

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func forgetBackupDevice(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := photoutil.ForgetBackupDevice(photoutil.ForgetBackupDeviceParams{
		Ctx:      c.Request.Context(),
		Queries:  deps.Database().Queries,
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

var forgetBackupDeviceRoute = serverutil.ApiRoute("DELETE", "/photos/backup-devices/:id", forgetBackupDevice)
