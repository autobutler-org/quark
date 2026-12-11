package v0_admin

import (
	"github.com/autobutler-org/quark/pkg/util/restartutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getRestartStatus(_ *gin.Context) *serverutil.Response {
	result, err := restartutil.GetStatus(restartutil.GetStatusParams{})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(restartStatusResponse{
		Available: result.Available,
		Reason:    string(result.Reason),
	})
}
