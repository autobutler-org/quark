package v0_photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// knownHashes godoc
// @Summary Report which photo content hashes the account can already read
// @Description Takes up to 1000 SHA-256 content hashes, each 64 lowercase hex characters, and returns the ones stored for a photo the signed-in account can read, each once and in the order asked. A client backing up photos asks before uploading, so it can skip the ones the Quark holds. Only photos hashed so far are matched: a hash left out means "not known yet", not "not on the Quark". A photo in the trash, one no longer on disk, or one the account cannot read never makes a hash known.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body knownHashesRequest true "The hashes to ask about"
// @Success 200 {object} knownHashesResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/known-hashes [post]
func knownHashes(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req knownHashesRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		Hashes:  req.Hashes,
		Access:  access,
		Exists:  photoutil.ExistsIn(c.Request.Context(), deps.VFSRegistry()),
	})
	if errors.Is(err, photoutil.ErrInvalidHashes) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().
		WithContentType("application/json").
		WithData(knownHashesResponse{Known: result.Known})
}

var knownHashesRoute = serverutil.ApiRoute("POST", "/photos/known-hashes", knownHashes)
