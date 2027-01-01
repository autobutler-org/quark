package photos

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"image/color"
	"log/slog"
	"net/http"
	"path"
	"sync"
	"time"
)

// Deps holds the dependencies for the /api/v1/photos router.
type Deps struct {
	Background  *sync.WaitGroup
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	FileIndex   *indexutil.FileIndex
	IOSemaphore *iosemutil.Semaphore
	JobQueue    *jobutil.Queue
	// Lensfun matches photo EXIF against external lensfun XML profiles (#4510);
	// nil uses the default search beside the binary.
	Lensfun *LensfunSource
	// MapPacks is where the offline map tile pack lives; nil is the real one.
	MapPacks     *MapPackSource
	PhotoEdits   *EditStore
	PhotoIndex   *IndexControl
	PhotoPresets *PresetStore
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// AdminDeps holds the dependencies for the /api/v1/photos admin index router.
type AdminDeps struct {
	EventBus *eventbus.Bus
	JobQueue *jobutil.Queue
	// MapPacks is where the offline map tile pack is downloaded from and
	// installed to; nil is the real one.
	MapPacks   *MapPackSource
	PhotoIndex *IndexControl
}

// NewRouter returns the router for /api/v1/photos.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoEdits == nil {
		deps.PhotoEdits = NewEditStore()
	}
	if deps.PhotoPresets == nil {
		deps.PhotoPresets = NewPresetStore()
	}
	if deps.MapPacks == nil {
		deps.MapPacks = NewMapPackSource()
	}
	if deps.Lensfun == nil {
		deps.Lensfun = NewLensfunSource("")
	}
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

