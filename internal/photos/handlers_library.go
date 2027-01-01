package photos

import (
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log/slog"
	"net/http"
	"path"
	"path/filepath"
	"strconv"
	"time"
)

// PaginatedPhotosResponse wraps a page of photos with pagination metadata.
type PaginatedPhotosResponse struct {
	Photos []PhotoListing `json:"photos"`
	Total  int            `json:"total"`
	Offset int            `json:"offset"`
	Limit  int            `json:"limit"`
	// PendingDates counts the photos whose capture date has still not been
	// read, under sort=taken only. They sort by their date added until a later
	// listing reads them, so a client lists again while it is above zero
	// (#3356).
	PendingDates int `json:"pendingDates,omitempty"`
	// FolderFilter is set when the caller's photo folders setting leaves
	// some folders out of the listing (#4172), so a client can say why a
	// photo in Files is not here.
	FolderFilter bool `json:"folderFilter,omitempty"`
}

// PhotoListing is one photo or video of a listing page: its summary and its
// saved rotation in quarter turns and, for a Live Photo showing a frame of its
// motion, that key photo's version (#4159). With the mtime, they are the
// thumbnail version a client puts in the thumbnail URL's v, so the URL
// changes when the photo is rotated or given a new key photo (#4217).
type PhotoListing struct {
	PhotoSummary
	RotationQuarters  int64  `json:"rotationQuarters,omitempty"`
	KeyFrameVersion   string `json:"keyFrameVersion,omitempty"`
	RawDevelopVersion string `json:"rawDevelopVersion,omitempty"`
}

