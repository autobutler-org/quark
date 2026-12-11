package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listLocations(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// The map is a view of the everyday library: the caller's archived and
	// private photos (#3499) and the folders they keep out of Photos (#4172)
	// stay off it, as they stay out of GET /photos.
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	folders, err := callerPhotoFolders(c, r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := photoutil.Locations(photoutil.LocationsParams{List: photoutil.ListPhotosParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Serial:     c.Query("serial"),
		Access:     access,
		Queries:    r.deps.Database.Queries,
		Index:      r.deps.FileIndex,
		Visibility: view,
		Collection: visibilityutil.CollectionLibrary,
		Folders:    folders,
	}})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