// NewAdminRouter returns the photo library index routes and the offline map
// tile pack's. Mount it behind middleware.RequireAdmin: the status names failed
// files on every device, a pause holds the pass for everyone, and a map pack
// is downloaded into the device's data directory for everyone.
func NewAdminRouter(deps AdminDeps) serverutil.Router {
	if deps.PhotoIndex == nil {
		deps.PhotoIndex = NewIndexControl()
	}
	if deps.MapPacks == nil {
		deps.MapPacks = NewMapPackSource()
	}
	return &adminRouter{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /photos": {
		Summary:     "List photos",
		Description: "Finds all photos across all managed devices with pagination support. With includeVideos=true videos are listed beside them; a video carries isVideo and, where its headers parse, durationMs; a Live Photo's companion video is not listed on its own but sets its photo's hasLiveVideo. Videos sort by their date added under sort=taken, except a WMV, ASF or AVI whose header carries a recorded date, which is read and carried as takenAt like a photo's. Each item carries rotationQuarters when the photo has been rotated, and keyFrameVersion when a Live Photo shows a key photo the caller sees (PUT /photos/key-frame), so a client can name the thumbnail version, mtime and rotationQuarters joined by a dot, followed by a dot, k and keyFrameVersion when there is one, in the thumbnail URL. Under sort=taken each photo carries its EXIF capture date as takenAt, read on the spot for a photo never read before, and pendingDates counts those left for a later listing. q keeps the photos whose file name, caption (the typed one, or the one the file carries) or one of the caller's own tags contains that text, ignoring case, and total counts those matches. The caller's own archived and private photos are left out of the library and its search; collection=archived lists their archive instead, and collection=private their private collection, which answers 403 until POST /photos/private/unlock opens it. Another account's marks change nothing in this listing. With stacks=true a RAW+JPEG pair or a burst carries stackId and stackKind (raw or burst), and its members arrive together, the pick first; total still counts every photo. The caller's photo folders setting (photoFolders in /settings/me) leaves out the folders it excludes, or everything outside the folders it includes, and folderFilter is true while it does. addedWithinDays keeps the photos added in that many days, by the date sort=added orders by, for the Recently added view, and total counts those. tag keeps the photos that carry every listed tag of the caller's own, and favorite=true keeps the caller's favorites; both apply after the access check and with every other filter, before sorting and paging, so total counts the matches. Another account's tags never filter. kind keeps one kind of media, by the file name, type and the headers the library index has read (#4178); an unknown kind is a 400. takenFrom and takenTo keep the photos taken at or after takenFrom and before takenTo (#4830), by the capture dates already recorded: no file is opened to read one, a video with no recorded date counts by its date added, and a photo whose date has not been read yet is left out and counted in pendingDates, so a later listing finds it once the index pass or a Taken listing has read it. A takenFrom or takenTo that is not RFC 3339, or a range that ends before it starts, is a 400.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "offset", In: "query", Type: "integer", Description: "Pagination offset (default 0)"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size (default 50, max 200)"},
			{Name: "serial", In: "query", Description: "Device serial to filter by"},
			{Name: "sort", In: "query", Description: "Sort field: added (date added), taken (date taken), name, or size (file size, for the storage view's biggest items) (default added)"},
			{Name: "order", In: "query", Description: "Sort order: asc or desc (default desc)"},
			{Name: "includeVideos", In: "query", Type: "boolean", Description: "List videos beside the photos (default false, for clients that only open images)"},
			{Name: "q", In: "query", Description: "Text to keep the photos whose file name, caption or tag of the caller's contains, ignoring case. Blank lists the whole library"},
			{Name: "collection", In: "query", Description: "Which photos to list: blank for the library, archived for the caller's archive, private for their private collection"},
			{Name: "stacks", In: "query", Type: "boolean", Description: "Mark RAW+JPEG pairs and bursts and list each one's members together (default false)"},
			{Name: "addedWithinDays", In: "query", Type: "integer", Description: "Keep the photos added in this many days; missing or not positive keeps every photo"},
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Description: "Keep the photos carrying every one of these tags of the caller's; repeat it for more than one"},
			{Name: "favorite", In: "query", Type: "boolean", Description: "Keep only the caller's favorites (default false)"},
			{Name: "kind", In: "query", Description: "Keep one kind of media (#4178). videos and slow-motion list videos whatever includeVideos says", Enum: []string{"videos", "live", "screenshots", "raw", "panoramas", "selfies", "slow-motion"}},
			{Name: "takenFrom", In: "query", Description: "RFC 3339 time: keep the photos taken at or after it, by their recorded capture date (#4830)"},
			{Name: "takenTo", In: "query", Description: "RFC 3339 time: keep the photos taken before it, by their recorded capture date (#4830)"},
			{Name: "under", In: "query", Description: "shared lists only the household's shared library (#4181), whatever the caller's photo folders setting leaves out. It is empty when the library is off or the caller is not in it; any other value is a 400", Enum: []string{"shared"}},
		},
		Response: PaginatedPhotosResponse{},
		Errors:   []int{400, 403, 404, 500},
	},
	"POST /photos/animation": {
		Summary:         "Make an animated GIF from photos",
		Description:     "Plays 2 to 30 photos in the order given as a new GIF that repeats forever, named after the first photo (\"IMG_1 animation.gif\"), numbered when taken, beside the first photo or in destDir on its device. Each photo shows for frameDelayMs (20 to 10000). With bounce the photos play forward and then back. The frame is the first photo's shape, at most longSide pixels (at most and by default 1080); the others are scaled to cover it and centered. A photo the Quark cannot decode (a damaged file) is left out and listed in skipped; the source photos are not changed. Needs read access on every photo and write access on the folder. The caller's own private photo answers 404 while their private collection is locked, and the saved file carries the archive and private marks of its sources.",
		Tags:            []string{"photos"},
		Request:         createAnimationRequest{},
		RequestRequired: true,
		RequestDesc:     "The animation",
		Response:        montageResponse{},
		Errors:          []int{400, 403, 404, 409, 422, 500, 503},
	},
	"GET /photos/backup-devices": {
		Summary:     "List the devices the account copies photos from",
		Description: "For each phone or computer the signed-in account has copied photos from, or that has checked in: how many of its photos are on the Quark, when it last copied one, the latest capture date among them, its user-chosen label, backup settings, target drive online state, how many uploaded photos were deleted on the Quark since its last report, and what the device last said its own photo library held (including verified safe and pending counts). Also returns an account-scoped library summary with indexComplete, indexIndexed, indexTotal, hashEpoch, offlineDrives, totalItems, sharedLibraryEnabled, sharedLibraryItems, and per-library/shared-album counts.",
		Tags:        []string{"photos"},
		Response:    listBackupDevicesResponse{},
		Errors:      []int{500},
	},
	"DELETE /photos/backup-devices/{id}": {
		Summary:     "Forget a device the account copied photos from",
		Description: "Drops one of the signed-in account's devices from its backup record, for a phone that was replaced. The photos it copied stay on the Quark.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The device's own id"},
		},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{404, 500},
	},
	"PUT /photos/backup-devices/{id}": {
		Summary:     "Report what a device's own photo library holds",
		Description: "A device reports its label, backup settings, target storage serial, and reconciled photo library status (access level, total, safe, pending, failed, iCloud-only, and deleted-on-Quark counts, plus newest capture dates) so the account can see whether each phone's photos are safe on the Quark. A device that cannot read its library sends no library, which clears what it said before. The first report registers the device. The id is one the app makes up and keeps on the device: 8 to 64 letters, digits, hyphens or underscores. Request body is bounded to 16 KiB.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The device's own id"},
		},
		Request:         reportBackupLibraryRequest{},
		RequestRequired: true,
		RequestDesc:     "The platform, optional device settings, and reconciled library snapshot",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 413, 500},
	},
	"POST /photos/backup-devices/{id}/uploads": {
		Summary:     "Record the photos a device just copied to the Quark",
		Description: "After an upload, the device names where its photos landed, at most 1000 paths. The Quark checks each one itself: a path is recorded only when a photo is on disk there, outside the trash, and the account can read it. The answer says how many were. Recording the same path again changes nothing. The first call registers the device. Request body is bounded to 512 KiB.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The device's own id"},
		},
		Request:         recordBackupUploadsRequest{},
		RequestRequired: true,
		RequestDesc:     "The platform and where the photos landed",
		Response:        recordBackupUploadsResponse{},
		Errors:          []int{400, 413, 500},
	},
	"POST /photos/collage": {
		Summary:         "Make a collage from photos",
		Description:     "Draws 2 to 9 photos into tiles and saves the result as a new JPEG named after the first photo (\"IMG_1 collage.jpg\"), numbered when taken, beside the first tile's photo or in destDir on its device. Each tile's rect is where it sits in fractions of the collage, which is width \u00d7 height pixels (at most 4096 a side) with a border pixels wide around and between the tiles; crop is the part of the photo, as the library shows it, in fractions of the photo, and null is the centered part with the tile's shape. A photo the Quark cannot decode (a damaged file) leaves its tile the border color and is listed in skipped; the source photos are not changed. Needs read access on every photo and write access on the folder. The caller's own private photo answers 404 while their private collection is locked, and the saved file carries the archive and private marks of its sources.",
		Tags:            []string{"photos"},
		Request:         createCollageRequest{},
		RequestRequired: true,
		RequestDesc:     "The collage",
		Response:        montageResponse{},
		Errors:          []int{400, 403, 404, 409, 422, 500, 503},
	},
	"POST /photos/copy": {
		Summary:         "Duplicate a photo file",
		Description:     "Creates a copy of the photo in the same directory with a non-conflicting name (e.g. photo_copy.jpg). Needs read access on the photo and write access on its folder; the caller owns the copy.",
		Tags:            []string{"photos"},
		Request:         copyPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "Copy request",
		Response:        copyPhotoResponse{},
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /photos/duplicates": {
		Summary:     "List duplicate photos",
		Description: "Returns groups of duplicate photos, each photo in at most one group. A group is exact when every photo shares a SHA-256 content hash, and near when their perceptual dHashes are within the threshold. Each group carries maxDistance, the largest Hamming distance between any two of its dHashes (0 for exact). Exact groups come first, then near groups by ascending maxDistance; ties sort by first photo, and photos within a group by device, then path. Photos are hashed when a thumbnail is rendered or uploaded, and a pass at server start hashes the rest of the library; trashed photos, photos no longer on disk, and the caller's archived and private photos are left out.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "threshold", In: "query", Type: "integer", Description: "Hamming distance threshold for near-duplicates (default 10, max 20)"},
		},
		Response: struct {
			Groups []DuplicateGroup `json:"groups"`
		}{},
		Errors: []int{500},
	},
	"GET /photos/cleanup": {
		Summary:     "List the cleanup review: bursts, screenshots and very large videos",
		Description: "One review queue for freeing space (#3500); it lists and deletes nothing. bursts are the frames GET /photos?stacks=true stacks as a burst (taken within a second of each other in one folder, with perceptual hashes alike), each burst one set, newest first, its frames in the grid's order with the caller's favorite and albums on each. screenshots are the photos the Screenshots media type view lists (kind=screenshots: by name, folder or headers, never by what the picture shows), newest first; a burst frame is left to its burst. largeVideos are the videos of at least 256 MiB, largest first, with their duration where it can be read. Each section lists at most 200, and its total counts every one. Nothing is decided from what a picture shows. It covers what GET /photos lists to the caller: their archived and private photos and the folders they keep out of Photos are left out. A burst frame is deleted with POST /photos/duplicates/merge into a frame that is kept, and anything else with the file delete; both move it to the trash.",
		Tags:        []string{"photos"},
		Response:    CleanupQueue{},
		Errors:      []int{500},
	},
	"POST /photos/duplicates/merge": {
		Summary:         "Delete a duplicate copy, keeping what was done with it",
		Description:     "Moves one copy of a duplicated photo to the trash after carrying its favorites, album memberships and rotation onto a copy that is kept (#4185). Every account's favorite and album membership is carried when that account can read the kept copy, and dropped otherwise; an album that held both copies holds the kept one once; the kept copy's own rotation wins. The carry and the trash happen in one transaction, so a failure leaves both copies and their rows as they were. Needs read access on the kept copy and write access on the deleted one.",
		Tags:            []string{"photos"},
		Request:         mergeDuplicateRequest{},
		RequestRequired: true,
		RequestDesc:     "The copy to keep and the copy to delete",
		Errors:          []int{400, 403, 404, 500},
	},
	"POST /photos/edit": {
		Summary:     "Finish a photo edit: save over the photo, or save as a copy",
		Description: "The request body is the rendered edit, an image (JPEG, PNG, WebP, GIF or BMP), streamed. With mode=replace it takes the photo's place at the same path, so the photo keeps its albums and favorite, and the file that was there is kept out of sight for POST /photos/edit/revert; that needs write access on the photo and content in the photo's own format. With mode=copy it is written as a new file, the photo's name followed by \" (edited)\", numbered when taken, beside the photo or in destDir, and the photo is not touched; that needs read access on the photo and write access on the folder.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo that was edited"},
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "mode", In: "query", Required: true, Description: "replace or copy", Enum: []string{"replace", "copy"}},
			{Name: "destDir", In: "query", Description: "With mode=copy, the folder on the same device the copy goes to. Default is the photo's own"},
		},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "The rendered image",
		RequestType:     "application/octet-stream",
		Response:        savePhotoEditResponse{},
		Errors:          []int{400, 403, 404, 409, 415, 422, 500},
	},
	"POST /photos/edit/adjust": {
		Summary:         "Adjust a photo's light, color, levels, curves, color bands, detail and effects, and save it over the photo or as a copy",
		Description:     "The Quark renders highlights, shadows, whites, blacks, local contrast, vibrance and tint, each from -1 to 1, and levels and curves for the three channels together and for red, green and blue (a curve is 2 to 16 points from 0 to 1 whose x strictly rises), and the hue, saturation and luminance, each from -1 to 1, of eight color bands (red, orange, yellow, green, aqua, blue, purple, magenta), and the detail and effects (#4538): clarity, sharpening radius, vignette amount, midpoint, roundness and feather, and grain size, each from -1 to 1, and sharpening amount and threshold, luminance and color noise reduction, and grain amount, each from 0 to 1, from the photo itself at full size, a band of rows at a time with the margin sharpening and noise reduction read around it, by the formula POST /photos/edit/adjust/preview draws with. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert; when this save is the one that keeps the original, the adjustments are kept beside it, and GET /photos/metadata returns them as editAdjustments until the photo is written again or reverted. mode=copy writes it as a new photo and keeps nothing. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG. Adjustments that are all 0 are 400.",
		Tags:            []string{"photos"},
		Request:         savePhotoAdjustmentsRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, how to save, and the adjustments",
		Response:        savePhotoEditResponse{},
		Errors:          []int{400, 403, 404, 409, 413, 415, 422, 500, 503},
	},
	"POST /photos/edit/adjust/batch": {
		Summary:         "Apply one set of adjustments, a preset's, to many photos as one job",
		Description:     "Queues one job that renders the light and color adjustments onto each photo, as POST /photos/edit/adjust does for one (#4205). With mode=replace each edit is saved over its photo, whose original is kept for revert; a photo in a format the Quark cannot save over (anything but JPEG or PNG) gets a copy instead. With mode=copy every edit is a new photo beside its own. Each photo is checked as POST /photos/edit/adjust checks it before anything is queued, and again when the job reaches it. Its progress and outcome are on GET /jobs. 1 to 5000 photos.",
		Tags:            []string{"photos"},
		Request:         applyPhotoAdjustmentsRequest{},
		RequestRequired: true,
		RequestDesc:     "The photos, how to save, and the adjustments",
		ResponseStatus:  202,
		Response:        applyPhotoAdjustmentsResponse{},
		Errors:          []int{400, 403, 404, 500},
	},
	"POST /photos/edit/adjust/auto": {
		Summary:         "Choose levels that auto-fix a photo's exposure and color",
		Description:     "Auto-fix (#4197): the Quark reads the photo's own histogram and answers with the levels the editor's Levels panel would hold, with every slider 0. Gray-world white balance sets the red, green and blue gammas, auto levels set the RGB black and white points from the luma's 0.5% and 99.5% percentiles, and a gentle midtone gamma moves the leveled mean toward one half. The math is classic and deterministic, documented in docs/architecture/photo-edits.md: the same photo always gets the same values. Nothing is saved; the editor previews and saves them as it does any adjustment. A photo already balanced and spanning its range gets adjustments that change nothing. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         autoPhotoAdjustmentsRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo",
		Response:        autoPhotoAdjustmentsResponse{},
		Errors:          []int{400, 404, 413, 415, 500, 503},
	},
	"POST /photos/edit/adjust/preview": {
		Summary:         "Draw a small copy of a photo with light, color, levels, curves, color band, detail and effects adjustments",
		Description:     "The editor's preview: the photo, upright, no larger than maxSide on its long side, with the adjustments, levels, curves, color bands, detail and effects included, applied by the formula POST /photos/edit/adjust saves with, every radius and the grain's size a share of the photo's long side so the preview shows what the save will, as a JPEG with no metadata. Adjustments that are all 0 draw the photo as it is. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         previewPhotoAdjustmentsRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, the preview's size, and the adjustments",
		ResponseDesc:    "The preview",
		ResponseType:    "image/jpeg",
		Errors:          []int{400, 404, 413, 415, 500, 503},
	},
	"POST /photos/edit/geometry": {
		Summary:         "Correct a photo's perspective and lens, and save it over the photo or as a copy",
		Description:     "The Quark renders the correction from the photo itself at full size, a band of rows at a time, by the mapping POST /photos/edit/geometry/preview draws with: a keystone or four-corner perspective correction, manual lens distortion and vignetting sliders from -1 to 1 or an automatic lensProfile matched from lensfun (poly3, poly5, ptlens distortion and pa vignetting, #4510), and optionally a crop to the largest clean rectangle. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG. A geometry that changes nothing is 400.",
		Tags:            []string{"photos"},
		Request:         savePhotoGeometryRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, how to save, and the correction",
		Response:        savePhotoEditResponse{},
		Errors:          []int{400, 403, 404, 409, 413, 415, 422, 500, 503},
	},
	"POST /photos/edit/geometry/preview": {
		Summary:         "Draw a small copy of a photo with its perspective and lens corrected",
		Description:     "The editor's preview: the photo, upright, no larger than maxSide on its long side, corrected by the mapping POST /photos/edit/geometry saves with, as a JPEG with no metadata. A geometry that changes nothing draws the photo as it is; one with only distortion, vignette or lensProfile set draws the photo the four corners are placed on. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         previewPhotoGeometryRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, the preview's size, and the correction",
		ResponseDesc:    "The preview",
		ResponseType:    "image/jpeg",
		Errors:          []int{400, 404, 413, 415, 500, 503},
	},
	"GET /photos/edit/raw-develop": {
		Summary:     "Read a camera RAW photo's saved development recipe",
		Description: "Returns the non-destructive RAW development recipe stored beside a camera RAW photo in .quark-originals/<name>.json (#4208), whether a saved recipe exists, and which sensor decoder is active on the Quark (dcraw_emu, dcraw, or preview fallback). The RAW file itself is never modified. Needs read access on the photo; non-RAW files answer 422.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the camera RAW photo"},
			{Name: "serial", In: "query", Description: "Device serial"},
		},
		Response: rawDevelopStateResponse{},
		Errors:   []int{400, 404, 422, 500},
	},
	"PUT /photos/edit/raw-develop": {
		Summary:         "Save or clear a camera RAW photo's development recipe",
		Description:     "Stores the small JSON development recipe (exposure, warmth, tint, highlights, whiteBalance) beside the camera RAW photo in .quark-originals/<name>.json (#4208). An identity recipe removes the stored file. The original RAW file is never modified or duplicated. Needs write access on the photo; non-RAW files answer 422.",
		Tags:            []string{"photos"},
		Request:         saveRawDevelopRecipeRequest{},
		RequestRequired: true,
		RequestDesc:     "The RAW photo and development recipe",
		Response:        saveRawDevelopRecipeResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"POST /photos/edit/raw-develop/preview": {
		Summary:         "Draw a small developed JPEG preview from a camera RAW photo",
		Description:     "Develops a camera RAW photo with white balance, exposure and highlight recovery (#4208), streaming half-size 16-bit linear sensor data through dcraw_emu or dcraw when installed (or falling back to the embedded preview) into a JPEG no larger than maxSide on its long side. Enforces MaxDecodePixels and MaxDecodeBytes and serializes heavy sensor decodes. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         previewRawDevelopRequest{},
		RequestRequired: true,
		RequestDesc:     "The RAW photo, preview size, and development recipe",
		ResponseDesc:    "The developed preview",
		ResponseType:    "image/jpeg",
		Errors:          []int{400, 404, 413, 422, 500, 503},
	},
	"POST /photos/edit/raw-develop/auto": {
		Summary:         "Compute automatic development settings for a camera RAW photo",
		Description:     "Streams half-size linear sensor data (or the embedded preview fallback) in a single pass to compute deterministic Brightness (exposure), Warmth, and Bring back bright areas (highlights) settings (#4208). Nothing is saved. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         autoRawDevelopRequest{},
		RequestRequired: true,
		RequestDesc:     "The RAW photo",
		Response:        autoRawDevelopResponse{},
		Errors:          []int{400, 404, 413, 422, 500, 503},
	},
	"POST /photos/edit/raw-develop/export": {
		Summary:         "Export a full-size developed JPEG copy from a camera RAW photo",
		Description:     "Streams full-size 16-bit linear sensor data with white balance, exposure and highlight recovery applied into a new JPEG copy (<name> (edited).jpg) beside the RAW photo or in destDir (#4208). Peak Go heap stays bounded to one 16-row JPEG band, and the original RAW file is never modified. Needs read access on the RAW photo and write access on the destination folder.",
		Tags:            []string{"photos"},
		Request:         exportRawDevelopRequest{},
		RequestRequired: true,
		RequestDesc:     "The RAW photo, optional destination folder, and development recipe",
		Response:        exportRawDevelopResponse{},
		Errors:          []int{400, 403, 404, 409, 413, 422, 500, 503},
	},
	"POST /photos/edit/retouch": {
		Summary:         "Blur, pixelate, remove red eye in, clone over or heal regions of a photo, and save it over the photo or as a copy",
		Description:     "The Quark renders the edit from the photo itself, at full size: each region, a rectangle, an ellipse or a freehand shape in fractions of the upright photo, is blurred or pixelated in order, never weaker than a floor that keeps what it hides unreadable, or, for redEye, an ellipse whose red-dominant pixels have their red set to the mean of their green and blue, or, for clone, a stroke painted with a round brush (size, hardness, opacity) that copies the pixels offset away as the regions before it left them, or, for heal, the same stroke with what it copies shifted by the difference between the mean color of the ring around the stroke and that of the ring around its source, so the patch matches the spot's surroundings. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG.",
		Tags:            []string{"photos"},
		Request:         savePhotoRetouchRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, how to save, and the regions",
		Response:        savePhotoEditResponse{},
		Errors:          []int{400, 403, 404, 409, 413, 415, 422, 500, 503},
	},
	"POST /photos/edit/markup": {
		Summary:         "Draw pen and highlighter lines, arrows, rectangles, ellipses and text on a photo, and save it over the photo or as a copy",
		Description:     "The Quark renders the edit from the photo itself, at full size: each mark, in order, is a pen line or a see-through highlighter line through its points, an arrow from its first point to a head at its second, or the outline of a rectangle or an ellipse with opposite corners at its two points, all in fractions of the upright photo, drawn in its color with round caps and joins at a width given as a fraction of the photo's long side. A text mark is its text set in Go Regular in its color, at a size given as a fraction of the photo's long side, with the top-left of its box at its one point and one line per newline; a character Go Regular cannot draw is 400. There is no shape or handwriting recognition. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A save over the photo also keeps its marks, which GET /photos/edit/markup answers so the editor can reopen them. When the photo already carries kept marks, the edit is rendered from its original, so the marks sent replace them; no marks at all then reverts the photo. A copy keeps no marks. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG.",
		Tags:            []string{"photos"},
		Request:         savePhotoMarkupRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo, how to save, and the marks",
		Response:        savePhotoEditResponse{},
		Errors:          []int{400, 403, 404, 409, 413, 415, 422, 500, 503},
	},
	"GET /photos/edit/markup": {
		Summary:     "Get the marks kept on a photo, for the markup editor to reopen",
		Description: "A markup saved over a photo keeps its marks beside the photo's original, in .quark-originals/<name>.json, so they can be changed later. This answers them, in the shape POST /photos/edit/markup takes, or none when the photo carries none: it was never saved over with markup, was saved over or changed since by anything else, or was reverted. The marks are drawn over the photo's original, which GET /photos/edit/markup/base previews. Needs read access on the photo.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo file"},
		},
		Response: photoMarkupResponse{},
		Errors:   []int{400, 404, 500},
	},
	"GET /photos/edit/markup/base": {
		Summary:     "Preview what the markup editor draws over",
		Description: "An upright JPEG of the photo's original, no larger than maxSide on its long side, when the photo carries marks GET /photos/edit/markup answers, so they can be changed without the old ones showing through; otherwise of the photo itself. Needs read access on the photo. Takes an IO slot, since it decodes the whole photo.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo file"},
			{Name: "maxSide", In: "query", Description: "The preview's long side at most, in pixels. 0 or absent is 1280; it is held to 2048."},
		},
		ResponseDesc: "The preview",
		ResponseType: "image/jpeg",
		Errors:       []int{400, 404, 413, 415, 500, 503},
	},
	"POST /photos/edit/revert": {
		Summary:         "Revert a photo to its original",
		Description:     "Puts back, byte for byte, the file a photo held before the first edit saved over it, and drops the kept copy. The photo keeps its path, albums and favorite. Needs write access on the photo.",
		Tags:            []string{"photos"},
		Request:         revertPhotoEditRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo to revert",
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"GET /photos/export": {
		Summary:     "Download a photo exported with a size, format, quality and metadata",
		Description: "Streams the photo rendered as POST /photos/export would write it, as an attachment named after the photo followed by \" (export)\", and writes nothing on the Quark (#4209). Needs read access on the photo.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo"},
			{Name: "format", In: "query", Required: true, Description: "jpeg or png; webp, avif and heic are 422", Enum: []string{"jpeg", "png", "webp", "avif", "heic"}},
			{Name: "longEdge", In: "query", Type: "integer", Description: "Long edge in pixels; 0 or absent keeps the photo's size, which is never upscaled"},
			{Name: "quality", In: "query", Type: "integer", Description: "JPEG quality, 1-100; default 90"},
			{Name: "metadata", In: "query", Description: "keep, remove-location (default) or remove-location-camera", Enum: []string{"keep", "remove-location", "remove-location-camera"}},
		},
		ResponseType: "image/jpeg",
		Errors:       []int{400, 404, 415, 422, 500, 503},
	},
	"POST /photos/export": {
		Summary:         "Export photos as new files: size, format, quality and metadata",
		Description:     "Writes each photo anew as a new file, beside the photo under its name followed by \" (export)\" (numbered \" (1)\", \" (2)\", ... when taken) or in the folder given; the photos are never touched (#4209). The export is upright, scaled down to longEdge and never up, in JPEG (quality 1-100, default 90) or PNG, with the EXIF metadata allows: keep, remove-location (the default) or remove-location-camera. An edit saved over a photo is exported as edited. One photo is exported in the request and answered with the new file; several are a photo-file-export job, answered 202 with its id. webp, avif and heic are 422: the Quark cannot encode them. Needs read access on each photo and write access on where its export goes.",
		Tags:            []string{"photos"},
		Request:         exportPhotosRequest{},
		RequestRequired: true,
		RequestDesc:     "Photos, options and destination",
		ResponseDesc:    "One photo, exported",
		Response:        exportPhotosResponse{},
		Responses: []serverutil.ResponseSpec{
			{Status: 202, Description: "Several photos, queued", Body: exportPhotosResponse{}},
		},
		Errors: []int{400, 403, 404, 409, 415, 422, 500, 503},
	},
	"POST /photos/export-clip": {
		Summary:         "Export a paired photo's clip",
		Description:     "Copies the short companion clip stored beside a photo into a folder on the same device, under the clip's own name, numbered when that name is taken. A motion photo, whose video is embedded in its own file, has that video written out under the photo's name with an .mp4 extension. The photo and its clip are left as they are. Needs read access on the photo and its clip and write access on the folder; the caller owns the copy. The caller's own private photo answers 404 while their private collection is locked, and the copy carries the photo's archive and private marks.",
		Tags:            []string{"photos"},
		Request:         exportClipRequest{},
		RequestRequired: true,
		RequestDesc:     "Export request",
		Response:        exportClipResponse{},
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /photos/index-status": {
		Summary:     "Get the photo library index status",
		Description: "Admin only. Reports the background pass that hashes and dates every library photo on this device: how many photos the library holds, how many have both hashes (which duplicate detection needs), how many have had their capture date read, how many failed and the first 500 of those with a reason (undecodable, missing_converter, too_large or unreadable), when a pass last finished, and whether one is running or paused. The state is in memory: a restart forgets a pause and starts a fresh pass that skips what is already indexed. photo_index_changed events say when to fetch it again.",
		Tags:        []string{"photos"},
		Response:    IndexStatusResult{},
		Errors:      []int{403, 500},
	},
	"POST /photos/index/pause": {
		Summary:     "Pause the photo library index pass",
		Description: "Admin only. Holds the background pass that hashes and dates library photos before its next photo, leaving every IO slot to requests; the photo being read finishes first. A pass that has not started holds before its first photo. Pausing a paused pass changes nothing. The pause lasts until resumed or the server restarts, and publishes photo_index_changed.",
		Tags:        []string{"photos"},
		Response:    IndexStatusResult{},
		Errors:      []int{403, 500},
	},
	"POST /photos/index/resume": {
		Summary:     "Resume the photo library index pass",
		Description: "Admin only. Lets a paused photo library index pass carry on from the photo it stopped before. Resuming a pass that is not paused changes nothing. Publishes photo_index_changed.",
		Tags:        []string{"photos"},
		Response:    IndexStatusResult{},
		Errors:      []int{403, 500},
	},
	"POST /photos/known-hashes": {
		Summary:         "Report which photo and video content hashes are safely stored for the account",
		Description:     "Takes up to 1000 SHA-256 content hashes (each 64 lowercase hex characters, request body bounded to 128 KiB) and verifies them in one batched database lookup. Returns known (hashes present on a mounted drive outside Trash and backups, readable by the account, with matching file size and modification time, including preserved pre-edit hashes whose kept original still exists on disk), unavailable (hashes stored on currently unplugged external drives whose rows are kept intact), indexComplete (whether the background library hash pass is idle), and hashEpoch (monotonic library hash epoch).",
		Tags:            []string{"photos"},
		Request:         knownHashesRequest{},
		RequestRequired: true,
		RequestDesc:     "The hashes to ask about",
		Response:        knownHashesResponse{},
		Errors:          []int{400, 413, 500},
	},
	"GET /photos/trips": {
		Summary:     "List trips",
		Description: "Groups the caller's photos into trips from their capture dates and GPS positions alone (#4187): photos taken further than the home radius from home, oldest first, make one trip until a photo taken at home or a gap of more than 48 hours, and a run is a trip when it has at least 10 such photos over at least 24 hours. Photos without a position taken during a trip are on it too. A trip is a view, not an album: nothing moves. Trips come newest first, hidden ones included and marked; id is the day a trip started, which is how tripOverrides in PUT /settings/me rename or hide one. place is the nearest town to the cover photo from the Quark's own place table; no third party is asked. home is tripHome from PUT /settings/me, null until set; suggestedHome is then where most photos were taken, for the caller to confirm, and there are no trips. homePlace names the town nearest home, or the suggestion, from the same table. enabled is false, with no trips, when the caller's photo map is off (GET /settings/photo-map). The same photos as GET /photos/locations are considered: archived, private and left-out folders are not.",
		Tags:        []string{"photos"},
		Response:    TripsResult{},
		Errors:      []int{500},
	},
	"GET /photos/trips/{id}": {
		Summary:     "Get a trip and its photos",
		Description: "Returns one trip as GET /photos/trips reports it, with photos, every photo on the trip oldest first, filled in. A trip that is not found, including every trip while the photo map is off or home is not set, is 404.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The day the trip started, YYYY-MM-DD"},
		},
		Response: Trip{},
		Errors:   []int{404, 500},
	},
	"GET /photos/locations": {
		Summary:     "List where photos were taken",
		Description: "Returns every photo the caller can read that has a GPS position in its EXIF data, for the Locations view's map, newest first. Positions come only from each photo's own EXIF, read by the library index; a photo with no position, or a 0,0 one, is never placed. total counts the caller's photos, located those placed, unlocated the rest, and pending those among the rest whose EXIF the index has not read yet. A photo the caller cannot read, has archived or put in the private collection, or keeps in a folder that does not feed Photos is neither placed nor counted. When the caller's photo map is off (GET /settings/photo-map) points is empty and every count is 0, as GET /photos/trips has no trips then.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Restrict to one device"},
		},
		Response: LocationsResult{},
		Errors:   []int{500},
	},
	"GET /photos/map-pack": {
		Summary:     "Get the installed offline map tile pack",
		Description: "Reports which offline map tile pack the Quark holds, the tiles GET /photos/map-tiles serves, so the Locations view can say when there is none and point an admin at Settings (#4278). installed is null when there is no pack; a tile tree put there by hand has an empty id and name. Reads the disk only, never the network. map_pack_changed events say when to fetch it again.",
		Tags:        []string{"photos"},
		Response:    MapPackStatus{},
		Errors:      []int{500},
	},
	"GET /photos/map-packs": {
		Summary:     "List the offline map tile packs an admin can install",
		Description: "Admin only. Fetches the map pack catalog, one pack per region with its size and version, and reports the installed pack beside it, so the app can offer an install, an update when the catalog's version differs, or a removal (#4278). The pack is chosen by region, never by where photos were taken. 503 when the catalog cannot be reached.",
		Tags:        []string{"photos"},
		Response:    listMapPacksResponse{},
		Errors:      []int{403, 500, 503},
	},
	"POST /photos/map-pack": {
		Summary:         "Install or update the offline map tile pack",
		Description:     "Admin only. Queues a job that downloads one region's pack from the catalog into the data directory and swaps it in for the installed one once its size and checksum match the catalog, so a failed or canceled download leaves the old pack in place (#4278). Installing the catalog's current version over an older one is the update. Its progress and outcome are on GET /jobs (kind map-pack-install), and map_pack_changed is published when it lands. 404 for a pack the catalog does not list, 503 when the catalog cannot be reached.",
		Tags:            []string{"photos"},
		Request:         installMapPackRequest{},
		RequestRequired: true,
		RequestDesc:     "The pack to install",
		Response:        installMapPackResponse{},
		ResponseStatus:  202,
		Errors:          []int{400, 403, 404, 500, 503},
	},
	"DELETE /photos/map-pack": {
		Summary:     "Remove the offline map tile pack",
		Description: "Admin only. Deletes the installed map tile pack to free its space; the Locations view then draws its markers over a blank background (#4278). Removing when there is none changes nothing. Publishes map_pack_changed and answers with the status, whose installed is then null.",
		Tags:        []string{"photos"},
		Response:    MapPackStatus{},
		Errors:      []int{403, 500},
	},
	"GET /photos/map-tiles/{z}/{x}/{y}": {
		Summary:     "Get a map tile",
		Description: "Serves one 256-pixel PNG tile of the Quark's own offline map tile pack, a z/x/y.png tree in the data directory, which the Locations view draws its map from by default so no third party learns which area is being looked at. A tile the pack does not hold, or a z/x/y that names no tile, is 404. The request names only the tile, never a photo or a photo's position.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "z", In: "path", Type: "integer", Required: true, Description: "Zoom level, 0 to 19"},
			{Name: "x", In: "path", Type: "integer", Required: true, Description: "Tile column"},
			{Name: "y", In: "path", Type: "integer", Required: true, Description: "Tile row, without the .png extension"},
		},
		ResponseType: "image/png",
		Errors:       []int{404, 500},
	},
	"GET /photos/metadata": {
		Summary:     "Get metadata for a single photo",
		Description: "Returns EXIF, with a location set or removed by hand through POST /photos/location in place of the file's and locationOverridden set, canEditLocation (whether the caller can write to the photo and so change its location), file info, the caller's own favorite state, archive and private marks and album membership, the capture date in use (a correction when one was made, with the original date beside it) and canEditDate (whether the caller may correct it), and, for a photo an edit was saved over, where its original is kept and, when that save was an adjust (POST /photos/edit/adjust or its batch) and nothing has written the photo since, the adjustments it rendered, as editAdjustments, for copying onto other photos (#4656). A motion photo, whose file holds a short video beside the still, carries motionVideo; its reason says why a video that cannot be played cannot. A photo carrying an HDR gain map has hdr set. A panorama or a 360 photo carries projection, read from its Photo Sphere XMP tags or, without them, a shape wider than 2.5:1. caption is the caption typed onto the photo in Quark and embeddedCaption the one its file carries, shown while caption is empty; both are the photo's, the same for every account. canEditCaption says whether the caller may change it, which needs write access. lensProfile carries the automatic lens correction matched from lensfun when the photo's camera, lens, and focal length match a profile (#4510).",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo file"},
		},
		Response: PhotoMetadataJSON{},
		Errors:   []int{400, 404, 500},
	},
	"GET /photos/motion-video": {
		Summary:     "Play the video embedded in a motion photo",
		Description: "Streams the short video an Android phone stores inside the same file as the still, read out of the photo as it is; the photo is never changed and nothing is transcoded. Honors Range requests, so a player can seek. The photo's metadata says whether it has one.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo file"},
		},
		ResponseType: "video/mp4",
		Responses: []serverutil.ResponseSpec{
			{Status: 206, Description: "Partial Content", ContentType: "video/mp4"},
		},
		Errors: []int{400, 404, 500},
	},
	"GET /photos/markup/signature": {
		Summary:     "Read the caller's saved signature",
		Description: "The signature the caller drew once for the markup editor's Signature tool (#4642): pen strokes in a box, its points in fractions of the box, with the box's width over its height and the line's width as a fraction of its long side. It is kept in a hidden file in the caller's home, so every client of the account sees the same one and no other account sees it. signature is null when the caller has not saved one. A placed signature is ordinary pen marks for POST /photos/edit/markup.",
		Tags:        []string{"photos"},
		Response:    markupSignatureResponse{},
		Errors:      []int{403, 500},
	},
	"PUT /photos/markup/signature": {
		Summary:         "Save the caller's signature",
		Description:     "Replaces the caller's saved signature (#4642) with 1 to 32 strokes and at most 4096 points, each from 0 to 1 in the box, a box from 0.1 to 10 times as wide as it is high, and a line width above 0 and at most 0.1 of the box's long side. Photos the old one was placed on keep it.",
		Tags:            []string{"photos"},
		Request:         Signature{},
		RequestRequired: true,
		RequestDesc:     "The signature",
		Response:        Signature{},
		Errors:          []int{400, 403, 413, 500},
	},
	"DELETE /photos/markup/signature": {
		Summary:        "Forget the caller's saved signature",
		Description:    "Removes the caller's saved signature (#4642), so the Signature tool asks for a new one. Photos it was placed on keep it: a placed signature is pen marks rendered into the file. Deleting when there is none is not an error.",
		Tags:           []string{"photos"},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{403, 500},
	},
	"GET /photos/presets": {
		Summary:     "List the caller's photo edit presets",
		Description: "A preset is a name and a set of light and color adjustments the caller saved from the editor (#4205). They are kept in a hidden file in the caller's home, so every client of the account sees the same ones and no other account sees them. Oldest first.",
		Tags:        []string{"photos"},
		Response:    listPhotoPresetsResponse{},
		Errors:      []int{403, 500},
	},
	"POST /photos/presets": {
		Summary:         "Save the editor's adjustments as a named preset",
		Description:     "Saves light and color adjustments, each from -1 to 1, with any levels and curves (#4536), color bands (#4537) and detail and effects (#4538), under a name of 1 to 64 characters that none of the caller's other presets has, ignoring case (#4205). Adjustments that are all 0 are 400. An account keeps at most 200 presets.",
		Tags:            []string{"photos"},
		Request:         createPhotoPresetRequest{},
		RequestRequired: true,
		RequestDesc:     "The name and the adjustments",
		ResponseStatus:  201,
		Response:        Preset{},
		Errors:          []int{400, 403, 409, 422, 500},
	},
	"DELETE /photos/presets/{id}": {
		Summary:     "Delete one of the caller's photo edit presets",
		Description: "Removes the preset (#4205). Photos it was applied to keep their edit: a saved edit is a rendered file, not a reference to the preset.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Preset ID"},
		},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{403, 404, 500},
	},
	"PATCH /photos/presets/{id}": {
		Summary:     "Rename one of the caller's photo edit presets",
		Description: "Gives the preset a name of 1 to 64 characters that none of the caller's other presets has, ignoring case (#4205). Its adjustments stay as they are.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Preset ID"},
		},
		Request:         renamePhotoPresetRequest{},
		RequestRequired: true,
		RequestDesc:     "The new name",
		Response:        Preset{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"GET /photos/private": {
		Summary:     "Whether the private photo collection is open",
		Description: "Reports whether the caller's private collection is unlocked on this session, and until when (#3499). It is locked on every other session, and after a restart.",
		Tags:        []string{"photos"},
		Response:    privateStatusResponse{},
		Errors:      []int{500},
	},
	"POST /photos/private/lock": {
		Summary:     "Close the private photo collection",
		Description: "Locks the caller's private collection on this session now, before its 10 minutes are up (#3499). Locking one that is already locked is not an error.",
		Tags:        []string{"photos"},
		Response:    privateStatusResponse{},
		Errors:      []int{500},
	},
	"POST /photos/private/unlock": {
		Summary:         "Open the private photo collection",
		Description:     "Re-checks the caller's password and opens their private collection on this session for 10 minutes (#3499): collection=private lists it, and its photos' thumbnails, metadata and downloads are served to the caller. It opens nothing for any other account or session. The attempt spends from the sign-in rate limit.",
		Tags:            []string{"photos"},
		Request:         unlockPrivateRequest{},
		RequestRequired: true,
		RequestDesc:     "The auth key the app derives from the password, as sign-in sends it",
		Response:        privateStatusResponse{},
		Errors:          []int{400, 403, 426, 429, 500},
	},
	"POST /photos/location": {
		Summary:         "Set, remove or revert where photos were taken",
		Description:     "Corrects the location of up to 1000 photos without touching their files (#4175). action set places every photo at latitude and longitude, rounded to 6 decimal places; remove records that they have no location, so it stays removed even though a file still holds GPS; revert drops the edit, so each file's own EXIF location applies again. The edit describes the photo, not the caller: GET /photos/metadata, GET /photos/locations and every account that can see the photo use it, and moving the photo keeps it while deleting the photo drops it. Every photo must be one the caller can write to, or the request answers 404 (cannot read) or 403 (read only) and changes nothing. A position outside ±90 and ±180 or at 0,0, an unknown action, no photos or more than 1000, or a file that is not a photo is a 400. Publishes one photos_changed event naming the photos.",
		Tags:            []string{"photos"},
		Request:         setPhotoLocationRequest{},
		RequestRequired: true,
		RequestDesc:     "The action, the photos, and for set the position",
		Errors:          []int{400, 403, 404, 500},
	},
	"PUT /photos/caption": {
		Summary:         "Save the caption of a photo",
		Description:     "Keeps a caption typed onto a photo (#4176), trimmed; a blank caption removes it, and the caption the file carries shows again. A caption belongs to the photo, not the account: everyone who can open the photo sees it, and saving needs write access on the photo. The file is never changed. At most 2000 characters.",
		Tags:            []string{"photos"},
		Request:         savePhotoCaptionRequest{},
		RequestRequired: true,
		RequestDesc:     "Caption request",
		Response:        PhotoCaptionJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"POST /photos/date": {
		Summary:         "Correct, shift or revert the capture date of photos",
		Description:     "Changes when one or more photos (at most 5000) count as taken, without touching their files (#4174). The correction is kept beside the photo and wins wherever a capture date is used: the Taken sort, month headers, albums, the map and exports. action set gives every photo takenAt, the first photo exactly and each later one a second more so they keep their order; shift moves each photo's date by shiftSeconds and keeps the gaps between them; zone says the photos were taken in offsetMinutes, keeping the moment and moving the clock time shown; revert drops the correction so the original date shows again; restore puts back previous from an earlier response, which is Undo. A photo with no date to shift is skipped with reason no_date. The date describes the photo, so everyone who can open it sees the correction, and every photo must be one the caller can write to: one the caller cannot read is a 404 and one it can only read is a 403, and either changes nothing. The changes land together or not at all. Publishes one photos_changed event naming the photos changed.",
		Tags:            []string{"photos"},
		Request:         adjustPhotoDatesRequest{},
		RequestRequired: true,
		RequestDesc:     "The action, its value and the photos",
		Response:        AdjustPhotoDatesJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"PUT /photos/key-frame": {
		Summary:     "Choose a Live Photo's key photo",
		Description: "Makes a frame of a Live Photo's motion the photo shown in its place (#4159): in its thumbnails, its preview, GET /photos/metadata's keyFrame and the photo listing's keyFrameVersion. The Quark decodes no video, so the client renders the frame at offsetMs and sends it as a JPEG, at most 4096 pixels on a side and 4 MiB, in a part named \"frame\". The photo and its clip are never changed, and a download is still the original. Needs read access: the choice of an account that can write the photo is the one everyone sees, and one that can only read it chooses for itself. A move or rename carries the choice, and a delete drops it.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo"},
			{Name: "offsetMs", In: "query", Type: "integer", Required: true, Description: "The frame's time in the clip, in milliseconds"},
			{Name: "frame", In: "formData", Type: "file", Required: true, Description: "The frame as a JPEG"},
		},
		Response: keyFrameResponse{},
		Errors:   []int{400, 404, 500, 503},
	},
	"DELETE /photos/key-frame": {
		Summary:     "Put a Live Photo back to the camera's still",
		Description: "Drops the key photo the caller chose (#4159). An account that can write the photo drops the shared choice too, so everyone sees the camera's still. One that can only read it keeps the still for itself even while a shared frame stands.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo"},
		},
		Errors: []int{400, 404, 500, 503},
	},
	"POST /photos/rotate": {
		Summary:         "Save the rotation for a photo",
		Description:     "Persists the viewer rotation (0/1/2/3 \u00d7 90\u00b0 CW) for a photo server-side. Needs write access on the photo.",
		Tags:            []string{"photos"},
		Request:         rotatePhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "Rotation request",
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /photos/storage": {
		Summary:     "Space used by photos and videos",
		Description: "Totals the space photos and videos the caller can read take on each drive, for the Photos storage view. Photos are what GET /photos lists; videos are every video in the same folders, a Live Photo's companion included. For an admin, accounts splits the same files by the account or group owning the folder each sits in, with an empty name for folders nobody owns; a non-admin gets no accounts. trash is what the caller can see in each drive's trash, counted apart. The biggest items are GET /photos with sort=size.",
		Tags:        []string{"photos"},
		Response:    storageUsageResponse{},
		Errors:      []int{500},
	},
	"GET /photos/kinds": {
		Summary:     "Count the library by media kind",
		Description: "How many of the caller's photos and videos are each kind of media, for the Media types views in Photos (#4178): videos (a video other than a Live Photo's companion), live (a Live Photo or motion photo), screenshots (by file name, a Screenshots folder, an iOS UserComment, or a PNG with no camera and a screen's shape), raw (a camera RAW file), panoramas (a panorama or 360 photo), selfies (an EXIF lens naming a front camera) and slow-motion (a video of 120 frames per second or more). Every kind is read from file names, types and headers, never pixels, and the headers are read once by the library index, so a count opens no file. It counts only what the caller can read, in the library the listing shows them: their folders setting and the collection parameter apply as they do on GET /photos, and videos count whatever includeVideos says. pending counts the files the index has not read yet; they count only under the kinds their name and type give them.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "collection", In: "query", Description: "Which photos to count: blank for the library, archived for the caller's archive, private for their private collection"},
			{Name: "under", In: "query", Description: "shared counts only the household's shared library, as GET /photos lists it (#4181)", Enum: []string{"shared"}},
		},
		Response: MediaKindCountsResponse{},
		Errors:   []int{400, 403, 500},
	},
	"GET /photos/timeline": {
		Summary:     "Count the photo library per month",
		Description: "How many photos each month holds, in the order GET /photos pages the same library, so a client can draw a timeline over the whole library and fetch only the page that holds a month (#4494). It takes the listing's own sort, order, serial, q, tag, favorite, kind, includeVideos, stacks and collection, and the month at offset n of the listing is the month these counts place n in. A photo counts in the month of the date its sort orders by, cut in the caller's calendar: utcOffset is their offset east of UTC in minutes. A stack's members count in the month of the first of them. Only the date sorts, added and taken, have months. takenFrom and takenTo narrow it as they narrow the listing.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial to filter by"},
			{Name: "sort", In: "query", Description: "Sort field: added (date added) or taken (date taken) (default added)"},
			{Name: "order", In: "query", Description: "Sort order: asc or desc (default desc)"},
			{Name: "includeVideos", In: "query", Type: "boolean", Description: "Count videos beside the photos (default false)"},
			{Name: "q", In: "query", Description: "Text to keep the photos whose file name, caption or tag of the caller's contains, ignoring case. Blank counts the whole library"},
			{Name: "collection", In: "query", Description: "Which photos to count: blank for the library, archived for the caller's archive, private for their private collection"},
			{Name: "stacks", In: "query", Type: "boolean", Description: "Keep each RAW+JPEG pair and burst together, as GET /photos?stacks=true lists them (default false)"},
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Description: "Count the photos carrying every one of these tags of the caller's; repeat it for more than one"},
			{Name: "favorite", In: "query", Type: "boolean", Description: "Count only the caller's favorites (default false)"},
			{Name: "kind", In: "query", Description: "Keep one kind of media (#4178). videos and slow-motion list videos whatever includeVideos says", Enum: []string{"videos", "live", "screenshots", "raw", "panoramas", "selfies", "slow-motion"}},
			{Name: "takenFrom", In: "query", Description: "RFC 3339 time: keep the photos taken at or after it, by their recorded capture date (#4830)"},
			{Name: "takenTo", In: "query", Description: "RFC 3339 time: keep the photos taken before it, by their recorded capture date (#4830)"},
			{Name: "under", In: "query", Description: "shared counts only the household's shared library, as GET /photos lists it (#4181)", Enum: []string{"shared"}},
			{Name: "utcOffset", In: "query", Type: "integer", Description: "The caller's offset east of UTC in minutes, within 14 hours (default 0)"},
		},
		Response: PhotoTimelineResponse{},
		Errors:   []int{400, 403, 404, 500},
	},
	"GET /photos/look-back": {
		Summary:     "Look back at photos from this day in earlier years",
		Description: "The caller's photos taken on this calendar day, or within three days of it, in earlier years (#3497): the most recent year first, the same day first within a year, then in the order they were taken, at most 300 with total counting every match. Each carries yearsAgo, how many years back its week is, and sameDay. It is date maths on the capture dates the Quark has already recorded: a photo whose date has not been read yet, and a video, never appear, and no file is opened to read one. Only the library is searched, never the caller's archive or private collection, and only photos the caller can read. Photos the caller dismissed (POST /photos/look-back/dismiss) are left out, and when the caller turned the look-back off (lookBackEnabled in /settings/me) enabled is false and photos is empty. It takes the listing's own serial, q, tag and favorite filters; favorite=true looks back at the caller's favorites only. On the 29th of February a year without one looks back to the 28th.",
		Tags:        []string{"photos"},
		Params: []serverutil.ParamSpec{
			{Name: "utcOffset", In: "query", Type: "integer", Description: "The caller's offset east of UTC in minutes, within 14 hours (default 0), which decides what today is and which day each photo was taken on"},
			{Name: "serial", In: "query", Description: "Device serial to filter by"},
			{Name: "q", In: "query", Description: "File name substring to keep, ignoring case"},
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Description: "Keep the photos carrying every one of these tags of the caller's; repeat it for more than one"},
			{Name: "favorite", In: "query", Type: "boolean", Description: "Keep only the caller's favorites (default false)"},
		},
		Response: LookBackResponse{},
		Errors:   []int{400, 404, 500},
	},
	"POST /photos/look-back/dismiss": {
		Summary:         "Dismiss a photo from the look-back",
		Description:     "Keeps one photo out of the caller's look-back (GET /photos/look-back) from now on. The dismissal is kept in the caller's settings as a short hash of the photo's drive and path, lookBackDismissed in /settings/me; past 500 the oldest makes way. A photo moved or renamed can come back. Needs read access on the photo.",
		Tags:            []string{"photos"},
		Request:         dismissLookBackPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo to dismiss",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 401, 404, 500},
	},
	"POST /photos/visibility": {
		Summary:         "Archive photos, or put them in the private collection",
		Description:     "Adds or removes one mark, archived or private, on up to 1000 photos or videos, for the caller alone (#3499). Nothing is deleted or moved: the files, their album items and every other account's view, an admin's included, stay as they are. An archived photo leaves the caller's library, month sections and photo search, and stays in the albums it is already in until the caller removes it there. A private photo leaves all of those and the caller's albums too, and its thumbnail, metadata and download answer 404 to the caller until they unlock the private collection with POST /photos/private/unlock. Putting a photo in the private collection never needs the unlock; taking one out does, and answers 403 while it is locked. Removing a mark restores exactly the visibility the photo had before it. Every photo must be one the caller can read, or the request answers 404 and marks nothing.",
		Tags:            []string{"photos"},
		Request:         markPhotoVisibilityRequest{},
		RequestRequired: true,
		RequestDesc:     "The mark, whether to add or remove it, and the photos",
		Errors:          []int{400, 403, 404, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/photos", r.listPhotos, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/timeline", r.getPhotoTimeline, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/kinds", r.countMediaKinds, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/look-back", r.getLookBack, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/look-back/dismiss", r.dismissLookBackPhoto, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/metadata", r.getMetadata, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/motion-video", r.getMotionVideo, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/rotate", r.rotatePhoto, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/location", r.setPhotoLocation, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/photos/caption", r.savePhotoCaption, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/date", r.adjustPhotoDates, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/photos/key-frame", r.saveKeyFrame, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/photos/key-frame", r.resetKeyFrame, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/copy", r.copyPhoto, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit", r.savePhotoEdit, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust", r.savePhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust/preview", r.previewPhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/adjust/auto", r.autoPhotoAdjustments, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/geometry", r.savePhotoGeometry, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/geometry/preview", r.previewPhotoGeometry, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/edit/raw-develop", r.getRawDevelop, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/photos/edit/raw-develop", r.saveRawDevelopRecipe, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/raw-develop/preview", r.previewRawDevelop, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/raw-develop/auto", r.autoRawDevelop, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/raw-develop/export", r.exportRawDevelop, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/retouch", r.savePhotoRetouch, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/edit/markup", r.savePhotoMarkup, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/markup/signature", r.getMarkupSignature, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/photos/markup/signature", r.saveMarkupSignature, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/photos/markup/signature", r.deleteMarkupSignature, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/edit/markup", r.getPhotoMarkup, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/edit/markup/base", r.getPhotoMarkupBase, serverutil.WithQueryToken()),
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
		serverutil.ApiRoute("GET", "/photos/cleanup", r.listCleanup, serverutil.WithQueryToken()),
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
		serverutil.ApiRoute("GET", "/photos/trips", r.listTrips, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/trips/:id", r.getTrip, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/map-tiles/:z/:x/:y", r.getMapTile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/photos/map-pack", r.getMapPack, serverutil.WithQueryToken()),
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
		serverutil.ApiRoute("GET", "/photos/map-packs", r.listMapPacks, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/photos/map-pack", r.installMapPack, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/photos/map-pack", r.removeMapPack, serverutil.WithQueryToken()),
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
	DestDir     string      `json:"destDir"`
	Adjustments Adjustments `json:"adjustments"`
}

// previewPhotoAdjustmentsRequest asks for a small adjusted copy of a photo.
type previewPhotoAdjustmentsRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// MaxSide is the preview's long side at most, in pixels. 0 is 1280; it
	// is held to 2048.
	MaxSide     int         `json:"maxSide" minimum:"0" maximum:"2048"`
	Adjustments Adjustments `json:"adjustments"`
}

