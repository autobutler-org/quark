package v0_access

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setAccess(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body setAccessBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := accessutil.SetGrant(accessutil.SetGrantParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		Access:       access,
		DeviceSerial: body.DeviceSerial,
		Path:         body.RelPath,
		UserID:       body.UserID,
		GroupID:      body.GroupID,
		Level:        accessutil.ParseLevel(body.Level),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}
