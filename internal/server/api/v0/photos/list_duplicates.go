package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listDuplicates(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	result, err := photoutil.ListDuplicates(photoutil.ListDuplicatesParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Threshold:  photoutil.ParseDuplicateThreshold(c.Query("threshold")),
		Access:     access,
		Visibility: view,
		Exists:     photoutil.ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(gin.H{"groups": result.Groups})
}
