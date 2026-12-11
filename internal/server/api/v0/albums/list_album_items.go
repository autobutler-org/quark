package v0_albums

import (
	"context"
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listAlbumItems(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID, id)
	if resp != nil {
		return resp
	}
	keep, resp := r.itemFilter(c, access.Principal().UserID)
	if resp != nil {
		return resp
	}
	if album.Rules.Valid {
		return r.listCollectionItems(c, access, view, album, keep)
	}
	listResult, err := albumutil.ListItems(context.Background(), albumutil.ListItemsParams{
		Queries: r.deps.Database.Queries,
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

	return serverutil.Ok().WithData(result)
}
