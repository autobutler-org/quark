package v0_files

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setModifiedTime(c *gin.Context) *serverutil.Response {
	var req setModifiedTimeRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, req.Serial, req.FilePath, accessutil.Write, v0.ErrFileNotFound); resp != nil {
		return resp
	}

	result, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		EventBus:   r.deps.EventBus,
		Serial:     req.Serial,
		FilePath:   req.FilePath,
		ModifiedAt: req.ModifiedAt,
	})
	if errors.Is(err, fileutil.ErrModifiedTimeUnsupported) {
		return serverutil.NewResponse().WithStatusCode(http.StatusNotImplemented).WithError(err)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(ModifiedTimeJSON{
		Name:       result.Info.Name,
		ModifiedAt: result.Info.ModTime,
	})
}
