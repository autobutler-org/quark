package v0_access

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listAccess godoc
// @Summary List who can reach a file or folder
// @Description Returns the grants on a path, then one inherited grant per account or group for the highest level a parent folder gives it; a grant whose from is not relPath is inherited and is changed on that folder. Only an owner of the path, directly or through a parent folder, or an admin may see them. canManage and canGrantOwner are true in every answer.
// @Tags access
// @Produce json
// @Param serial query string false "Device serial; empty is the internal device"
// @Param relPath query string true "Path on the device"
// @Success 200 {object} accessutil.GrantsResult
// @Failure 400 {object} serverutil.Response "a path in the trash"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller can read the path but doesn't own it"
// @Failure 404 {object} serverutil.Response "the caller can't read the path"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /access [get]
func (r *router) listAccess(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := accessutil.ListGrants(accessutil.ListGrantsParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		Access:       access,
		DeviceSerial: c.Query("serial"),
		Path:         c.Query("relPath"),
	})
	if err != nil {
		return grantError(err)
	}
	return serverutil.Ok().WithData(result)
}
