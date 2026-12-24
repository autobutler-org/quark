package photos

import (
	"errors"
	"fmt"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func bindBoundedJSON(c *gin.Context, maxBytes int64, dst any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBytes)
	if err := c.ShouldBindJSON(dst); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			return serverutil.NewResponse().
				WithStatusCode(http.StatusRequestEntityTooLarge).
				WithError(errBodyTooLarge)
		}
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	return nil
}

func (r *router) knownHashes(c *gin.Context) *serverutil.Response {
	var req knownHashesRequest
	if resp := bindBoundedJSON(c, MaxKnownHashesBodyBytes, &req); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := CheckBackupHashes(CheckBackupHashesParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Hashes:     req.Hashes,
		Access:     access,
		Stat:       StatIn(c.Request.Context(), r.deps.VFSRegistry),
		PhotoIndex: r.deps.PhotoIndex,
	})
	if errors.Is(err, ErrInvalidHashes) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(knownHashesResponse(result))
}

func (r *router) listBackupDevices(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListBackupDevices(ListBackupDevicesParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   access.Principal().UserID,
		Registry: r.deps.VFSRegistry,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	epoch, err := ReadPhotoHashEpoch(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	offlineSeen := map[string]bool{}
	offlineDrives := []string{}
	devices := make([]backupDevice, 0, len(result))
	for _, d := range result {
		if d.TargetSerial != "" && !d.TargetDriveOnline && !offlineSeen[d.TargetSerial] {
			offlineSeen[d.TargetSerial] = true
			offlineDrives = append(offlineDrives, d.TargetSerial)
		}
		device := backupDevice{
			ID:                 d.ClientID,
			Label:              d.Label,
			Platform:           d.Platform,
			BackupEnabled:      d.BackupEnabled,
			TargetSerial:       d.TargetSerial,
			TargetDriveOnline:  d.TargetDriveOnline,
			PhotoCount:         d.PhotoCount,
			DeletedSinceReport: d.DeletedSinceReport,
			LastUploadAt:       d.LastUploadAt,
			LastFinishedAt:     d.LastFinishedAt,
			NewestTakenAt:      d.NewestTakenAt,
		}
		if d.Library != nil {
			device.Library = &backupLibrary{
				Access:              d.Library.Access,
				Count:               d.Library.Count,
				SafeCount:           d.Library.SafeCount,
				PendingCount:        d.Library.PendingCount,
				FailedCount:         d.Library.FailedCount,
				WaitingICloudCount:  d.Library.WaitingICloudCount,
				RemovedOnQuarkCount: d.Library.RemovedOnQuarkCount,
				NewestAt:            d.Library.NewestAt,
				NewestSafeAt:        d.Library.NewestSafeAt,
				CheckedAt:           &d.Library.CheckedAt,
			}
		}
		devices = append(devices, device)
	}
	return serverutil.Ok().WithData(listBackupDevicesResponse{
		Library: &BackupLibrarySummary{
			IndexComplete: PhotoIndexComplete(r.deps.PhotoIndex),
			HashEpoch:     epoch,
			OfflineDrives: offlineDrives,
		},
		Devices: devices,
	})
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
	if resp := bindBoundedJSON(c, MaxBackupUploadsBodyBytes, &req); resp != nil {
		return resp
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
	if resp := bindBoundedJSON(c, MaxBackupDeviceBodyBytes, &req); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var library *BackupLibrary
	if req.Library != nil {
		library = &BackupLibrary{
			Access:              req.Library.Access,
			Count:               req.Library.Count,
			SafeCount:           req.Library.SafeCount,
			PendingCount:        req.Library.PendingCount,
			FailedCount:         req.Library.FailedCount,
			WaitingICloudCount:  req.Library.WaitingICloudCount,
			RemovedOnQuarkCount: req.Library.RemovedOnQuarkCount,
			NewestAt:            req.Library.NewestAt,
			NewestSafeAt:        req.Library.NewestSafeAt,
		}
	}
	err := ReportBackupLibrary(ReportBackupLibraryParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Device: BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Label:          req.Label,
		BackupEnabled:  req.BackupEnabled,
		TargetSerial:   req.TargetSerial,
		LastFinishedAt: req.LastFinishedAt,
		Library:        library,
		Now:            time.Now(),
	})
	if errors.Is(err, ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}
