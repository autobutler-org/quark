package v0_files

import (
	"errors"
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteFiles(c *gin.Context) *serverutil.Response {
	filePaths := c.QueryArray("filePaths")
	if len(filePaths) == 0 {
		return serverutil.BadRequest(errors.New("filePaths query parameter is required and must contain at least one file path"))
	}
	params := fileutil.DeleteFilesParams{
		RootDir:   c.Query("rootDir"),
		FilePaths: filePaths,
		Serial:    c.Query("serial"),
	}
	// A batch that could never succeed is refused before any path is checked.
	if err := fileutil.ValidateDeleteFiles(params); err != nil {
		return serverutil.ErrorResponse(err)
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Every path is checked before any is trashed, so a batch the caller may
	// only partly change changes nothing.
	for _, p := range filePaths {
		if refused := refuseHomeRoot(access, params.Serial, path.Join(params.RootDir, p)); refused != nil {
			return refused
		}
		if resp := v0.CheckAccess(access, params.Serial, path.Join(params.RootDir, p), accessutil.Write, v0.ErrFileNotFound); resp != nil {
			return resp
		}
	}

	params.Registry = r.deps.VFSRegistry
	params.EventBus = r.deps.EventBus
	params.Database = r.deps.Database
	params.TrashedBy = access.Principal().UserID
	if _, err := fileutil.DeleteFiles(params); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
