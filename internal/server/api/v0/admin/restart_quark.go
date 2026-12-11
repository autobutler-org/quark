package v0_admin

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/restartutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"

	"github.com/gin-gonic/gin"
)

func (r *router) restartQuark(_ *gin.Context) *serverutil.Response {
	if _, err := restartutil.Restart(restartutil.RestartParams{}); err != nil {
		if errors.Is(err, restartutil.ErrUnsupervised) || errors.Is(err, updateutil.ErrUpdateInProgress) {
			return serverutil.Conflict(err)
		}
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}
