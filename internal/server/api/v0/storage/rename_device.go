package v0_storage

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *adminRouter) renameDevice(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	serial := c.Query("serial")

	var req struct {
		Name string `json:"name" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := deviceutil.Rename(deviceutil.RenameParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Serial:  serial,
		Name:    req.Name,
	})
	switch {
	case errors.Is(err, deviceutil.ErrInvalidDeviceName):
		// The endpoint has never said which rule the name broke; keep it that way.
		return serverutil.BadRequest(nil)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(gin.H{"serial": serial, "name": result.Name})
}
