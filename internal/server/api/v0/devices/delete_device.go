package v0_devices

import (
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// deleteDevice godoc
// @Summary Remove a connected device record
// @Description Deletes a connected device entry by ID
// @Tags devices
// @Param id path int true "Device ID"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /devices/{id} [delete]
func (r *adminRouter) deleteDevice(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if err := r.deps.Database.Queries.DeleteConnectedDevice(c.Request.Context(), id); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}
