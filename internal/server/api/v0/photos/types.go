package v0_photos

// cspell:ignore photoexportutil

import (
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

type router struct{}

func (r *router) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		listPhotosRoute,
		getMetadataRoute,
		getMotionVideoRoute,
		rotatePhotoRoute,
		copyPhotoRoute,
		savePhotoEditRoute,
		exportPhotosRoute,
		downloadPhotoExportRoute,
		revertPhotoEditRoute,
		exportClipRoute,
		listDuplicatesRoute,
		knownHashesRoute,
		listBackupDevicesRoute,
		reportBackupLibraryRoute,
		recordBackupUploadsRoute,
		forgetBackupDeviceRoute,
	}
}

// adminRouter holds the photo library index routes.
type adminRouter struct{}

func (r *adminRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		getIndexStatusRoute,
		pauseIndexRoute,
		resumeIndexRoute,
	}
}

type copyPhotoRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
}

type copyPhotoResponse struct {
	RelPath string `json:"relPath"`
}

// editMode is how a finished edit is saved.
type editMode string

const (
	// editModeReplace saves the edit over the photo and keeps the original.
	editModeReplace editMode = "replace"
	// editModeCopy saves the edit as a new photo.
	editModeCopy editMode = "copy"
)

type savePhotoEditResponse struct {
	// RelPath is the file that holds the edit: the photo itself after a save
	// over it, or the new copy.
	RelPath string `json:"relPath"`
}

type revertPhotoEditRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
}

type exportClipRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// DestDir is the folder on the same device the clip is copied into; empty
	// or "/" is the top of the device.
	DestDir string `json:"destDir"`
}

type exportClipResponse struct {
	RelPath string `json:"relPath"`
}

type rotatePhotoRequest struct {
	RelPath          string `json:"relPath"          binding:"required"`
	Serial           string `json:"serial"`
	RotationQuarters int64  `json:"rotationQuarters"` // 0–3; 0 deletes the record
}

type knownHashesRequest struct {
	// Hashes are SHA-256 content hashes in lowercase hex, at most 1000.
	Hashes []string `json:"hashes" binding:"required"`
}

type knownHashesResponse struct {
	// Known is the subset of the hashes asked about that the account can read.
	Known []string `json:"known"`
}

type backupLibrary struct {
	// Count is how many photos the device's library holds.
	Count int64 `json:"count"`
	// NewestAt is when the newest of them was made; absent for an empty library.
	NewestAt *time.Time `json:"newestAt,omitempty"`
	// CheckedAt is when the device said so, by the Quark's clock. Ignored in a request.
	CheckedAt *time.Time `json:"checkedAt,omitempty"`
}

type backupDevice struct {
	// ID is the id the app made up and keeps on the device.
	ID string `json:"id"`
	// Platform is android, ios, linux, macos, web or windows.
	Platform string `json:"platform"`
	// PhotoCount is how many photos the device copied that are still on the Quark.
	PhotoCount int64 `json:"photoCount"`
	// LastUploadAt is when the device last copied a photo; absent until it has.
	LastUploadAt *time.Time `json:"lastUploadAt,omitempty"`
	// NewestTakenAt is the latest capture date among the copied photos, as the
	// photo's own data spells it, with no time zone; absent while none is read.
	NewestTakenAt *time.Time `json:"newestTakenAt,omitempty"`
	// Library is what the device last said its photo library held; absent
	// for a device that cannot read it.
	Library *backupLibrary `json:"library,omitempty"`
}

type listBackupDevicesResponse struct {
	Devices []backupDevice `json:"devices"`
}

type reportBackupLibraryRequest struct {
	Platform string `json:"platform" binding:"required"`
	// Library is absent or null when the device cannot read its photo library.
	Library *backupLibrary `json:"library"`
}

type recordBackupUploadsRequest struct {
	Platform string `json:"platform" binding:"required"`
	// Serial is the storage device the photos landed on, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPaths are where the photos landed, at most 1000.
	RelPaths []string `json:"relPaths" binding:"required"`
}

type recordBackupUploadsResponse struct {
	// Recorded is how many of the paths hold a photo the account can read.
	Recorded int `json:"recorded"`
}

type exportPhotosRequest struct {
	Photos  []photoexportutil.Photo `json:"photos" binding:"required"`
	Options photoexportutil.Options `json:"options"`
	// Folder is where the exports go. Absent puts each beside its photo.
	Folder *photoexportutil.Folder `json:"folder"`
}

type exportPhotosResponse struct {
	// Serial and RelPath are the new file, for an export of one photo.
	Serial  string `json:"serial,omitempty"`
	RelPath string `json:"relPath,omitempty"`
	// JobID is the photo-file-export job, for an export of several.
	JobID int64 `json:"jobId,omitempty"`
}

// firstWriteHeaders sets headers on the response with its first write.
type firstWriteHeaders struct {
	c       *gin.Context
	headers map[string]string
	sent    bool
}

func (w *firstWriteHeaders) Write(p []byte) (int, error) {
	if !w.sent {
		w.sent = true
		for k, v := range w.headers {
			w.c.Header(k, v)
		}
	}
	return w.c.Writer.Write(p)
}
