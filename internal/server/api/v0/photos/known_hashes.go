package v0_photos

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) knownHashes(c *gin.Context) *serverutil.Response {
	var req knownHashesRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Hashes:  req.Hashes,
		Access:  access,
		Exists:  photoutil.ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
	})
	if errors.Is(err, photoutil.ErrInvalidHashes) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(knownHashesResponse{Known: result.Known})
}
