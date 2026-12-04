package v0_files

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// searchFiles godoc
// @Summary Searches for files
// @Schemes http https
// @Description searches for a file across all managed devices for the given search term. If deviceSerial is empty, search across all devices. Otherwise, only for the specified device. Returns at most 500 files, only ones the caller can read; an empty search term returns an empty list
// @Tags files
// @Produce json
// @Success 200 {array} FileNodeJSON
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Param query query string false "Search term to find; empty finds nothing"
// @Param serial query string false "Device serial number to filter by"
// @Security BearerAuth
// @Router /files/search [get]
func searchFiles(c *gin.Context) *serverutil.Response {
	deps, access, resp := loadCaller(c)
	if resp != nil {
		return resp
	}
	view, resp := loadView(c, deps)
	if resp != nil {
		return resp
	}

	result, err := fileutil.SearchFiles(fileutil.SearchFilesParams{
		Ctx:        c.Request.Context(),
		Index:      deps.FileIndex(),
		Registry:   deps.VFSRegistry(),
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
		return fileError(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

var searchFilesRoute = serverutil.ApiRoute(
	"GET", "/files/search", func(c *gin.Context) *serverutil.Response {
		return searchFiles(c)
	},
)
