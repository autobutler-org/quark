package v0_version

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"

	"github.com/gin-gonic/gin"
)

type UpdateRequest struct {
	Version string `json:"version"`
}

func (r *adminRouter) doUpdate(c *gin.Context) *serverutil.Response {
	params := UpdateParams{}
	if err := c.ShouldBind(&params); err != nil {
		return serverutil.BadRequest(err)
	}
	if params.Version == "" {
		return serverutil.BadRequest(
			errors.New("version parameter is required"),
		)
	}

	if err := updateutil.ApplyUpdate(params.Source, params.Version); err != nil {
		if errors.Is(err, updateutil.ErrUpdateInProgress) {
			return serverutil.Conflict(err)
		}
		return serverutil.InternalServerError(err)
	}

	go updateutil.ExitForRestart()
	return serverutil.Ok().WithData(params)
}
