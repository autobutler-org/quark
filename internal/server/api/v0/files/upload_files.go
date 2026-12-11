package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	"github.com/gin-gonic/gin"
)

func (r *router) uploadFiles(c *gin.Context) *serverutil.Response {
	return r.uploadFilesNested(c, "")
}

func (r *router) uploadFilesNested(c *gin.Context, rootDir string) *serverutil.Response {
	serial := c.Query("serial")
	overwrite := c.Query("overwrite") == "true"
	keepBoth := c.Query("keepBoth") == "true"
	if overwrite && keepBoth {
		return serverutil.BadRequest(errBothConflictChoices)
	}
	// Checked before a byte of the body is read.
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, serial, rootDir, accessutil.Write, v0.ErrFileNotFound); resp != nil {
		return resp
	}
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return serverutil.BadRequest(err)
	}
	// Every device's files are a namespace of their own; a serial with none is
	// not a device to upload to (#2643).
	fsys, err := fileutil.FilesVFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.NotFound(errNoDevice)
	}
	written, err := uploadutil.WriteMultipartVFS(uploadutil.WriteMultipartParams{
		Ctx:       c.Request.Context(),
		FS:        fsys,
		Reader:    reader,
		RootDir:   rootDir,
		Overwrite: overwrite,
		KeepBoth:  keepBoth,
		Sidecar:   uploadutil.Sidecars{Database: r.deps.Database, FS: fsys, Serial: serial}.Attach,
		// An editor's save snapshots what it replaces (#1173).
		BeforeOverwrite: r.beforeSave(c, serial),
	})
	// Files that landed before a failure are the caller's too, and the
	// clients have to hear about them however the request ended.
	r.grantOwners(c, access, serial, written.Written)
	r.publishUpload(serial, rootDir, written.Written)
	if err == nil {
		return serverutil.Ok().WithData(uploadedPaths(written.Written))
	}
	var failed *serverutil.Response
	switch {
	case errors.Is(err, uploadutil.ErrNoFiles), errors.Is(err, uploadutil.ErrInvalidBody):
		failed = serverutil.BadRequest(err)
	case nameTaken(err):
		failed = serverutil.Conflict(err)
	case errors.Is(err, vfs.ErrNotFound):
		// The device went away mid-upload.
		failed = serverutil.NotFound(err)
	default:
		failed = serverutil.InternalServerError(err)
	}
	return uploadFailed(failed, written.Written)
}
