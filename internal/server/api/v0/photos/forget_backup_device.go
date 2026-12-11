package v0_photos

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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
