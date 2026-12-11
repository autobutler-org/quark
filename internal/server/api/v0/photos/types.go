package v0_photos

// cspell:ignore photoexportutil

import (
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/photoretouchutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/photos", r.listPhotos, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/timeline", r.getPhotoTimeline, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/metadata", r.getMetadata, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/motion-video", r.getMotionVideo, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/rotate", r.rotatePhoto, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/copy", r.copyPhoto, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit", r.savePhotoEdit, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust", r.savePhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust/preview", r.previewPhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/geometry", r.savePhotoGeometry, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/geometry/preview", r.previewPhotoGeometry, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/retouch", r.savePhotoRetouch, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/export", r.exportPhotos, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/export", r.downloadPhotoExport, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/revert", r.revertPhotoEdit, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust/batch", r.applyPhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/presets", r.listPhotoPresets, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/presets", r.createPhotoPreset, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PATCH", "/photos/presets/:id", r.renamePhotoPreset, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/photos/presets/:id", r.deletePhotoPreset, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/export-clip", r.exportClip, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/duplicates", r.listDuplicates, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/duplicates/merge", r.mergeDuplicate, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/known-hashes", r.knownHashes, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/backup-devices", r.listBackupDevices, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/photos/backup-devices/:id", r.reportBackupLibrary, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/backup-devices/:id/uploads", r.recordBackupUploads, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/photos/backup-devices/:id", r.forgetBackupDevice, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/visibility", r.markPhotoVisibility, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/private", r.getPrivateStatus, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/private/unlock", r.unlockPrivate, serverutil.WithAuthRateLimit(), serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/private/lock", r.lockPrivate, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/storage", r.getStorageUsage, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/locations", r.listLocations, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/map-tiles/:z/:x/:y", r.getMapTile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/collage", r.createCollage, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/animation", r.createAnimation, serverutil.WithQueryToken()),
	}, routeOps)
}

// adminRouter holds the photo library index routes.
type adminRouter struct {
	deps AdminDeps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/photos/index-status", r.getIndexStatus, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/index/pause", r.pauseIndex, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/index/resume", r.resumeIndex, serverutil.WithQueryToken()),
	}, routeOps)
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

// savePhotoAdjustmentsRequest is light and color adjustments to render on
// the Quark and finish as mode says.
type savePhotoAdjustmentsRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Mode is replace or copy, as for POST /photos/edit.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// DestDir is, with mode copy, the folder the copy goes to.
	DestDir     string                      `json:"destDir"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
}

// previewPhotoAdjustmentsRequest asks for a small adjusted copy of a photo.
type previewPhotoAdjustmentsRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// MaxSide is the preview's long side at most, in pixels. 0 is 1280; it
	// is held to 2048.
	MaxSide     int                         `json:"maxSide" minimum:"0" maximum:"2048"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
}

// savePhotoGeometryRequest is a perspective and lens correction to render on
// the Quark and finish as mode says.
type savePhotoGeometryRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Mode is replace or copy, as for POST /photos/edit.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// DestDir is, with mode copy, the folder the copy goes to.
	DestDir  string                     `json:"destDir"`
	Geometry photogeometryutil.Geometry `json:"geometry"`
}

// previewPhotoGeometryRequest asks for a small corrected copy of a photo.
type previewPhotoGeometryRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// MaxSide is the preview's long side at most, in pixels. 0 is 1280; it
	// is held to 2048.
	MaxSide  int                        `json:"maxSide" minimum:"0" maximum:"2048"`
	Geometry photogeometryutil.Geometry `json:"geometry"`
}

// savePhotoRetouchRequest is a retouch edit to render on the Quark and
// finish as mode says.
type savePhotoRetouchRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Mode is replace or copy, as for POST /photos/edit.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// DestDir is, with mode copy, the folder the copy goes to.
	DestDir string      `json:"destDir"`
	Retouch retouchEdit `json:"retouch"`
}

// retouchEdit is a retouch edit as the request carries it: its regions,
// applied in order.
type retouchEdit struct {
	Regions []retouchRegion `json:"regions"`
}

// retouchRegion is one region a person drew.
type retouchRegion struct {
	// Effect redEye takes an ellipse and ignores Strength. Effects clone
	// and heal take a stroke, a Brush and an Offset, and ignore Strength.
	Effect string `json:"effect" enum:"blur,pixelate,redEye,clone,heal"`
	Shape  string `json:"shape" enum:"rectangle,ellipse,freehand,stroke"`
	// Points are two opposite corners of a rectangle or an ellipse, a
	// freehand outline, or the path of a stroke, in fractions of the upright
	// photo.
	Points []retouchPoint `json:"points"`
	// Strength runs from 0, the floor that keeps what is hidden unreadable,
	// to 1.
	Strength float64 `json:"strength" minimum:"0" maximum:"1"`
	// Brush paints a clone's or a heal's stroke.
	Brush *retouchBrush `json:"brush,omitempty"`
	// Offset is, for a clone or a heal, where its pixels come from relative
	// to where they land, in fractions of the upright photo, -1 to 1 each
	// way. The editor finds a heal's by patch matching; the Quark uses it as
	// sent.
	Offset *retouchPoint `json:"offset,omitempty"`
}

// retouchBrush is the round brush a clone or a heal paints with.
type retouchBrush struct {
	// Size is the diameter as a fraction of the photo's long side.
	Size float64 `json:"size" minimum:"0" maximum:"0.25"`
	// Hardness runs from 0, feathered from the path out, to 1, a hard edge.
	Hardness float64 `json:"hardness" minimum:"0" maximum:"1"`
	// Opacity runs from 0, nothing copied, to 1, the source replaces the
	// pixel.
	Opacity float64 `json:"opacity" minimum:"0" maximum:"1"`
}