// autoPhotoAdjustmentsRequest asks for a photo's auto-fix adjustments.
type autoPhotoAdjustmentsRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
}

// autoPhotoAdjustmentsResponse is the adjustments auto-fix chose: levels
// only, every slider 0.
type autoPhotoAdjustmentsResponse struct {
	Adjustments Adjustments `json:"adjustments"`
}

// savePhotoGeometryRequest is a perspective and lens correction to render on
// the Quark and finish as mode says.
type savePhotoGeometryRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Mode is replace or copy, as for POST /photos/edit.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// DestDir is, with mode copy, the folder the copy goes to.
	DestDir  string   `json:"destDir"`
	Geometry Geometry `json:"geometry"`
}

// previewPhotoGeometryRequest asks for a small corrected copy of a photo.
type previewPhotoGeometryRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// MaxSide is the preview's long side at most, in pixels. 0 is 1280; it
	// is held to 2048.
	MaxSide  int      `json:"maxSide" minimum:"0" maximum:"2048"`
	Geometry Geometry `json:"geometry"`
}

// savePhotoMarkupRequest is a markup edit to render on the Quark and finish
// as mode says.
type savePhotoMarkupRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Mode is replace or copy, as for POST /photos/edit.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// DestDir is, with mode copy, the folder the copy goes to.
	DestDir string `json:"destDir"`
	Markup  Markup `json:"markup"`
}

