package files

import (
	"context"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type appGrantError struct {
	resp *serverutil.Response
}

func (e *appGrantError) Error() string {
	if e.resp != nil && e.resp.Error != nil {
		return e.resp.Error.Error()
	}
	return authutil.ErrAppNotGranted.Error()
}

type serialPath struct {
	serial string
	path   string
}

func hasAnyApp(callerApps, allowed []string) bool {
	return slices.ContainsFunc(allowed, func(app string) bool {
		return slices.Contains(callerApps, app)
	})
}

func isSlideMediaPath(ctx context.Context, registry vfs.Registry, serial, relPath string) bool {
	clean := strings.TrimPrefix(path.Clean("/"+relPath), "/")
	if clean == "" || registry == nil {
		return false
	}
	fsys, err := FilesVFS(registry, serial)
	if err != nil {
		return false
	}
	// Appending "_" makes path.Dir equal clean so photos.IsDocumentMedia checks
	// clean itself as well as every ancestor for a MarkDocumentMedia marker.
	if photos.IsDocumentMedia(ctx, fsys, path.Join(clean, "_")) {
		return true
	}
	const mediaSuffix = "_media"
	for dir := clean; dir != "." && dir != "/"; dir = path.Dir(dir) {
		base := path.Base(dir)
		if len(base) <= len(mediaSuffix) || !strings.EqualFold(base[len(base)-len(mediaSuffix):], mediaSuffix) {
			continue
		}
		stem := base[:len(base)-len(mediaSuffix)]
		if fi, err := fsys.Stat(ctx, path.Join(path.Dir(dir), stem+".qslide")); err == nil && !fi.IsDir {
			return true
		}
	}
	return false
}

func canAccessSlideMediaDir(ctx context.Context, registry vfs.Registry, callerApps []string, serial, dir string) bool {
	return slices.Contains(callerApps, authutil.AppSlides) && isSlideMediaPath(ctx, registry, serial, dir)
}

func canReadFilePath(ctx context.Context, registry vfs.Registry, callerApps []string, serial, filePath string) bool {
	return hasAnyApp(callerApps, apiutil.FileReadApps(filePath)) || canAccessSlideMediaDir(ctx, registry, callerApps, serial, filePath)
}

func canWriteFilePath(ctx context.Context, registry vfs.Registry, callerApps []string, serial, filePath string) bool {
	return hasAnyApp(callerApps, apiutil.FileWriteApps(filePath)) || canAccessSlideMediaDir(ctx, registry, callerApps, serial, filePath)
}

func (r *router) requireReadFileApp(c *gin.Context, serial, filePath string) ([]string, bool, *serverutil.Response) {
	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil || unrestricted {
		return callerApps, unrestricted, resp
	}
	if !canReadFilePath(c.Request.Context(), r.deps.VFSRegistry, callerApps, serial, filePath) {
		return nil, false, serverutil.Forbidden(authutil.ErrAppNotGranted)
	}
	return callerApps, false, nil
}

func (r *router) requireWriteFileApps(c *gin.Context, targets ...serialPath) *serverutil.Response {
	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil || unrestricted {
		return resp
	}
	ctx := c.Request.Context()
	for _, target := range targets {
		if !canWriteFilePath(ctx, r.deps.VFSRegistry, callerApps, target.serial, target.path) {
			return serverutil.Forbidden(authutil.ErrAppNotGranted)
		}
	}
	return nil
}

func requireExportApp(c *gin.Context, database *db.DatabaseSqlc, filePath string, expectedType storageutil.FileType, app string) *serverutil.Response {
	if storageutil.DetermineFileTypeFromPath(filePath) == expectedType {
		return apiutil.RequireApp(c, database, authutil.AppFiles, app)
	}
	return apiutil.RequireApp(c, database, authutil.AppFiles)
}
