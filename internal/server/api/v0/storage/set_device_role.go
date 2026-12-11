package v0_storage

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *adminRouter) setDeviceRole(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req struct {
		Serial            string `json:"serial"`
		Role              string `json:"role" binding:"required"`
		Username          string `json:"username" binding:"required"`
		Password          string `json:"password" binding:"required"`
		AcknowledgeHealth bool   `json:"acknowledgeHealth"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	sessionUser, sessionKnown := ctxutil.Get[string](c, "username")

	result, err := deviceutil.SetRole(deviceutil.SetRoleParams{
		Ctx:               c.Request.Context(),
		Queries:           r.deps.Database.Queries,
		Storage:           r.deps.Storage,
		Serial:            req.Serial,
		Role:              req.Role,
		Username:          req.Username,
		Password:          req.Password,
		SessionUsername:   sessionUser,
		SessionKnown:      sessionKnown,
		AcknowledgeHealth: req.AcknowledgeHealth,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"serial": result.Serial,
		"role":   result.Role,
	})
}
