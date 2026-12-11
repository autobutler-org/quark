package v0_storage

import (
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// ProtectionStatus is the body of GET /storage/protection.
type ProtectionStatus struct {
	// Level is the weakest data drive's: unprotected, basic, or protected.
	Level string `json:"level" enum:"unprotected,basic,protected"`
	// Sentence is one plain sentence describing the whole Quark from its weakest data drive.
	Sentence string `json:"sentence"`
	// NextStep is assign-backup-role, start-backup, or keep-one-elsewhere.
	NextStep string `json:"nextStep" enum:"assign-backup-role,start-backup,keep-one-elsewhere"`
	// DataDrives lists every connected drive that is not a backup drive, built-in storage first.
	DataDrives []ProtectionDataDrive `json:"dataDrives"`
	// BackupDrives lists every snapshot-backup drive, connected or not.
	BackupDrives []ProtectionBackupDrive `json:"backupDrives"`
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
}

// ProtectionHeldCopy is one data drive a backup drive holds a copy of.
type ProtectionHeldCopy struct {
	Serial   string    `json:"serial"`
	Name     string    `json:"name"`
	CopiedAt time.Time `json:"copiedAt"`
}

func (r *router) getProtectionStatus(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if r.deps.Storage == nil {
		return serverutil.InternalServerError(nil)
	}

	result, err := r.protectionStatus(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(protectionResponse(result))
}
