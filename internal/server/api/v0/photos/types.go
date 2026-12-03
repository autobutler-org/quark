package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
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
		revertPhotoEditRoute,
		listDuplicatesRoute,
		mergeDuplicateRoute,
		knownHashesRoute,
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

// mergeDuplicateRequest names the copy of a duplicated photo to keep and the
// copy to delete into it.
type mergeDuplicateRequest struct {
	Keep   duplicateRef `json:"keep" binding:"required"`
	Delete duplicateRef `json:"delete" binding:"required"`
}

// duplicateRef is one copy of a duplicated photo.
type duplicateRef struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath" binding:"required"`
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
