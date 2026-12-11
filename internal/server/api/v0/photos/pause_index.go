package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) pauseIndex(c *gin.Context) *serverutil.Response {
	result, err := photoutil.PauseIndex(photoutil.PauseIndexParams{
		Control: r.deps.PhotoIndex, EventBus: r.deps.EventBus,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