// photoMarkupResponse is the marks kept on a photo (#4644).
type photoMarkupResponse struct {
	// Marks are the kept marks in order, empty when the photo carries none.
	Marks []MarkupMark `json:"marks"`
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
func (e retouchEdit) toRetouch() Retouch {
	regions := make([]Region, len(e.Regions))
	for i, r := range e.Regions {
		points := make([]RetouchPoint, len(r.Points))
		for j, p := range r.Points {
			points[j] = RetouchPoint(p)
		}
		regions[i] = Region{
			Effect: Effect(r.Effect), Shape: Shape(r.Shape),
			Points: points, Strength: r.Strength,
		}
		if r.Brush != nil {
			regions[i].Brush = &Brush{Size: r.Brush.Size, Hardness: r.Brush.Hardness, Opacity: r.Brush.Opacity}
		}
		if r.Offset != nil {
			regions[i].Offset = &RetouchPoint{X: r.Offset.X, Y: r.Offset.Y}
		}
	}
	return Retouch{Regions: regions}
}

// applyPhotoAdjustmentsRequest applies one set of adjustments, usually a
// preset's, to many photos as one job.
type applyPhotoAdjustmentsRequest struct {
	Photos []ApplyPhoto `json:"photos" binding:"required"`
	// Mode is replace, over each photo with its original kept, or copy.
	Mode editMode `json:"mode" binding:"required" enum:"replace,copy"`
	// PresetName names the job in the jobs list.
	PresetName  string      `json:"presetName"`
	Adjustments Adjustments `json:"adjustments"`
}

// applyPhotoAdjustmentsResponse is the job queued.
type applyPhotoAdjustmentsResponse struct {
	JobID int64 `json:"jobId"`
}

// markupSignatureResponse is the caller's saved signature, null when they have
// none.
type markupSignatureResponse struct {
	Signature *Signature `json:"signature"`
}

// listPhotoPresetsResponse is the caller's presets, oldest first.
type listPhotoPresetsResponse struct {
	Presets []Preset `json:"presets"`
}

// createPhotoPresetRequest saves a new preset.
type createPhotoPresetRequest struct {
	Name        string      `json:"name" binding:"required"`
	Adjustments Adjustments `json:"adjustments"`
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

type setPhotoLocationRequest struct {
	// Action is "set", "remove" or "revert".
	Action string                 `json:"action" binding:"required"`
	Photos []visibilityutil.Photo `json:"photos" binding:"required"`
	// Latitude and Longitude are the position for set, ignored otherwise.
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
}

type savePhotoCaptionRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
	// Caption is the text to keep; blank removes the typed caption.
	Caption string `json:"caption"`
}

type knownHashesRequest struct {
	// Hashes are SHA-256 content hashes in lowercase hex, at most 1000.
	Hashes []string `json:"hashes" binding:"required"`
}

type knownHashesResponse struct {
	// Known is the subset of the hashes asked about that are safely stored on
	// an online drive and readable by the account.
	Known []string `json:"known"`
	// Unavailable lists hashes stored for readable files on currently unplugged
	// external drives.
	Unavailable []string `json:"unavailable"`
	// IndexComplete is true when no background hash index pass is running or
	// paused.
	IndexComplete bool `json:"indexComplete"`
	// HashEpoch is the monotonic photo library hash epoch.
	HashEpoch int64 `json:"hashEpoch"`
}

type backupLibrary struct {
	// Access is full, limited, denied, or unsupported.
	Access string `json:"access,omitempty"`
	// Count is how many photos and videos the device's library holds.
	Count int64 `json:"count"`
	// SafeCount is how many items on the device the Quark confirmed safe.
	SafeCount *int64 `json:"safeCount,omitempty"`
	// PendingCount is how many items on the device are not yet on the Quark.
	PendingCount *int64 `json:"pendingCount,omitempty"`
	// FailedCount is how many items failed to back up.
	FailedCount *int64 `json:"failedCount,omitempty"`
	// WaitingICloudCount is how many items are only in iCloud.
	WaitingICloudCount *int64 `json:"waitingICloudCount,omitempty"`
	// RemovedOnQuarkCount is how many previously backed-up items were deleted
	// on the Quark.
	RemovedOnQuarkCount *int64 `json:"removedOnQuarkCount,omitempty"`
	// NewestAt is when the newest of them was made; absent for an empty library.
	NewestAt *time.Time `json:"newestAt,omitempty"`
	// NewestSafeAt is the newest capture date confirmed safe on the Quark.
	NewestSafeAt *time.Time `json:"newestSafeAt,omitempty"`
	// CheckedAt is when the device said so, by the Quark's clock. Ignored in a request.
	CheckedAt *time.Time `json:"checkedAt,omitempty"`
}

type backupDevice struct {
	// ID is the id the app made up and keeps on the device.
	ID string `json:"id"`
	// Label is the user-chosen name for the device, when set.
	Label string `json:"label,omitempty"`
	// Platform is android, ios, linux, macos, web or windows.
	Platform string `json:"platform"`
	// BackupEnabled reports whether automatic phone backup is turned on.
	BackupEnabled bool `json:"backupEnabled"`
	// TargetSerial is the chosen storage device serial, empty for built-in storage.
	TargetSerial string `json:"targetSerial,omitempty"`
	// TargetDriveOnline reports whether TargetSerial is currently mounted.
	TargetDriveOnline bool `json:"targetDriveOnline"`
	// PhotoCount is how many photos the device copied that are still on the Quark.
	PhotoCount int64 `json:"photoCount"`
	// DeletedSinceReport is how many uploaded photos from this device were
	// deleted on the Quark after its last library report.
	DeletedSinceReport int64 `json:"deletedSinceReport"`
	// LastUploadAt is when the device last copied a photo; absent until it has.
	LastUploadAt *time.Time `json:"lastUploadAt,omitempty"`
	// LastFinishedAt is when a full backup run last finished on this device.
	LastFinishedAt *time.Time `json:"lastFinishedAt,omitempty"`
	// NewestTakenAt is the latest capture date among the copied photos, as the
	// photo's own data spells it, with no time zone; absent while none is read.
	NewestTakenAt *time.Time `json:"newestTakenAt,omitempty"`
	// Library is what the device last said its photo library held; absent
	// for a device that cannot read it.
	Library *backupLibrary `json:"library,omitempty"`
}

type listBackupDevicesResponse struct {
	Library *BackupLibrarySummary `json:"library,omitempty"`
	Devices []backupDevice        `json:"devices"`
}

type reportBackupLibraryRequest struct {
	Platform string `json:"platform" binding:"required"`
	// Label optionally sets the user-chosen phone name.
	Label *string `json:"label,omitempty"`
	// BackupEnabled optionally sets whether automatic phone backup is on.
	BackupEnabled *bool `json:"backupEnabled,omitempty"`
	// TargetSerial optionally sets the chosen target storage serial.
	TargetSerial *string `json:"targetSerial,omitempty"`
	// LastFinishedAt optionally records when the last full backup finished.
	LastFinishedAt *time.Time `json:"lastFinishedAt,omitempty"`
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
	Drives []MediaUsage `json:"drives"`
	// Accounts splits the totals by folder owner, for an admin only.
	Accounts []AccountMediaUsage `json:"accounts,omitempty"`
	// Trash is what the caller can see in each drive's trash.
	Trash []TrashUsage `json:"trash"`
}

// normRect is a rectangle in fractions, 0 to 1, of what it lies in.
type normRect struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
	W float64 `json:"w"`
	H float64 `json:"h"`
}

