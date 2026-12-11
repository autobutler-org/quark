package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) searchFiles(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	result, err := fileutil.SearchFiles(fileutil.SearchFilesParams{
		Ctx:        c.Request.Context(),
		Index:      r.deps.FileIndex,
		Registry:   r.deps.VFSRegistry,
		Query:      c.Query("query"),
		Serials:    c.QueryArray("serial"),
		Access:     access,
		Visibility: view,
	})
	if err != nil {
		if errors.Is(err, fileutil.ErrNoFilesNamespace) {
			// A registry without the namespace is a misconfigured server, not
			// something to describe to the client.
			return serverutil.InternalServerError(nil)
		}
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}
