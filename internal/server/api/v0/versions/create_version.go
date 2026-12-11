package v0_versions

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createVersion(c *gin.Context) *serverutil.Response {
	var req createVersionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	fsys, refused := r.prepare(c, req.Path, accessutil.Write)
	if refused != nil {
		return refused
	}
	kind := fileversionutil.Kind(req.Kind)
	if kind == "" {
		kind = fileversionutil.KindNamed
	}
	res, err := r.deps.FileVersions.Snapshot(fileversionutil.SnapshotParams{
		Ctx:      c.Request.Context(),
		FS:       fsys,
		Path:     req.Path,
		Kind:     kind,
		Label:    req.Label,
		AuthorID: v0.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(SnapshotJSON{Version: res.Version, Created: res.Created})
}