// montagePhotoRequest names one library photo.
type montagePhotoRequest struct {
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
	Photos       []montagePhotoRequest `json:"photos"       binding:"required,dive"`
	FrameDelayMs int                   `json:"frameDelayMs" binding:"required"`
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
	Skipped []montagePhotoRequest `json:"skipped"`
}

type exportPhotosRequest struct {
	Photos  []ExportTarget `json:"photos" binding:"required"`
	Options Options        `json:"options"`
	// Folder is where the exports go. Absent puts each beside its photo.
	Folder *Folder `json:"folder"`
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

// errBodyTooLarge is the 413 a JSON body over its limit gets.
var errBodyTooLarge = errors.New("request body is too large")

// checkEditAccess checks that the caller may finish an edit of the photo at
// relPath in mode, and returns their access and their view of the library,
// or the response that refuses them. See checkEditOf for the rules.
func (r *router) checkEditAccess(c *gin.Context, serial, relPath string, mode editMode, destDir string) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	access, view, refused := r.loadEditAccess(c, mode)
	if refused != nil {
		return access, view, refused
	}
	return access, view, checkEditOf(access, view, serial, relPath, mode, destDir)
}

// loadEditAccess reads the caller's access and their view of the library
// once, for checkEditOf to check one photo or many against.
func (r *router) loadEditAccess(c *gin.Context, mode editMode) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	if mode != editModeReplace && mode != editModeCopy {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.BadRequest(fmt.Errorf("mode must be %s or %s", editModeReplace, editModeCopy))
	}
	return apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
}

