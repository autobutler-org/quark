package v0_albums

import (
	"context"
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"

	"github.com/gin-gonic/gin"
)

// listAlbumItems godoc
// @Summary List photos in an album
// @Description Returns the photo items (pointers) the caller can read in one of the caller's albums. A rule-based collection (#3570) answers the library photos its rules keep, videos included, less the ones taken out of it; such an item has id 0 and the file's modification time as addedAt. q keeps the items whose file name contains that text, ignoring case; tag keeps the ones that carry every listed tag of the caller's own, and favorite=true the caller's favorites. Each applies after the access check and before sorting.
// @Tags albums
// @Produce json
// @Param id path int true "Album ID"
// @Param sort query string false "Sort field: added (date added), taken (date taken) or name (default added)"
// @Param order query string false "Sort order: asc or desc (default desc)"
// @Param stacks query bool false "Mark the RAW+JPEG pairs and bursts among the album's items and list each one's members together (default false)"
// @Param q query string false "File name substring to keep, ignoring case. Blank lists every item"
// @Param tag query []int false "Keep the items carrying every one of these tags of the caller's; repeat it for more than one" collectionFormat(multi)
// @Param favorite query bool false "Keep only the caller's favorites (default false)"
// @Success 200 {array} AlbumItemJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found: no album of the caller's has that id, or a tag that is not one of the caller's"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/items [get]
func listAlbumItems(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	album, resp := loadAlbum(c.Request.Context(), deps.Database().Queries, access.Principal().UserID, id)
	if resp != nil {
		return resp
	}
	keep, resp := itemFilter(c, deps, access.Principal().UserID)
	if resp != nil {
		return resp
	}
	if album.Rules.Valid {
		return listCollectionItems(c, deps, access, view, album, keep)
	}
	listResult, err := albumutil.ListItems(context.Background(), albumutil.ListItemsParams{
		Queries: deps.Database().Queries,
		Access:  access,
		AlbumID: id,
		Sort:    photoutil.ParseSort(c.Query("sort")),
		Order:   photoutil.ParseOrder(c.Query("order")),
		// An archived photo stays in its albums; a private one is out of them.
		Visibility: view,
		Stacks:     c.Query("stacks") == "true",
		Query:      c.Query("q"),
		Keep:       keep,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result := make([]AlbumItemJSON, 0, len(listResult.Items))
	for _, item := range listResult.Items {
		result = append(result, AlbumItemJSON{
			ID:           item.ID,
			AlbumID:      item.AlbumID,
			DeviceSerial: item.DeviceSerial,
			RelPath:      item.RelPath,
			AddedAt:      sqlutil.FormatTime(item.AddedAt),
			TakenAt:      takenAt(listResult.TakenAt, item.ID),
			StackID:      listResult.Stacks[item.ID].ID,
			StackKind:    listResult.Stacks[item.ID].Kind,
			AutoAdded:    item.AutoAdded,
		})
	}

	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(result)
}

var listAlbumItemsRoute = serverutil.ApiRoute(
	"GET", "/albums/:id/items", listAlbumItems,
)
