package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) getIndexStatus(c *gin.Context) *serverutil.Response {
	result, err := photoutil.IndexStatus(photoutil.IndexStatusParams{Control: r.deps.PhotoIndex})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