// checkEditOf answers the response that refuses an edit of the photo at
// relPath in mode, or nil. A save over the photo changes the file, so it
// needs write on it. A copy reads the photo and writes beside it or into
// destDir (#1904). A private photo behind a locked collection is 404.
func checkEditOf(access accessutil.Access, view visibilityutil.View, serial, relPath string, mode editMode, destDir string) *serverutil.Response {
	required, writes := accessutil.Write, relPath
	if mode == editModeCopy {
		required = accessutil.Read
		if writes = destDir; writes == "" {
			writes = path.Dir(accessutil.Canonical(relPath))
		}
	}
	check := access.Check(serial, relPath, required)
	if !check.Readable || !view.Servable(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if !check.Allowed || !access.Check(serial, writes, accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	return nil
}

// recordCopy makes the caller the owner of a copy saved from the photo at
// from, and gives it the caller's marks on that photo. The copy landed under
// a name nothing had, so its owner row never lands on an existing file.
func (r *router) recordCopy(c *gin.Context, access accessutil.Access, view visibilityutil.View, serial, from, to string) {
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, to)
	r.carryMarks(c, view, serial, from, serial, to)
}

// acquireDecode takes an IO semaphore Decode slot for rendering an edit, a
// collage or an animation, each of which decodes whole photos, so a burst of previews queues rather than holding
// many decoded photos at once. It answers 503 when no slot frees up in time;
// otherwise the caller calls release when done.
func (r *router) acquireDecode(c *gin.Context) (release func(), busy *serverutil.Response) {
	sem := r.deps.IOSemaphore.For(iosemutil.Decode)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		slog.Warn("photos: IO semaphore timed out", "available", sem.Available(), "cap", sem.Cap())
		c.Header("Retry-After", "5")
		return nil, serverutil.NewResponse().WithStatusCode(http.StatusServiceUnavailable).
			WithError(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

// accountOwner is the signed-in caller's username and the internal drive their
// home is on, or the response that refuses the request. Presets and a saved
// signature belong to an account, so a request without one has none.
func (r *router) accountOwner(c *gin.Context) (vfs.VFS, string, *serverutil.Response) {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return nil, "", serverutil.Forbidden(errors.New("this belongs to an account"))
	}
	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return nil, "", serverutil.InternalServerError(err)
	}
	return files, username, nil
}

// servableView reads the caller's archive and private marks (#3499) and
// answers 404, as for a photo they cannot read, when the photo is their own
// private one and their private collection is locked. Another account's marks
// never come into it, so an admin who did not mark a photo is served it.
func (r *router) servableView(c *gin.Context, serial, relPath string) (visibilityutil.View, *serverutil.Response) {
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return view, resp
	}
	if !view.Servable(serial, relPath) {
		return view, serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	return view, nil
}

// carryMarks gives a new copy of a photo the caller's own marks on the photo
// it was made from, so a copy of a private photo is private too. Source and
// destination serials may differ when exporting to another drive. A failure is
// logged: the copy is made, and the caller can still mark it.
func (r *router) carryMarks(c *gin.Context, view visibilityutil.View, fromSerial, from, toSerial, to string) {
	if r.deps.Database == nil {
		return
	}
	userID := apiutil.OptionalCallerID(c)
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: view.Archived(fromSerial, from),
		visibilityutil.StatePrivate:  view.Private(fromSerial, from),
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: toSerial, RelPath: to}},
		}); err != nil {
			slog.Error("photos: could not carry a mark to a copy", "state", state, "path", to, "err", err)
		}
	}
}

