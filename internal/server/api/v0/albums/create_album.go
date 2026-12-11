package v0_albums

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createAlbum(c *gin.Context) *serverutil.Response {
	var req createAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil || (strings.TrimSpace(req.Name) == "" && req.Preset == "") {
		return serverutil.BadRequest(errors.New("name is required"))
	}

	userID := v0.OptionalCallerID(c)
	var parentID sql.NullInt64
	if req.ParentID != nil {
		parent, err := r.deps.Database.Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: *req.ParentID, UserID: userID})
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
			Queries:  r.deps.Database.Queries,
			UserID:   userID,
			Name:     req.Name,
			ParentID: parentID,
		})
		if err != nil {
			return albumWriteError(err)
		}
		return serverutil.Ok().WithStatusCode(201).WithData(toAlbumJSON(result.Album, 0))
	}

	params := collectionutil.CreateParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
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
		return albumWriteError(err)
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	status := 201
	if result.Existed {
		status = 200
	}
	return serverutil.Ok().WithStatusCode(status).WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}
