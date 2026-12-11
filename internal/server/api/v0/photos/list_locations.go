package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// listLocations godoc
// @Summary List where photos were taken
// @Description Returns every photo the caller can read that has a GPS position in its EXIF data, for the Locations view's map, newest first. Positions come only from each photo's own EXIF, read by the library index; a photo with no position, or a 0,0 one, is never placed. total counts the caller's photos, located those placed, unlocated the rest, and pending those among the rest whose EXIF the index has not read yet. A photo the caller cannot read, has archived or put in the private collection, or keeps in a folder that does not feed Photos is neither placed nor counted.
// @Tags photos
// @Produce json
// @Param serial query string false "Restrict to one device"
// @Success 200 {object} photoutil.LocationsResult
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/locations [get]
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
