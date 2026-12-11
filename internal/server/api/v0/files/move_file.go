package v0_files

import (
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) moveFile(c *gin.Context) *serverutil.Response {
	var req moveFileRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Moving things into a home or group folder is fine; moving the folder
	// itself is not.
	if refused := refuseHomeRoot(access, req.OldDeviceSerial, req.OldFilePath); refused != nil {
		return refused
	}
	for _, target := range []struct{ serial, path string }{
		{req.OldDeviceSerial, req.OldFilePath},
		{req.NewDeviceSerial, path.Dir(req.NewFilePath)},
	} {
		if resp := v0.CheckAccess(access, target.serial, target.path, accessutil.Write, v0.ErrFileNotFound); resp != nil {
			return resp
		}
	}

	if _, err := fileutil.MoveFile(fileutil.MoveFileParams{
		Ctx:             c.Request.Context(),
		Registry:        r.deps.VFSRegistry,
		EventBus:        r.deps.EventBus,
		Database:        r.deps.Database,
		OldFilePath:     req.OldFilePath,
		NewFilePath:     req.NewFilePath,
		OldDeviceSerial: req.OldDeviceSerial,
		NewDeviceSerial: req.NewDeviceSerial,
		// A move that lands on an editor document snapshots it first (#2992).
		BeforeOverwrite: r.beforeSave(c, req.NewDeviceSerial),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
