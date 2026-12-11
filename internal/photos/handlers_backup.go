package photos

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"time"
)

func (r *router) knownHashes(c *gin.Context) *serverutil.Response {
	var req knownHashesRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := KnownHashes(KnownHashesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Hashes:  req.Hashes,
		Access:  access,
		Exists:  ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
	})
	if errors.Is(err, ErrInvalidHashes) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(knownHashesResponse{Known: result})
}

func (r *router) listBackupDevices(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListBackupDevices(ListBackupDevicesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	devices := make([]backupDevice, 0, len(result))
	for _, d := range result {
		device := backupDevice{
			ID:            d.ClientID,
			Platform:      d.Platform,
			PhotoCount:    d.PhotoCount,
			LastUploadAt:  d.LastUploadAt,
			NewestTakenAt: d.NewestTakenAt,
		}
		if d.Library != nil {
			device.Library = &backupLibrary{
				Count:     d.Library.Count,
				NewestAt:  d.Library.NewestAt,
				CheckedAt: &d.Library.CheckedAt,
			}
		}
		devices = append(devices, device)
	}
	return serverutil.Ok().WithData(listBackupDevicesResponse{Devices: devices})
}

func (r *router) forgetBackupDevice(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ForgetBackupDevice(ForgetBackupDeviceParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   access.Principal().UserID,
		ClientID: c.Param("id"),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result {
		return serverutil.NotFound(errors.New("no such backup device"))
	}
	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) recordBackupUploads(c *gin.Context) *serverutil.Response {
	var req recordBackupUploadsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := RecordBackupUploads(RecordBackupUploadsParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Device: BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Serial:   req.Serial,
		RelPaths: req.RelPaths,
		Access:   access,
		Exists:   ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
		Now:      time.Now(),
	})
	if errors.Is(err, ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(recordBackupUploadsResponse{Recorded: result})
}

func (r *router) reportBackupLibrary(c *gin.Context) *serverutil.Response {
	var req reportBackupLibraryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var library *BackupLibrary
	if req.Library != nil {
		library = &BackupLibrary{Count: req.Library.Count, NewestAt: req.Library.NewestAt}
	}
	err := ReportBackupLibrary(ReportBackupLibraryParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Device: BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Library: library,
		Now:     time.Now(),
	})
	if errors.Is(err, ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}
