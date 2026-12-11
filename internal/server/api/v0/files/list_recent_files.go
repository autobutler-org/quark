package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listRecentFiles godoc
// @Summary List recently uploaded files
// @Description Returns files sorted by modification time (newest first) across all managed devices.
// @Tags files
// @Produce json
// @Param limit query int false "Maximum number of files to return (default 20, max 200)"
// @Param serial query []string false "Filter by device serial(s)"
// @Success 200 {array} FileNodeJSON
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/recent [get]
func (r *router) listRecentFiles(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	result, err := fileutil.ListRecent(fileutil.ListRecentParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Serials:    c.QueryArray("serial"),
		Access:     access,
		Visibility: view,
		Limit:      fileutil.ParseRecentLimit(c.Query("limit")),
		Index:      r.deps.FileIndex,
	})
	if err != nil {
		return fileError(err)
	}
	return serverutil.Ok().WithData(result.Files)
}
