package v0_photos

import (
	"errors"
	"fmt"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) reportBackupLibrary(c *gin.Context) *serverutil.Response {
	var req reportBackupLibraryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var library *photoutil.BackupLibrary
	if req.Library != nil {
		library = &photoutil.BackupLibrary{Count: req.Library.Count, NewestAt: req.Library.NewestAt}
	}
	_, err := photoutil.ReportBackupLibrary(photoutil.ReportBackupLibraryParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Device: photoutil.BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Library: library,
		Now:     time.Now(),
	})
	if errors.Is(err, photoutil.ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}