func (r *router) listPhotos(c *gin.Context) *serverutil.Response {
	params, resp := r.libraryParams(c)
	if resp != nil {
		return resp
	}
	params.AddedSince = ParseAddedWithinDays(c.Query("addedWithinDays"), time.Now())
	params.Offset, params.Limit = ParsePagination(c.Query("offset"), c.Query("limit"))
	result, err := ListPhotos(params)
	if errors.Is(err, visibilityutil.ErrLocked) {
		return serverutil.Forbidden(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	photos := make([]PhotoListing, len(result.Photos))
	for i, photo := range result.Photos {
		photos[i].PhotoSummary = photo
		if !photo.IsVideo && IsRawFile(photo.RelPath) {
			if fsys, fsErr := vfs.FilesFS(r.deps.VFSRegistry, photo.Serial); fsErr == nil {
				if state, recErr := r.deps.PhotoEdits.ReadRawDevelop(c.Request.Context(), fsys, photo.RelPath); recErr == nil && state.HasRecipe {
					photos[i].RawDevelopVersion = state.Recipe.Version()
				}
			}
		}
		if params.Queries == nil {
			continue
		}
		rotation, err := Rotation(RotationParams{
			Ctx:     c.Request.Context(),
			Queries: params.Queries,
			Serial:  photo.Serial,
			RelPath: photo.RelPath,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		photos[i].RotationQuarters = rotation
		if !photo.HasLiveVideo || photo.IsVideo {
			continue
		}
		keyFrame, found, err := GetKeyFrame(GetKeyFrameParams{
			Ctx:     c.Request.Context(),
			Queries: params.Queries,
			UserID:  params.Access.Principal().UserID,
			Serial:  photo.Serial,
			RelPath: photo.RelPath,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		if found && keyFrame.HasImage {
			photos[i].KeyFrameVersion = keyFrame.Version
		}
	}

	return serverutil.Ok().WithData(PaginatedPhotosResponse{
		Photos:       photos,
		Total:        result.Total,
		Offset:       result.Offset,
		Limit:        result.Limit,
		PendingDates: result.PendingDates,
		FolderFilter: params.Folders.Active(),
	})
}

// PhotoTimelineResponse is the library's months, in the order GET /photos
// pages it, with how many photos each holds.
type PhotoTimelineResponse struct {
	Months []TimelineMonth `json:"months"`
	Total  int             `json:"total"`
	// PendingDates counts the photos whose capture date has still not been
	// read, under sort=taken only. They count under their date added until
	// a later request reads them, as they sort in GET /photos.
	PendingDates int `json:"pendingDates,omitempty"`
}

func (r *router) getPhotoTimeline(c *gin.Context) *serverutil.Response {
	// ParseSort reads anything it does not know as added, which would count
	// a name sort's library by date.
	if raw := c.Query("sort"); raw != "" && raw != SortAdded && raw != SortTaken {
		return serverutil.BadRequest(ErrTimelineNeedsDateSort)
	}
	offset := 0
	if raw := c.Query("utcOffset"); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil {
			return serverutil.BadRequest(fmt.Errorf("%w: %q", ErrInvalidUTCOffset, raw))
		}
		offset = parsed
	}

	library, resp := r.libraryParams(c)
	if resp != nil {
		return resp
	}
	result, err := PhotoTimeline(PhotoTimelineParams{Library: library, UTCOffsetMinutes: offset})
	switch {
	case errors.Is(err, visibilityutil.ErrLocked):
		return serverutil.Forbidden(err)
	case errors.Is(err, ErrTimelineNeedsDateSort), errors.Is(err, ErrInvalidUTCOffset):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(PhotoTimelineResponse(result))
}

// PhotoMetadataJSON is the full metadata response for a single photo.
type PhotoMetadataJSON struct {
	FileName         string       `json:"fileName"`
	FileSize         int64        `json:"fileSize"`
	MTime            int64        `json:"mtime"`
	Width            int          `json:"width"`
	Height           int          `json:"height"`
	RotationQuarters int64        `json:"rotationQuarters"`
	IsFavorite       bool         `json:"isFavorite"`
	Exif             *ExifSummary `json:"exif,omitempty"`
	// LocationOverridden is true when exif's location was set or removed by
	// hand with POST /photos/location rather than read from the file.
	LocationOverridden bool `json:"locationOverridden,omitempty"`
	// CanEditLocation is whether the caller may set, remove or revert the
	// photo's location: they can write to it.
	CanEditLocation bool `json:"canEditLocation"`
	// Date is the capture date in use, a person's correction when there is
	// one, with the camera's own beside it. Absent for a photo with neither.
	Date *TakenDateInfo `json:"date,omitempty"`
	// CanEditDate says the caller may correct the date with POST
	// /photos/date: they can write to the photo's folder.
	CanEditDate        bool       `json:"canEditDate"`
	Albums             []AlbumRef `json:"albums"`
	LivePhotoVideoPath string     `json:"livePhotoVideoPath,omitempty"`
	// OriginalPath is set once an edit has been saved over the photo: the
	// path, on the same device, of the file it held before. It downloads
	// through GET /files/download, and POST /photos/edit/revert puts it back.
	OriginalPath string `json:"originalPath,omitempty"`
	// EditAdjustments are the light and color adjustments, as POST
	// /photos/edit/adjust takes them, that the save over the photo rendered
	// from its original (#4656), so its edits can be copied onto other
	// photos. Absent unless an adjust save kept the original and nothing has
	// written the photo since.
	EditAdjustments *Adjustments `json:"editAdjustments,omitempty"`
	// MotionVideo is the video embedded in the photo's own file, played from
	// GET /photos/motion-video. Absent for a photo with none.
	MotionVideo *MotionVideoInfo `json:"motionVideo,omitempty"`
	// HDR is true for a photo carrying a gain map (Ultra HDR, Apple's HDR
	// gain map, ISO 21496-1), which an HDR screen shows brighter highlights
	// with. The original from GET /files/download keeps it.
	HDR bool `json:"hdr,omitempty"`
	// Archived and Private are the caller's own marks on the photo (#3499).
	// Another account's marks are never reported.
	Archived bool `json:"archived"`
	Private  bool `json:"private"`
	// Projection marks a panorama or a 360 photo, read from its Photo Sphere
	// XMP tags or, without them, its shape. Absent for a flat photo.
	Projection *ProjectionInfo `json:"projection,omitempty"`
	// Caption is the caption typed onto the photo in Quark (#4176). It
	// belongs to the photo: every account that can open it sees the same
	// one. Empty for none.
	Caption string `json:"caption,omitempty"`
	// EmbeddedCaption is the caption the file itself carries, the
	// description written into its own metadata by a camera or a photo
	// editor. The photo shows it while Caption is empty. Empty for none.
	EmbeddedCaption string `json:"embeddedCaption,omitempty"`
	// CanEditCaption is whether the caller has write access to the photo,
	// which saving its caption needs.
	CanEditCaption bool `json:"canEditCaption"`
	// KeyFrame is the frame of a Live Photo's motion the caller sees in
	// place of the camera's still (#4159). Absent while it shows the still.
	KeyFrame *keyFrameResponse `json:"keyFrame,omitempty"`
	// RawDevelopVersion is the digest of the saved camera RAW development
	// recipe (#6028), part of the photo's thumbnail version. Absent when the
	// photo is not a RAW or has no saved recipe.
	RawDevelopVersion string `json:"rawDevelopVersion,omitempty"`
	// LensProfile is the automatic lens correction matched from the external
	// lensfun database for this photo's camera, lens, focal length and
	// aperture (#4510). Absent when no profile matches.
	LensProfile *LensProfile `json:"lensProfile,omitempty"`
}

func (r *router) getMetadata(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	check := access.Check(serial, relPath, accessutil.Write)
	if !check.Readable && !access.CanReadSharedAlbumPhoto(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	view, resp := r.servableView(c, serial, relPath)
	if resp != nil {
		return resp
	}

	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	result, err := Metadata(MetadataParams{
		Ctx:      c.Request.Context(),
		Queries:  queries,
		UserID:   access.Principal().UserID,
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
		Lensfun:  r.deps.Lensfun,
	})
	if err != nil {
		switch {
		case errors.Is(err, storageutil.ErrPathNotFound):
			return serverutil.NotFound(fmt.Errorf("photo not found: %s", relPath))
		case errors.Is(err, ErrInvalidRelPath):
			return serverutil.BadRequest(fmt.Errorf("invalid relPath"))
		default:
			return serverutil.InternalServerError(err)
		}
	}
	keyFrame, err := keyFrameFor(c, queries, access.Principal().UserID, serial, relPath)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for _, softErr := range result.SoftErrors {
		_ = c.Error(softErr)
	}

	return serverutil.Ok().WithData(PhotoMetadataJSON{
		FileName:           filepath.Base(relPath),
		FileSize:           result.FileSize,
		MTime:              result.MTime,
		Width:              result.Width,
		Height:             result.Height,
		RotationQuarters:   result.RotationQuarters,
		IsFavorite:         result.IsFavorite,
		Archived:           view.Archived(serial, relPath),
		Private:            view.Private(serial, relPath),
		Exif:               result.Exif,
		LocationOverridden: result.LocationOverridden,
		CanEditLocation:    check.Allowed,
		Date:               result.Date,
		CanEditDate:        check.Allowed,
		Albums:             result.Albums,
		LivePhotoVideoPath: result.LivePhotoVideoPath,
		OriginalPath:       result.OriginalPath,
		EditAdjustments:    result.EditAdjustments,
		MotionVideo:        result.MotionVideo,
		HDR:                result.HDR,
		Projection:         result.Projection,
		Caption:            result.Caption,
		EmbeddedCaption:    result.EmbeddedCaption,
		CanEditCaption:     check.Allowed,
		KeyFrame:           keyFrame,
		RawDevelopVersion:  result.RawDevelopVersion,
		LensProfile:        result.LensProfile,
	})
}

func (r *router) getMotionVideo(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.CanReadPhoto(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, serial, relPath); resp != nil {
		return resp
	}

	result, err := OpenMotionVideo(OpenMotionVideoParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
	})
	switch {
	case errors.Is(err, storageutil.ErrPathNotFound):
		return serverutil.NotFound(fmt.Errorf("photo not found: %s", relPath))
	case errors.Is(err, ErrNoMotionVideo), errors.Is(err, ErrMotionVideoMissing):
		return serverutil.NotFound(fmt.Errorf("%s: %w", relPath, err))
	case errors.Is(err, ErrInvalidRelPath):
		return serverutil.BadRequest(fmt.Errorf("invalid relPath"))
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	defer result.Video.Close()

	// The URL names the photo, and an edited photo keeps its URL, so the
	// response is revalidated rather than reused (see downloadFile).
	c.Header("Cache-Control", "no-cache")
	c.Header("Content-Type", "video/mp4")
	// The video seeks inside the photo, so http.ServeContent honors Range
	// requests, which a player needs to seek.
	http.ServeContent(c.Writer, c.Request, result.Name, result.ModTime, result.Video)
	return nil
}

func (r *router) getStorageUsage(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}

	result, err := StorageUsage(StorageUsageParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Access:   access,
		Queries:  queries,
		Index:    r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(storageUsageResponse(result))
}

func (r *router) listLocations(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// The map is a view of the everyday library: the caller's archived and
	// private photos (#3499) and the folders they keep out of Photos (#4172)
	// stay off it, as they stay out of GET /photos.
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	// An account whose photo locations are off is handed no position and no
	// count of them (#3572), as it is handed no trips.
	photoMap, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{
		Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: access.Principal().UserID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !photoMap.Enabled {
		return serverutil.Ok().WithData(LocationsResult{Points: []LocationPoint{}})
	}
	folders, err := callerPhotoFolders(c, r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := Locations(LocationsParams{List: ListPhotosParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Serial:     c.Query("serial"),
		Access:     access,
		Queries:    r.deps.Database.Queries,
		Index:      r.deps.FileIndex,
		Visibility: view,
		Collection: visibilityutil.CollectionLibrary,
		Folders:    folders,
	}})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listTrips(c *gin.Context) *serverutil.Response {
	result, resp := r.trips(c, "")
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getTrip(c *gin.Context) *serverutil.Response {
	id := c.Param("id")
	result, resp := r.trips(c, id)
	if resp != nil {
		return resp
	}
	for _, trip := range result.Trips {
		if trip.ID == id {
			return serverutil.Ok().WithData(trip)
		}
	}
	return serverutil.NotFound(errors.New("no such trip"))
}

// trips finds the caller's trips, with the photos of the trip photosOf names.
// Trips are drawn from the same library the map is (listLocations).
func (r *router) trips(c *gin.Context, photosOf string) (TripsResult, *serverutil.Response) {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return TripsResult{}, resp
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return TripsResult{}, resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return TripsResult{}, resp
	}
	queries := r.deps.Database.Queries
	ctx := c.Request.Context()
	photoMap, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{Ctx: ctx, Queries: queries, UserID: userID})
	if err != nil {
		return TripsResult{}, serverutil.InternalServerError(err)
	}
	settings, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{Queries: queries, UserID: userID})
	if err != nil {
		return TripsResult{}, serverutil.InternalServerError(err)
	}
	result, err := Trips(TripsParams{
		List: ListPhotosParams{
			Ctx:        ctx,
			Registry:   r.deps.VFSRegistry,
			Access:     access,
			Queries:    queries,
			Index:      r.deps.FileIndex,
			Visibility: view,
			Collection: visibilityutil.CollectionLibrary,
			Folders:    settings.Settings.PhotoFolders,
		},
		Enabled:  photoMap.Enabled,
		Settings: settings.Settings,
		PhotosOf: photosOf,
	})
	if err != nil {
		return TripsResult{}, serverutil.InternalServerError(err)
	}
	return result, nil
}

func (r *router) getMapTile(c *gin.Context) *serverutil.Response {
	tile, err := OpenMapTile(OpenMapTileParams{
		Dir: r.deps.MapPacks.Dir(), Z: c.Param("z"), X: c.Param("x"), Y: c.Param("y"),
	})
	if errors.Is(err, ErrNoMapTile) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer func() {
		if err := tile.Reader.Close(); err != nil {
			slog.Warn("photos: closing a map tile failed", "err", err)
		}
	}()
	c.Header("Cache-Control", "private, max-age=86400")
	c.Header("X-Content-Type-Options", "nosniff")
	c.DataFromReader(http.StatusOK, tile.Size, "image/png", tile.Reader, nil)
	return nil
}

func (r *router) listDuplicates(c *gin.Context) *serverutil.Response {
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	result, err := ListDuplicates(ListDuplicatesParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Threshold:  ParseDuplicateThreshold(c.Query("threshold")),
		Access:     access,
		Visibility: view,
		Exists:     ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(gin.H{"groups": result})
}

func (r *router) listCleanup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	folders, err := callerPhotoFolders(c, r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	queue, err := ListCleanup(ListPhotosParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Access:     access,
		Queries:    r.deps.Database.Queries,
		Index:      r.deps.FileIndex,
		Visibility: view,
		Collection: visibilityutil.CollectionLibrary,
		Folders:    folders,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(queue)
}

func (r *router) mergeDuplicate(c *gin.Context) *serverutil.Response {
	var req mergeDuplicateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Keep.DeviceSerial, req.Keep.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if resp := apiutil.CheckAccess(access, req.Delete.DeviceSerial, req.Delete.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}

	err := MergeDuplicate(MergeDuplicateParams{
		Ctx:          c.Request.Context(),
		Background:   r.deps.Background,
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
	var invalid *MergeInvalidRequestError
	var notFound *MergeNotFoundError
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

func (r *router) copyPhoto(c *gin.Context) *serverutil.Response {
	var req copyPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	// The copy lands beside the original, so it needs read on the photo and
	// write on its folder. Both writers pick a name nothing had, so the copy is
	// always new and its owner row never lands on an existing file (#1904).
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if !access.Check(req.Serial, path.Dir(accessutil.Canonical(req.RelPath)), accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	view, resp := r.servableView(c, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}

	result, err := CopyPhoto(CopyPhotoParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		Serial:   req.Serial,
		RelPath:  req.RelPath,
	})
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.NotFound(fmt.Errorf("photo not found: %s", req.RelPath))
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, req.Serial, result)
	r.carryMarks(c, view, req.Serial, req.RelPath, req.Serial, result)

	return serverutil.Ok().WithData(copyPhotoResponse{RelPath: result})
}

// PhotoCaptionJSON is a photo's typed caption once it is saved.
type PhotoCaptionJSON struct {
	// Caption is the trimmed caption as stored, empty once it was removed.
	Caption string `json:"caption"`
}

func (r *router) savePhotoCaption(c *gin.Context) *serverutil.Response {
	var req savePhotoCaptionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, req.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}
	caption, err := SaveCaption(SaveCaptionParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Serial:  req.Serial,
		RelPath: req.RelPath,
		Caption: req.Caption,
	})
	if errors.Is(err, ErrCaptionTooLong) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(PhotoCaptionJSON{Caption: caption})
}

func (r *router) rotatePhoto(c *gin.Context) *serverutil.Response {
	var req rotatePhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	// Rotation describes the file, so everyone who can see it sees it turned,
	// and only someone who can change the file may turn it (#1904).
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, req.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	if err := SaveRotation(SaveRotationParams{
		Ctx:              context.Background(),
		Queries:          r.deps.Database.Queries,
		Serial:           req.Serial,
		RelPath:          req.RelPath,
		RotationQuarters: req.RotationQuarters,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok()
}

func (r *router) markPhotoVisibility(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req markPhotoVisibilityRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	if len(req.Photos) == 0 {
		return serverutil.BadRequest(errors.New("photos is required"))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	for _, photo := range req.Photos {
		if !access.Check(photo.Serial, photo.RelPath, accessutil.Read).Readable {
			return serverutil.NotFound(apiutil.ErrPhotoNotFound)
		}
		fileType := storageutil.DetermineFileTypeFromPath(photo.RelPath)
		if fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo {
			return serverutil.BadRequest(fmt.Errorf("not a photo or video: %s", photo.RelPath))
		}
	}
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	_, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
		View:    view,
		State:   req.State,
		Marked:  *req.Marked,
		Photos:  req.Photos,
	})
	switch {
	case err == nil:
		return serverutil.Ok()
	case errors.Is(err, visibilityutil.ErrLocked):
		return serverutil.Forbidden(err)
	case errors.Is(err, visibilityutil.ErrUnknownState), errors.Is(err, visibilityutil.ErrTooManyPhotos):
		return serverutil.BadRequest(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

func (r *router) getPrivateStatus(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	return serverutil.Ok().WithData(privateStatus(r.deps.PhotoUnlocks.ExpiresAt(sessionID, apiutil.OptionalCallerID(c))))
}

func (r *router) lockPrivate(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	r.deps.PhotoUnlocks.Lock(sessionID)
	return serverutil.Ok().WithData(privateStatusResponse{})
}

func (r *router) unlockPrivate(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req unlockPrivateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("password is required"))
	}
	username, _ := ctxutil.Get[string](c, "username")
	sessionID, _ := ctxutil.Get[string](c, "sessionID")

	result, err := visibilityutil.Unlock(visibilityutil.UnlockParams{
		Ctx:       c.Request.Context(),
		Queries:   r.deps.Database.Queries,
		Store:     r.deps.PhotoUnlocks,
		Username:  username,
		UserID:    apiutil.OptionalCallerID(c),
		SessionID: sessionID,
		Password:  req.Password,
	})
	switch {
	case err == nil:
		return serverutil.Ok().WithData(privateStatus(result.ExpiresAt))
	case errors.Is(err, visibilityutil.ErrNoSession):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	default:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}
}

func (r *adminRouter) getIndexStatus(c *gin.Context) *serverutil.Response {
	result, err := IndexStatus(IndexStatusParams{Control: r.deps.PhotoIndex})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) pauseIndex(c *gin.Context) *serverutil.Response {
	result, err := PauseIndex(PauseIndexParams{
		Control: r.deps.PhotoIndex, EventBus: r.deps.EventBus,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) resumeIndex(c *gin.Context) *serverutil.Response {
	result, err := ResumeIndex(ResumeIndexParams{
		Control: r.deps.PhotoIndex, EventBus: r.deps.EventBus,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

// MediaKindCountsResponse is how many of the caller's photos and videos are
// each kind of media (#4178).
type MediaKindCountsResponse struct {
	// Counts maps each kind, videos, live, screenshots, raw, panoramas,
	// selfies and slow-motion, to how many are that kind, zero included.
	Counts map[string]int `json:"counts"`
	// Pending is how many have not had their headers read yet, so a client
	// can say the views are still filling in.
	Pending int `json:"pending"`
}

// countMediaKinds answers GET /photos/kinds: how many of the caller's
// photos and videos are each kind of media, from the kinds the library index
// stored. It opens no file.
func (r *router) countMediaKinds(c *gin.Context) *serverutil.Response {
	params, resp := r.libraryParams(c)
	if resp != nil {
		return resp
	}
	result, err := CountMediaKinds(CountMediaKindsParams{Library: params})
	if errors.Is(err, visibilityutil.ErrLocked) {
		return serverutil.Forbidden(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(MediaKindCountsResponse(result))
}

// adjustPhotoDates answers POST /photos/date: it corrects, shifts, rezones,
// reverts or restores the capture dates of the photos named (#4174).
func (r *router) adjustPhotoDates(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req adjustPhotoDatesRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	params := AdjustDatesParams{
		Ctx:           c.Request.Context(),
		Database:      r.deps.Database,
		Registry:      r.deps.VFSRegistry,
		Action:        req.Action,
		Photos:        req.Photos,
		ShiftSeconds:  req.ShiftSeconds,
		OffsetMinutes: req.OffsetMinutes,
	}
	if req.Action == DateActionSet {
		takenAt, err := time.Parse(time.RFC3339, req.TakenAt)
		if err != nil {
			return serverutil.BadRequest(fmt.Errorf("takenAt must be RFC 3339 with a time zone: %w", err))
		}
		params.TakenAt = takenAt
	}
	if req.Action == DateActionRestore {
		previous, err := photoDateEdits(req.Previous)
		if err != nil {
			return serverutil.BadRequest(err)
		}
		params.Previous = previous
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	params.UserID = access.Principal().UserID
	for _, photo := range datePhotos(params) {
		if resp := apiutil.CheckAccess(access, photo.Serial, photo.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
			return resp
		}
		if _, resp := r.servableView(c, photo.Serial, photo.RelPath); resp != nil {
			return resp
		}
	}

	result, err := AdjustDates(params)
	switch {
	case errors.Is(err, ErrInvalidDateRequest):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	if result.Changed > 0 && r.deps.EventBus != nil {
		changed := make([]eventbus.PhotoRef, len(result.Changes))
		for i, photo := range result.Changes {
			changed[i] = eventbus.PhotoRef{Serial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		}
		r.deps.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventPhotosChanged,
			Data: eventbus.PhotosChanged{Photos: changed},
		})
	}
	return serverutil.Ok().WithData(adjustPhotoDatesJSON(result))
}

// datePhotos is every photo a date change touches: the restored ones for
// restore, the named ones otherwise.
func datePhotos(params AdjustDatesParams) []PhotoRef {
	if params.Action != DateActionRestore {
		return params.Photos
	}
	photos := make([]PhotoRef, len(params.Previous))
	for i, p := range params.Previous {
		photos[i] = p.Photo
	}
	return photos
}

// photoDateEdits reads a restore request's previous list.
func photoDateEdits(edits []PhotoDateEditJSON) ([]PhotoDateEdit, error) {
	out := make([]PhotoDateEdit, len(edits))
	for i, e := range edits {
		out[i].Photo = PhotoRef{Serial: e.Serial, RelPath: e.RelPath}
		if e.Edit == nil {
			continue
		}
		takenAt, err := time.Parse(time.RFC3339, e.Edit.TakenAt)
		if err != nil {
			return nil, fmt.Errorf("previous takenAt of %q must be RFC 3339: %w", e.RelPath, err)
		}
		out[i].Edit = &PhotoDate{TakenAt: takenAt, OffsetMinutes: e.Edit.OffsetMinutes}
	}
	return out, nil
}

// adjustPhotoDatesJSON writes AdjustDates' result as the response.
func adjustPhotoDatesJSON(result AdjustDatesResult) AdjustPhotoDatesJSON {
	out := AdjustPhotoDatesJSON{
		Changed:  result.Changed,
		Skipped:  make([]SkippedPhotoJSON, len(result.Skipped)),
		Previous: make([]PhotoDateEditJSON, len(result.Previous)),
	}
	for i, s := range result.Skipped {
		out.Skipped[i] = SkippedPhotoJSON{Serial: s.Photo.Serial, RelPath: s.Photo.RelPath, Reason: s.Reason}
	}
	for i, p := range result.Previous {
		out.Previous[i] = PhotoDateEditJSON{Serial: p.Photo.Serial, RelPath: p.Photo.RelPath}
		if p.Edit != nil {
			out.Previous[i].Edit = &PhotoDateJSON{TakenAt: FormatPhotoDate(*p.Edit), OffsetMinutes: p.Edit.OffsetMinutes}
		}
	}
	return out
}
