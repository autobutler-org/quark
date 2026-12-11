package v0_versions

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// errNoFilesNamespace reports a server with no files namespace to keep
// versions in.
var errNoFilesNamespace = errors.New("version history is unavailable")

// prepare resolves what every versions handler needs: the files namespace and
// the caller's access to the file at p at level. A non-nil response is the
// answer to send instead.
func (r *router) prepare(c *gin.Context, p string, level accessutil.Level) (vfs.VFS, *serverutil.Response) {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return nil, resp
	}
	// Versions live on the internal device only, so there is no serial.
	if resp := v0.CheckAccess(access, "", p, level, v0.ErrFileNotFound); resp != nil {
		return nil, resp
	}
	fsys, err := fileutil.FilesVFS(r.deps.VFSRegistry, "")
	if err != nil {
		return nil, serverutil.InternalServerError(errNoFilesNamespace)
	}
	return fsys, nil
}

// versionError maps what fileversionutil reports onto status codes.
func versionError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, fileversionutil.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, fileversionutil.ErrTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, fileversionutil.ErrInvalidPath),
		errors.Is(err, fileversionutil.ErrInvalidID),
		errors.Is(err, fileversionutil.ErrInvalidLabel),
		errors.Is(err, fileversionutil.ErrInvalidKind),
		errors.Is(err, fileversionutil.ErrNotAFile),
		errors.Is(err, fileversionutil.ErrNotNamed):
		return serverutil.BadRequest(err)
	default:
		return serverutil.InternalServerError(err)
	}
}
