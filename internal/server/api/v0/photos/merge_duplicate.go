package v0_photos

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) mergeDuplicate(c *gin.Context) *serverutil.Response {
	var req mergeDuplicateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Keep.DeviceSerial, req.Keep.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}
	if resp := v0.CheckAccess(access, req.Delete.DeviceSerial, req.Delete.RelPath, accessutil.Write, v0.ErrPhotoNotFound); resp != nil {
		return resp
	}

	_, err := fileutil.MergeDuplicate(fileutil.MergeDuplicateParams{
		Ctx:          c.Request.Context(),
		Registry:     r.deps.VFSRegistry,
		EventBus:     r.deps.EventBus,
		Database:     r.deps.Database,
		KeepSerial:   req.Keep.DeviceSerial,
		KeepPath:     req.Keep.RelPath,
		DeleteSerial: req.Delete.DeviceSerial,
		DeletePath:   req.Delete.RelPath,
		TrashedBy:    access.Principal().UserID,
		ReadableBy: accessutil.AccountReads(accessutil.AccountReadsParams{
			Ctx:      c.Request.Context(),
			Database: r.deps.Database,
			Storage:  r.deps.Storage,
		}),
	})
	var invalid *fileutil.InvalidRequestError
	var notFound *fileutil.NotFoundError
	switch {
	case err == nil:
		return serverutil.Ok()
	case errors.As(err, &invalid):
		return serverutil.BadRequest(err)
	case errors.As(err, &notFound):
		return serverutil.NotFound(err)
	default:
		return serverutil.InternalServerError(err)
	}
}
