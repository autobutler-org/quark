package favorites

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies used by the favorites router.
type Deps struct {
	Database     *db.DatabaseSqlc
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /photos/favorite": {
		Summary:     "Check if a photo is favorited",
		Description: "Returns whether the specified photo is in the caller's own favorites. Needs read access on the photo.",
		Tags:        []string{"favorites"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo"},
		},
		Response: favoriteResponse{},
		Errors:   []int{400, 404, 500},
	},
	"POST /photos/favorite": {
		Summary:         "Toggle a photo favorite",
		Description:     "Adds the photo to the caller's own favorites if not already favorited; removes it otherwise. Needs read access on the photo.",
		Tags:            []string{"favorites"},
		Request:         favoriteRequest{},
		RequestRequired: true,
		RequestDesc:     "Photo reference",
		Response:        favoriteResponse{},
		Errors:          []int{400, 404, 500},
	},
	"GET /photos/favorites": {
		Summary:     "List all favorited photos",
		Description: "Returns the photos the caller has favorited and can still read, newest first, leaving out the ones in the caller's private collection. Every account has its own favorites, admins included.",
		Tags:        []string{"favorites"},
		Response:    []favoriteItemJSON{},
		Errors:      []int{500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/photos/favorite", r.toggleFavorite),
		serverutil.ApiRoute("GET", "/photos/favorite", r.isFavorite),
		serverutil.ApiRoute("GET", "/photos/favorites", r.listFavorites),
	}, routeOps)
}

type favoriteRequest struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

type favoriteResponse struct {
	IsFavorite bool `json:"isFavorite"`
}

type favoriteItemJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	CreatedAt    string `json:"createdAt"`
}

func (r *router) isFavorite(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}
	serial := c.Query("serial")

	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}

	fav, err := r.deps.Database.Queries.IsFavorite(c.Request.Context(), db.IsFavoriteParams{
		UserID:       access.Principal().UserID,
		DeviceSerial: serial,
		RelPath:      relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(favoriteResponse{
		IsFavorite: fav,
	})
}

func (r *router) listFavorites(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	items, err := r.deps.Database.Queries.ListFavorites(c.Request.Context(), access.Principal().UserID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result := make([]favoriteItemJSON, 0, len(items))
	for _, item := range items {
		// A private photo is out of the caller's favorites as it is out of
		// their albums (#3499); an archived one stays.
		if !access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable ||
			!view.InAlbums(item.DeviceSerial, item.RelPath) {
			continue
		}
		result = append(result, favoriteItemJSON{
			DeviceSerial: item.DeviceSerial,
			RelPath:      item.RelPath,
			CreatedAt:    sqlutil.FormatTime(item.CreatedAt),
		})
	}

	return serverutil.Ok().WithData(result)
}

func (r *router) toggleFavorite(c *gin.Context) *serverutil.Response {
	var req favoriteRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if req.RelPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.DeviceSerial, req.RelPath, accessutil.Read, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}

	isFav, err := ToggleFavorite(
		c.Request.Context(),
		r.deps.Database.Queries,
		access.Principal().UserID,
		req.DeviceSerial,
		req.RelPath,
	)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(favoriteResponse{
		IsFavorite: isFav,
	})
}
