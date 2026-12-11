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