// privateStatus is the status a session whose unlock ends at until reports;
// the zero time is locked.
func privateStatus(until time.Time) privateStatusResponse {
	if until.IsZero() {
		return privateStatusResponse{}
	}
	until = until.UTC()
	return privateStatusResponse{Unlocked: true, ExpiresAt: &until}
}

// callerPhotoFolders is the signed-in caller's choice of folders that feed
// Photos (#4172). With no database or no account, nothing is filtered.
func callerPhotoFolders(c *gin.Context, queries db.Querier) (*FolderFilter, error) {
	userID := apiutil.OptionalCallerID(c)
	if queries == nil || userID == 0 {
		return nil, nil
	}
	result, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: userID})
	if err != nil {
		return nil, err
	}
	return result.Settings.PhotoFolders, nil
}

// checkMontageAccess loads the caller's access and checks it for a collage
// or an animation of sources saved in destDir: read on every photo, and
// write on the folder it goes in, on the first photo's device. A photo the
// caller may not see, including their own private photo while the private
// collection is locked, is 404, the same as one that does not exist. The
// returned view is what carryMontageMarks applies to the saved file.
func (r *router) checkMontageAccess(c *gin.Context, sources []MontageSource, destDir string) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	var view visibilityutil.View
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return access, view, resp
	}
	if len(sources) == 0 {
		return access, view, serverutil.BadRequest(errors.New("no photos"))
	}
	view, resp = apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return access, view, resp
	}
	for _, src := range sources {
		if !access.Check(src.Serial, src.RelPath, accessutil.Read).Readable ||
			!view.Servable(src.Serial, src.RelPath) {
			return access, view, serverutil.NotFound(apiutil.ErrPhotoNotFound)
		}
	}
	if destDir == "" {
		destDir = path.Dir(accessutil.Canonical(sources[0].RelPath))
	}
	if !access.Check(sources[0].Serial, destDir, accessutil.Write).Allowed {
		return access, view, serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	return access, view, nil
}

