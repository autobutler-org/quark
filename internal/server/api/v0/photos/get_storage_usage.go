package v0_photos

import (
	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getStorageUsage(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}

	result, err := photoutil.StorageUsage(photoutil.StorageUsageParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Access:   access,
		Queries:  queries,
		Index:    r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(storageUsageResponse{
		Drives:   result.Drives,
		Accounts: result.Accounts,
		Trash:    result.Trash,
	})
}
