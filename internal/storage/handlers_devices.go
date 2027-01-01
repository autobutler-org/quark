package storage

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"time"
)

// ErrMultiInstanceStorageHardware is returned when USB mount/unmount or
// hardware drive role changes are requested in multi-instance mode (#2969).
var ErrMultiInstanceStorageHardware = errors.New("hardware storage management is unavailable in multi-instance mode; only the configured shared files root is exposed")

// ErrSharedHostStorageHardware is returned for the same requests on a shared
// host (#5458).
var ErrSharedHostStorageHardware = errors.New("this Quark shares its machine with other services and does not manage its drives")

// hardwareStatus is whether this Quark manages drives, in the shape of
// GET /admin/restart.
type hardwareStatus struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: multi_instance or shared_host.
	Reason string `json:"reason,omitempty"`
}

// hardwareUnavailable is why this Quark manages no drives, as the code the
// device list reports and the error a change is refused with. Both are zero
// when it does.
func (d Deps) hardwareUnavailable() (string, error) {
	switch {
	case d.MultiInstance:
		return "multi_instance", ErrMultiInstanceStorageHardware
	case d.SharedHost:
		return "shared_host", ErrSharedHostStorageHardware
	default:
		return "", nil
	}
}

func (r *router) listDeviceStatuses(c *gin.Context) *serverutil.Response {
	result, err := deviceutil.ListStatuses(deviceutil.ListStatusesParams{
		Ctx:      c.Request.Context(),
		Storage:  r.deps.Storage,
		Database: r.deps.Database,
		Registry: r.deps.VFSRegistry,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	reason, _ := r.deps.hardwareUnavailable()
	if reason == "" {
		for _, status := range result.Statuses {
			if status.UsbInfo != nil && status.IsEnabled {
				status.CameraCard = camera.IsCameraCard(c.Request.Context(), r.deps.VFSRegistry, status.UsbInfo.GetSerial())
			}
		}
	}

	return serverutil.Ok().WithData(gin.H{
		"devices":       result.Statuses,
		"count":         len(result.Statuses),
		"multiInstance": r.deps.MultiInstance,
		"hardware":      hardwareStatus{Available: reason == "", Reason: reason},
	})
}

func (r *adminRouter) enableUsbStorageDevice(c *gin.Context) *serverutil.Response {
	if _, err := r.deps.hardwareUnavailable(); err != nil {
		return serverutil.Conflict(err)
	}
	serial := c.Param("serial")
	if serial == "" {
		return serverutil.BadRequest(errors.New("`serial` path parameter is required"))
	}

	result, err := deviceutil.Enable(deviceutil.EnableParams{
		Ctx:     c.Request.Context(),
		Storage: r.deps.Storage,
		Serial:  serial,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"message":    "USB storage device mounted successfully",
		"mount_path": result.MountPath,
		"data_dir":   result.FilesDir,
	})
}

func (r *adminRouter) disableUsbStorageDevice(c *gin.Context) *serverutil.Response {
	if _, err := r.deps.hardwareUnavailable(); err != nil {
		return serverutil.Conflict(err)
	}
	serial := c.Param("serial")
	if serial == "" {
		return serverutil.BadRequest(errors.New("`serial` path parameter is required"))
	}

	if _, err := deviceutil.Disable(deviceutil.DisableParams{
		Ctx:     c.Request.Context(),
		Storage: r.deps.Storage,
		Serial:  serial,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"message": "USB storage device unmounted successfully",
	})
}

func (r *adminRouter) renameDevice(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	serial := c.Query("serial")

	var req struct {
		Name string `json:"name" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := deviceutil.Rename(deviceutil.RenameParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Serial:  serial,
		Name:    req.Name,
	})
	switch {
	case errors.Is(err, deviceutil.ErrInvalidDeviceName):
		// The endpoint has never said which rule the name broke; keep it that way.
		return serverutil.BadRequest(nil)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(gin.H{"serial": serial, "name": result.Name})
}

func (r *adminRouter) setDeviceRole(c *gin.Context) *serverutil.Response {
	if _, err := r.deps.hardwareUnavailable(); err != nil {
		return serverutil.Conflict(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req struct {
		Serial            string `json:"serial"`
		Role              string `json:"role" binding:"required"`
		Username          string `json:"username" binding:"required"`
		Password          string `json:"password" binding:"required"`
		AcknowledgeHealth bool   `json:"acknowledgeHealth"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	sessionUser, sessionKnown := ctxutil.Get[string](c, "username")

	result, err := deviceutil.SetRole(deviceutil.SetRoleParams{
		Ctx:               c.Request.Context(),
		Queries:           r.deps.Database.Queries,
		Storage:           r.deps.Storage,
		Serial:            req.Serial,
		Role:              req.Role,
		Username:          req.Username,
		Password:          req.Password,
		SessionUsername:   sessionUser,
		SessionKnown:      sessionKnown,
		AcknowledgeHealth: req.AcknowledgeHealth,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"serial": result.Serial,
		"role":   result.Role,
	})
}

// ProtectionStatus is the body of GET /storage/protection.
type ProtectionStatus struct {
	// Level is the weakest data drive's: unprotected, basic, or protected.
	Level string `json:"level" enum:"unprotected,basic,protected"`
	// Sentence is one plain sentence describing the whole Quark from its weakest data drive.
	Sentence string `json:"sentence"`
	// NextStep is assign-backup-role, start-backup, or keep-one-elsewhere.
	NextStep string `json:"nextStep" enum:"assign-backup-role,start-backup,keep-one-elsewhere"`
	// Copies is how many copies of the weakest data drive count.
	Copies int `json:"copies"`
	// LastCheckedAt is the oldest last check of the backup drives holding
	// those copies, all of which passed. Null when there are none, or one of
	// them was never checked.
	LastCheckedAt *time.Time `json:"lastCheckedAt"`
	// DataDrives lists every connected drive that is not a backup drive, built-in storage first.
	DataDrives []ProtectionDataDrive `json:"dataDrives"`
	// BackupDrives lists every snapshot-backup drive, connected or not.
	BackupDrives []ProtectionBackupDrive `json:"backupDrives"`
	// BackupKeyConfirmed is whether an admin has confirmed writing down the
	// current Backup Key (#6086).
	BackupKeyConfirmed bool `json:"backupKeyConfirmed"`
	// BackupKeyNeedsConfirmation is true while at least one backup drive
	// holds a complete run and the current Backup Key is not yet confirmed
	// (#6086).
	BackupKeyNeedsConfirmation bool `json:"backupKeyNeedsConfirmation"`
}

// ProtectionDataDrive is one drive holding files, and the copies of it.
type ProtectionDataDrive struct {
	// Serial is empty for built-in storage.
	Serial string `json:"serial"`
	Name   string `json:"name"`
	// Level is unprotected (no counting copy), basic (one), or protected (two or more).
	Level string `json:"level" enum:"unprotected,basic,protected"`
	// Copies is one per backup drive with a copy of this drive, newest first.
	Copies []ProtectionCopy `json:"copies"`
}

// ProtectionCopy is one backup drive's copy of a data drive.
type ProtectionCopy struct {
	BackupSerial string    `json:"backupSerial"`
	BackupName   string    `json:"backupName"`
	CopiedAt     time.Time `json:"copiedAt"`
	// Counts is whether this copy protects the drive.
	Counts bool `json:"counts"`
	// Reason is why Counts is false, in one plain sentence. Empty when Counts is true.
	Reason string `json:"reason"`
}

// ProtectionBackupDrive is one snapshot-backup drive and what it holds.
type ProtectionBackupDrive struct {
	Serial string `json:"serial"`
	Name   string `json:"name"`
	// State is retired, receiving, away, no-copies, current, or behind; the first that applies.
	State string `json:"state" enum:"no-copies,receiving,current,behind,away,retired"`
	// Holds is one per current data drive this drive has a copy of, newest first.
	Holds []ProtectionHeldCopy `json:"holds"`
	// NewestCopy is the newest of Holds. Null when Holds is empty.
	NewestCopy *time.Time `json:"newestCopy"`
	// LastCheck is the Quark's last check of the drive. Null when it was
	// never checked.
	LastCheck *LastCheck `json:"lastCheck"`
}

// ProtectionHeldCopy is one data drive a backup drive holds a copy of.
type ProtectionHeldCopy struct {
	Serial   string    `json:"serial"`
	Name     string    `json:"name"`
	CopiedAt time.Time `json:"copiedAt"`
}

func (r *router) getProtectionStatus(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if r.deps.Storage == nil {
		return serverutil.InternalServerError(nil)
	}

	result, err := r.protectionStatus(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	resp := protectionResponse(result)
	confirmed, err := backup.IsBackupKeyConfirmed(c.Request.Context(), r.deps.Database.Queries, r.dataDir())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	needsConfirm, err := backup.NeedsBackupKeyConfirmation(c.Request.Context(), r.deps.Database.Queries, r.dataDir())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	resp.BackupKeyConfirmed = confirmed
	resp.BackupKeyNeedsConfirmation = needsConfirm
	return serverutil.Ok().WithData(resp)
}
