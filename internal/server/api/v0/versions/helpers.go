package v0_versions

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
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
