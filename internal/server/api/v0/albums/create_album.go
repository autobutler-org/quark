package v0_albums

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// createAlbum godoc
// @Summary Create a photo album or a rule-based collection
// @Description Creates a photo album owned by the caller, optionally nested under one of the caller's albums. The name cannot contain / and must be unique among its siblings ignoring case; the caller's root albums, their Favorites album included, are siblings of each other.
// @Description With rules, the album is a rule-based collection (#3570): its photos are the library's photos the rules keep, worked out each time it is listed, and no file is copied or moved. With preset (screenshots or documents) it is a collection started from that preset's name and rules, and name and rules are ignored; starting a preset the caller already has answers 200 with that collection.
// @Tags albums
// @Accept json
// @Produce json
// @Param body body createAlbumRequest true "Album name and optional parent ID, rules or preset"
// @Success 200 {object} AlbumJSON "The preset the caller had already started"
// @Success 201 {object} AlbumJSON
// @Failure 400 {object} serverutil.Response "Bad Request: missing name, a / in the name, rules that cannot be read, an unknown preset, or parent not found among the caller's albums"
// @Failure 403 {object} serverutil.Response "Forbidden: a system album or a collection as the parent"
// @Failure 409 {object} serverutil.Response "Conflict: an album with that name already exists here"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums [post]
func createAlbum(c *gin.Context) *serverutil.Response {
	var req createAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil || (strings.TrimSpace(req.Name) == "" && req.Preset == "") {
		return serverutil.BadRequest(errors.New("name is required"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	userID := callerID(c)
	var parentID sql.NullInt64
	if req.ParentID != nil {
		parent, err := deps.Database().Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: *req.ParentID, UserID: userID})
		if err != nil {
			return serverutil.BadRequest(errors.New("parent album not found"))
		}
		if resp := forbidPicking(parent); resp != nil {
			return resp
		}
		parentID = sql.NullInt64{Int64: *req.ParentID, Valid: true}
	}

	if req.Rules == nil && req.Preset == "" {
		result, err := albumutil.CreateAlbum(c.Request.Context(), albumutil.CreateAlbumParams{
			Queries:  deps.Database().Queries,
			UserID:   userID,
			Name:     req.Name,
			ParentID: parentID,
		})
		if err != nil {
			return albumWriteError(err)
		}
		return serverutil.Ok().WithStatusCode(201).WithContentType(serverutil.ContentTypeJSON).WithData(toAlbumJSON(result.Album, 0))
	}

	params := collectionutil.CreateParams{
		Ctx:      c.Request.Context(),
		Queries:  deps.Database().Queries,
		UserID:   userID,
		Preset:   req.Preset,
		Name:     req.Name,
		ParentID: parentID,
	}
	if req.Rules != nil {
		params.Rules = *req.Rules
	}
	result, err := collectionutil.Create(params)
	if err != nil {
		return collectionError(err)
	}
	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	status := 201
	if result.Existed {
		status = 200
	}
	return serverutil.Ok().WithStatusCode(status).WithContentType(serverutil.ContentTypeJSON).
		WithData(toAlbumJSON(result.Album, countItems(c, deps, access, view, result.Album)))
}

var createAlbumRoute = serverutil.ApiRoute(
	"POST", "/albums", createAlbum,
)