// carryMontageMarks gives a saved collage or animation the caller's marks on
// its sources, so a private or archived photo does not come out unmarked.
// Sources may sit on another device from the result. A failure is logged:
// the file is saved, and the caller can still mark it.
func (r *router) carryMontageMarks(c *gin.Context, view visibilityutil.View, sources []MontageSource, toSerial, toPath string) {
	userID := apiutil.OptionalCallerID(c)
	if userID == 0 || r.deps.Database == nil {
		return
	}
	archived, private := false, false
	for _, src := range sources {
		archived = archived || view.Archived(src.Serial, src.RelPath)
		private = private || view.Private(src.Serial, src.RelPath)
	}
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: archived,
		visibilityutil.StatePrivate:  private,
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: toSerial, RelPath: toPath}},
		}); err != nil {
			slog.Error("photos: could not carry a mark to a montage", "state", state, "path", toPath, "err", err)
		}
	}
}

// montageOk is the response for a saved collage or animation.
func montageOk(serial, relPath string, skipped []MontageSource) *serverutil.Response {
	resp := montageResponse{Serial: serial, RelPath: relPath, Skipped: make([]montagePhotoRequest, len(skipped))}
	for i, s := range skipped {
		resp.Skipped[i] = montagePhotoRequest(s)
	}
	return serverutil.Ok().WithData(resp)
}

// parseHexColor reads "#rrggbb" as an opaque color; empty is white.
func parseHexColor(s string) (color.RGBA, error) {
	if s == "" {
		return color.RGBA{R: 0xff, G: 0xff, B: 0xff, A: 0xff}, nil
	}
	var r, g, b uint8
	if len(s) != 7 || s[0] != '#' {
		return color.RGBA{}, fmt.Errorf("borderColor %q is not #rrggbb", s)
	}
	if _, err := fmt.Sscanf(s[1:], "%02x%02x%02x", &r, &g, &b); err != nil {
		return color.RGBA{}, fmt.Errorf("borderColor %q is not #rrggbb", s)
	}
	return color.RGBA{R: r, G: g, B: b, A: 0xff}, nil
}

// norm is the rectangle as photoutil takes it.
func (r normRect) norm() NormRect {
	return NormRect(r)
}

// photoExportError unwraps joined export sentinels so the client reads their
// clean copy, delegating every status mapping to serverutil.ErrorResponse.
func photoExportError(err error) *serverutil.Response {
	for _, sentinel := range []error{
		ErrPhotoNotFound,
		ErrFolderNotFound,
		ErrNotAnImage,
		ErrFormatUnavailable,
	} {
		if errors.Is(err, sentinel) {
			return serverutil.ErrorResponse(sentinel)
		}
	}
	return serverutil.ErrorResponse(err)
}

// libraryParams reads what GET /photos and GET /photos/timeline share: the
// caller's access, collection, folders and view of the library, and the
// serial, sort, order, q, includeVideos, stacks, kind and under query parameters. It
// leaves Offset and Limit to the listing. The response it returns instead
// refuses an unknown collection, media kind or under.
func (r *router) libraryParams(c *gin.Context) (ListPhotosParams, *serverutil.Response) {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return ListPhotosParams{}, resp
	}
	collection, err := visibilityutil.ParseCollection(c.Query("collection"))
	if err != nil {
		return ListPhotosParams{}, serverutil.BadRequest(err)
	}
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return ListPhotosParams{}, resp
	}
	// Capture dates are read from the database, and recorded there as the
	// listing reads them; without one, the taken sort falls back to the date
	// added.
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	folders, err := callerPhotoFolders(c, queries)
	if err != nil {
		return ListPhotosParams{}, serverutil.InternalServerError(err)
	}
	under := c.Query("under")
	if under != "" && under != UnderShared {
		return ListPhotosParams{}, serverutil.BadRequest(fmt.Errorf("unknown under %q", under))
	}
	var shared SharedLibrary
	if queries != nil {
		if shared, err = LoadSharedLibrary(c.Request.Context(), queries, access); err != nil {
			return ListPhotosParams{}, serverutil.InternalServerError(err)
		}
	}
	// A member sees every photo in the shared library, whatever folders they
	// chose for their own Photos.
	if under == UnderShared {
		folders = nil
	}
	keep, resp := r.libraryFilter(c, access)
	if resp != nil {
		return ListPhotosParams{}, resp
	}
	kind, ok := ParseMediaKind(c.Query("kind"))
	if !ok {
		return ListPhotosParams{}, serverutil.BadRequest(fmt.Errorf("unknown media kind %q", c.Query("kind")))
	}
	takenFrom, takenTo, err := ParseTakenRange(c.Query("takenFrom"), c.Query("takenTo"))
	if err != nil {
		return ListPhotosParams{}, serverutil.BadRequest(err)
	}
	return ListPhotosParams{
		TakenFrom: takenFrom,
		TakenTo:   takenTo,
		Ctx:       c.Request.Context(),
		Registry:  r.deps.VFSRegistry,
		Serial:    c.Query("serial"),
		Access:    access,
		Sort:      ParseSort(c.Query("sort")),
		Order:     ParseOrder(c.Query("order")),
		Query:     c.Query("q"),
		// Opt-in, so an app that only opens images never lists a video.
		IncludeVideos: c.Query("includeVideos") == "true",
		Stacks:        c.Query("stacks") == "true",
		Queries:       queries,
		Index:         r.deps.FileIndex,
		Visibility:    view,
		Collection:    collection,
		Folders:       folders,
		SharedLibrary: shared,
		SharedOnly:    under == UnderShared,
		Keep:          keep,
		Kind:          kind,
	}, nil
}

// libraryFilter reads the tag and favorite query parameters (#4551) into the
// Keep a listing narrows itself by, or nil when neither was given. The
// listing applies it after its access check, so it never widens what the
// caller sees. A tag id that is not the caller's is a 404.
func (r *router) libraryFilter(c *gin.Context, access accessutil.Access) (func(PhotoSummary) bool, *serverutil.Response) {
	ids, err := ParseTagIDs(c.QueryArray("tag"))
	if err != nil {
		return nil, serverutil.NotFound(err)
	}
	filter, err := Filter(FilterParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   access.Principal().UserID,
		TagIDs:   ids,
		Favorite: c.Query("favorite") == "true",
	})
	if errors.Is(err, ErrNotFound) {
		return nil, serverutil.NotFound(err)
	}
	if err != nil {
		return nil, serverutil.InternalServerError(err)
	}
	if filter.Keep == nil {
		return nil, nil
	}
	return func(p PhotoSummary) bool { return filter.Keep(p.Serial, p.RelPath) }, nil
}

// adjustPhotoDatesRequest is the body of POST /photos/date.
type adjustPhotoDatesRequest struct {
	// Action is set, shift, zone, revert or restore.
	Action string `json:"action" binding:"required" enum:"set,shift,zone,revert,restore"`
	// Photos are the photos to change; restore reads Previous instead.
	Photos []PhotoRef `json:"photos"`
	// TakenAt is, for set, the date in RFC 3339 with the zone the photos
	// were taken in: "1994-07-01T12:00:00+02:00".
	TakenAt string `json:"takenAt"`
	// ShiftSeconds is, for shift, how far to move each date.
	ShiftSeconds int64 `json:"shiftSeconds"`
	// OffsetMinutes is, for zone, the time zone the photos were taken in,
	// minutes east of UTC.
	OffsetMinutes int `json:"offsetMinutes" minimum:"-840" maximum:"840"`
	// Previous is, for restore, the previous list a response returned.
	Previous []PhotoDateEditJSON `json:"previous"`
}

// PhotoDateJSON is a corrected capture date.
type PhotoDateJSON struct {
	// TakenAt is RFC 3339 in the zone the photo was taken in, or UTC.
	TakenAt string `json:"takenAt"`
	// OffsetMinutes is the zone, minutes east of UTC; absent when unknown.
	OffsetMinutes *int `json:"offsetMinutes,omitempty"`
}

// PhotoDateEditJSON is one photo's correction before a change; a null edit
// is no correction.
type PhotoDateEditJSON struct {
	Serial  string         `json:"serial"`
	RelPath string         `json:"relPath"`
	Edit    *PhotoDateJSON `json:"edit"`
}

// SkippedPhotoJSON is a photo a date change left alone, and why: no_date
// for a photo with no date to shift.
type SkippedPhotoJSON struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	Reason  string `json:"reason" enum:"no_date"`
}

// AdjustPhotoDatesJSON is the response of POST /photos/date.
type AdjustPhotoDatesJSON struct {
	// Changed is how many photos now carry a different date.
	Changed int `json:"changed"`
	// Skipped are the photos left as they were.
	Skipped []SkippedPhotoJSON `json:"skipped"`
	// Previous, sent back with action restore, undoes this change.
	Previous []PhotoDateEditJSON `json:"previous"`
}
