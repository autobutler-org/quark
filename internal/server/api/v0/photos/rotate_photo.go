package v0_photos

import (
	"context"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// rotatePhoto godoc
// @Summary Save the rotation for a photo
// @Description Persists the viewer rotation (0/1/2/3 × 90° CW) for a photo server-side. Needs write access on the photo.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body rotatePhotoRequest true "Rotation request"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/rotate [post]
func (r *router) rotatePhoto(c *gin.Context) *serverutil.Response {
	var req rotatePhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	// Rotation describes the file, so everyone who can see it sees it turned,
	// and only someone who can change the file may turn it (#1904).
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, req.Serial, req.RelPath, accessutil.Write, v0.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	if err := photoutil.SaveRotation(photoutil.SaveRotationParams{
		Ctx:              context.Background(),
		Queries:          r.deps.Database.Queries,
		Serial:           req.Serial,
		RelPath:          req.RelPath,
		RotationQuarters: req.RotationQuarters,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok()
}
