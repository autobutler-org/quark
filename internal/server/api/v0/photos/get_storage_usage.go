package v0_photos

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// getStorageUsage godoc
// @Summary Space used by photos and videos
// @Description Totals the space photos and videos the caller can read take on each drive, for the Photos storage view. Photos are what GET /photos lists; videos are every video in the same folders, a Live Photo's companion included. For an admin, accounts splits the same files by the account or group owning the folder each sits in, with an empty name for folders nobody owns; a non-admin gets no accounts. trash is what the caller can see in each drive's trash, counted apart. The biggest items are GET /photos with sort=size.
// @Tags photos
// @Produce json
// @Success 200 {object} storageUsageResponse
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/storage [get]
func getStorageUsage(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	var queries db.Querier
	if database := deps.Database(); database != nil {
		queries = database.Queries
	}

	result, err := photoutil.StorageUsage(photoutil.StorageUsageParams{
		Ctx:      c.Request.Context(),
		Registry: deps.VFSRegistry(),
		Access:   access,
		Queries:  queries,
		Index:    deps.FileIndex(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(storageUsageResponse{
		Drives:   result.Drives,
		Accounts: result.Accounts,
		Trash:    result.Trash,
	})
}

var getStorageUsageRoute = serverutil.ApiRoute("GET", "/photos/storage", getStorageUsage)