// retouchPoint is a place in a photo as fractions of its upright width and
// height.
type retouchPoint struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// toRetouch is the edit the renderer takes.
func (e retouchEdit) toRetouch() photoretouchutil.Retouch {
	regions := make([]photoretouchutil.Region, len(e.Regions))
	for i, r := range e.Regions {
		points := make([]photoretouchutil.Point, len(r.Points))
		for j, p := range r.Points {
			points[j] = photoretouchutil.Point{X: p.X, Y: p.Y}
		}
		regions[i] = photoretouchutil.Region{
			Effect: photoretouchutil.Effect(r.Effect), Shape: photoretouchutil.Shape(r.Shape),
			Points: points, Strength: r.Strength,
		}
		if r.Brush != nil {
			regions[i].Brush = &photoretouchutil.Brush{Size: r.Brush.Size, Hardness: r.Brush.Hardness, Opacity: r.Brush.Opacity}
		}
		if r.Offset != nil {
			regions[i].Offset = &photoretouchutil.Point{X: r.Offset.X, Y: r.Offset.Y}
		}
	}
	return photoretouchutil.Retouch{Regions: regions}
}

// applyPhotoAdjustmentsRequest applies one set of adjustments, usually a
// preset's, to many photos as one job.
type applyPhotoAdjustmentsRequest struct {
	Photos []photopresetutil.ApplyPhoto `json:"photos" binding:"required"`
	// Mode is replace, over each photo with its original kept, or copy.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// PresetName names the job in the jobs list.
	PresetName  string                      `json:"presetName"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
}

// applyPhotoAdjustmentsResponse is the job queued.
type applyPhotoAdjustmentsResponse struct {
	JobID int64 `json:"jobId"`
}

// listPhotoPresetsResponse is the caller's presets, oldest first.
type listPhotoPresetsResponse struct {
	Presets []photopresetutil.Preset `json:"presets"`
}

// createPhotoPresetRequest saves a new preset.
type createPhotoPresetRequest struct {
	Name        string                      `json:"name" binding:"required"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
}

// renamePhotoPresetRequest renames a preset.
type renamePhotoPresetRequest struct {
	Name string `json:"name" binding:"required"`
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

type markPhotoVisibilityRequest struct {
	// State is "archived" or "private".
	State string `json:"state" binding:"required"`
	// Marked adds the mark when true and removes it when false.
	Marked *bool                  `json:"marked" binding:"required"`
	Photos []visibilityutil.Photo `json:"photos" binding:"required"`
}

type unlockPrivateRequest struct {
	Password string `json:"password" binding:"required"`
}

// privateStatusResponse says whether the caller's private collection is open
// on this session, and until when.
type privateStatusResponse struct {
	Unlocked  bool       `json:"unlocked"`
	ExpiresAt *time.Time `json:"expiresAt,omitempty"`
}

// storageUsageResponse is where a caller's photo and video space went
// (#4189).
type storageUsageResponse struct {
	// Drives totals what the caller can read, one entry per drive holding
	// any.
	Drives []photoutil.MediaUsage `json:"drives"`
	// Accounts splits the totals by folder owner, for an admin only.
	Accounts []photoutil.AccountMediaUsage `json:"accounts,omitempty"`
	// Trash is what the caller can see in each drive's trash.
	Trash []photoutil.TrashUsage `json:"trash"`
}

// normRect is a rectangle in fractions, 0 to 1, of what it lies in.
type normRect struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
	W float64 `json:"w"`
	H float64 `json:"h"`
}

// montagePhoto names one library photo.
type montagePhoto struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath" binding:"required"`
}

// collageTileRequest is one photo's place in a collage.
type collageTileRequest struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath" binding:"required"`
	// Rect is where the tile sits, in fractions of the collage.
	Rect normRect `json:"rect"`
	// Crop is the part of the photo the tile shows, in fractions of the photo
	// as the library shows it. Null is the centered part with the tile's shape.
	Crop *normRect `json:"crop"`
}

type createCollageRequest struct {
	Tiles  []collageTileRequest `json:"tiles"  binding:"required,dive"`
	Width  int                  `json:"width"  binding:"required"`
	Height int                  `json:"height" binding:"required"`
	// Border is the gap around and between the tiles, in pixels.
	Border int `json:"border"`
	// BorderColor is "#rrggbb"; empty is white.
	BorderColor string `json:"borderColor"`
	// DestDir is the folder on the first photo's device the collage goes in;
	// empty is that photo's own folder.
	DestDir string `json:"destDir"`
}

type createAnimationRequest struct {
	// Photos play in this order.
	Photos       []montagePhoto `json:"photos"       binding:"required,dive"`
	FrameDelayMs int            `json:"frameDelayMs" binding:"required"`
	// Bounce plays forward and then back; otherwise the animation starts over.
	Bounce bool `json:"bounce"`
	// LongSide is the frame's long side in pixels; 0 is the largest, 1080.
	LongSide int `json:"longSide"`
	// DestDir is the folder on the first photo's device the animation goes
	// in; empty is that photo's own folder.
	DestDir string `json:"destDir"`
}

// montageResponse is a saved collage or animation.
type montageResponse struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	// Skipped are the photos the Quark could not decode, left out.
	Skipped []montagePhoto `json:"skipped"`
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
