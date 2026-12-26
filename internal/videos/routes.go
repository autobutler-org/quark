// cspell:ignore tkhd isobmff

package videos

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"io"
	"log/slog"
	"math"
	"net/http"
	"path"
)

// Deps holds the dependencies for the /api/v1/videos router.
type Deps struct {
	Database     *db.DatabaseSqlc
	Edits        *EditStore
	EventBus     *eventbus.Bus
	JobQueue     *jobutil.Queue
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
	// ListEmbeddedSubtitles lists subtitle tracks embedded inside a video
	// container. Wired to playback.ContainerSubtitles in internal/server.
	ListEmbeddedSubtitles func(src io.ReaderAt, size int64) ([]transcodeutil.SubtitleTrack, error)
	// CountEmbeddedChapters counts chapters embedded inside a video container.
	// Wired to playback.ContainerChapters in internal/server.
	CountEmbeddedChapters func(src io.ReaderAt, size int64) (int, error)
}

// NewRouter returns the router for /api/v1/videos.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	if deps.Edits == nil {
		deps.Edits = NewEditStore()
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /videos/metadata": {
		Summary:     "Get metadata for a single video file",
		Description: "Returns duration, resolution, codec, bitrate, framerate, rotation, and the caller's own favorite state and album membership for the specified video.",
		Tags:        []string{"videos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the video file"},
		},
		Response: VideoMetadataJSON{},
		Errors:   []int{400, 404, 422, 500},
	},
	"POST /videos/transcode": {
		Summary:         "Queue a video transcode",
		Description:     "Queues a background job that copies the source video's streams, without re-encoding them, into a new file beside it in one of the formats GET /videos/transcode/formats lists for it. A format that cannot hold the video's codecs, or that is its own, is a 400, and so is any quality but original. A file that can't be read as a video is a 422. The output never overwrites a file. Follow the job with GET /jobs/{id} or the job_* events; an upload event announces the output file. Needs read access on the video and write access on its folder; the job runs as, and its output is owned by, the caller.",
		Tags:            []string{"videos"},
		Request:         transcodeVideoRequest{},
		RequestRequired: true,
		RequestDesc:     "Transcode request",
		ResponseStatus:  202,
		Response:        transcodeVideoResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"GET /videos/transcode/formats": {
		Summary:     "List transcode formats",
		Description: "Lists the video formats POST /videos/transcode writes, in display order. With relPath, only the ones the video there can be converted to: those whose container holds its codecs and that the device can write it into, leaving out its own format, along with any subtitles, chapters, timecode, rotation, or metadata that converting into each format would drop. A fragmented MP4 has none. Without it, every format the device writes, whatever a given video's codecs allow. A relPath that is missing is a 404; one that cannot be read as a video, damaged or in a container the device does not read, is a 422.",
		Tags:        []string{"videos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Description: "Relative path to the video the formats are for"},
		},
		Response: transcodeFormatsResponse{},
		Errors:   []int{400, 404, 422, 500},
	},
	"POST /videos/trim": {
		Summary:         "Queue a video trim",
		Description:     "Queues a background job (#3426) that copies the sub-clip [startMs, endMs] of the source video into a new file beside it without re-encoding (fast, lossless). Follow the job with GET /jobs/{id} or the job_* events, which carry its progress, and cancel it with DELETE /jobs/{id}: a canceled or failed trim leaves no file behind, since the clip only appears under its name once it is whole. The clip is shown from startMs: the frames back to the keyframe before it are kept but hidden, so they still decode. Once the clip lands the job's detail holds its relPath and actualStartMs, where the clip is shown from, which is startMs except where there is nothing to hide the lead-in behind or nothing to hide: a start before the video's first keyframe or past its last frame, or a TS output, begins at that keyframe instead; an upload event announces the clip. An endMs at or past the end of the video keeps the rest of it; a startMs at or past the end is a 400. The clip keeps the source's format where the device writes it and is an MP4 otherwise. An audio-only source, such as a voice memo, is cut the same way, and an .m4a or .m4b keeps its extension; a .wav recording is cut by its samples into a new .wav (#4930). The original file is not modified. An MPEG-TS or fragmented MP4 source cannot be trimmed and is a 422, and so is a file that can't be read as a video; a 422's reason names which. Needs read access on the video and write access on its folder; the job runs as, and the clip is owned by, the caller.",
		Tags:            []string{"videos"},
		Request:         trimVideoRequest{},
		RequestRequired: true,
		RequestDesc:     "Trim request",
		ResponseStatus:  202,
		Response:        trimVideoResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"GET /videos/edit": {
		Summary:     "Get saved edit state for a video",
		Description: "Returns whether the video has a kept original in .quark-originals, whether its container supports lossless quarter-turn rotation via its ISOBMFF track header matrix, its current baked rotation, and any saved playback edit instructions (crop, flip, color adjustments, or playback-only rotation for non-ISOBMFF containers) (#4210).",
		Tags:        []string{"videos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the video file"},
		},
		Response: VideoEditStateJSON{},
		Errors:   []int{400, 404, 422, 500},
	},
	"POST /videos/edit": {
		Summary:         "Queue a video edit (rotate, flip, crop, color)",
		Description:     "Queues a background job (#4210) that applies rotate, flip, crop, and color adjustments to a video clip without decoding or re-encoding (#2378). For MP4/MOV/M4V/3GP/3G2 clips, clockwise quarter-turn rotation (rotateDelta) is baked into the video track's header display matrix during a bounded-memory streaming copy so every player shows it. Crop, flip, and color adjustments (and rotation for non-ISOBMFF containers such as MKV or WebM) are saved as playback instructions in .quark-originals/<name>.json. With mode=replace (default), the untouched original file is preserved in .quark-originals/<name> before the first file modification so POST /videos/edit/revert restores byte-identical bytes; with mode=copy, a new '<name> (edited).<ext>' file is written without modifying the original. Follow progress with GET /jobs/{id} or job_* events and cancel with DELETE /jobs/{id}.",
		Tags:            []string{"videos"},
		Request:         editVideoRequest{},
		RequestRequired: true,
		RequestDesc:     "Video edit request",
		ResponseStatus:  202,
		Response:        editVideoResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"POST /videos/edit/revert": {
		Summary:         "Revert a video clip to its original",
		Description:     "Restores a video's kept original from .quark-originals/<name> byte-for-byte (when rotation was baked into the file) and removes any saved playback edit instructions (#4210). Publishes an upload event so open clients refresh. Returns 409 when the video has no saved edits to revert.",
		Tags:            []string{"videos"},
		Request:         revertVideoEditRequest{},
		RequestRequired: true,
		RequestDesc:     "Revert video edit request",
		Response:        RevertResult{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/videos/metadata", r.getMetadata),
		serverutil.ApiRoute("GET", "/videos/edit", r.getVideoEdit),
		serverutil.ApiRoute("POST", "/videos/edit", r.editVideo),
		serverutil.ApiRoute("POST", "/videos/edit/revert", r.revertVideoEdit),
		serverutil.ApiRoute("POST", "/videos/trim", r.trimVideo),
		serverutil.ApiRoute("POST", "/videos/transcode", r.transcodeVideo),
		serverutil.ApiRoute("GET", "/videos/transcode/formats", r.listTranscodeFormats),
	}, routeOps)
}

// transcodeVideoRequest is the POST body for /videos/transcode.
type transcodeVideoRequest struct {
	RelPath string `json:"relPath"`
	Serial  string `json:"serial"`
	// Format is one of the formats GET /videos/transcode/formats lists.
	Format string `json:"format" example:"mkv"`
	// Quality is optional. A conversion copies the streams, so original is
	// the only quality; small, which needed a re-encode, is refused.
	Quality string `json:"quality,omitempty" enum:"original"`
}

// transcodeVideoResponse is returned when a transcode is queued.
type transcodeVideoResponse struct {
	JobID int64 `json:"jobId"`
}

// transcodeFormatsResponse lists the formats a video can be converted to.
type transcodeFormatsResponse struct {
	Formats []transcodeFormatJSON `json:"formats"`
}

// transcodeFormatJSON is one format a transcode can write.
type transcodeFormatJSON struct {
	// Format is the value to send as format, the file extension without the dot.
	Format string `json:"format" example:"mkv"`
	// Label is its display name.
	Label string `json:"label" example:"MKV"`
	// Drops lists what converting this video into Format will not carry across.
	// Omitted when nothing is dropped, detection is unavailable, or no relPath
	// was supplied.
	Drops []transcodeutil.DroppedItem `json:"drops,omitempty"`
	// Keeps names the parts of the video that survive the conversion (such as
	// video, audio, or rotation). Omitted when Drops is empty.
	Keeps []string `json:"keeps,omitempty"`
	// DropWarning is a plain-language sentence naming what this conversion
	// won't keep, omitted when nothing is dropped.
	DropWarning string `json:"dropWarning,omitempty" example:"This version won't keep the subtitles."`
	// KeptSummary is a plain-language sentence naming what this conversion
	// keeps, omitted when nothing is dropped.
	KeptSummary string `json:"keptSummary,omitempty" example:"It keeps the picture and sound as they are."`
}

// trimVideoRequest is the POST body for /videos/trim.
type trimVideoRequest struct {
	RelPath string `json:"relPath"`
	Serial  string `json:"serial"`
	StartMs int64  `json:"startMs"`
	EndMs   int64  `json:"endMs"`
}

// trimVideoResponse is returned when a trim is queued.
type trimVideoResponse struct {
	JobID int64 `json:"jobId"`
}

// editVideoRequest is the POST body for /videos/edit.
type editVideoRequest struct {
	RelPath     string             `json:"relPath"`
	Serial      string             `json:"serial,omitempty"`
	Mode        EditMode           `json:"mode,omitempty" enum:"replace,copy"`
	DestDir     string             `json:"destDir,omitempty"`
	RotateDelta int                `json:"rotateDelta,omitempty" enum:"0,90,180,270"`
	Edits       VideoPlaybackEdits `json:"edits,omitempty"`
}

// editVideoResponse is returned when a video edit is queued.
type editVideoResponse struct {
	JobID int64 `json:"jobId"`
}

// revertVideoEditRequest is the POST body for /videos/edit/revert.
type revertVideoEditRequest struct {
	RelPath string `json:"relPath"`
	Serial  string `json:"serial,omitempty"`
}

type albumRefJSON struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
}

// videoRefusalJSON is the body of a 422 about a video that is there but can't
// be read or cut.
type videoRefusalJSON struct {
	// Error is the cause in full, for logs.
	Error string `json:"error"`
	// Reason is the cause as a code a client words for its user, or empty
	// when there is none to name.
	Reason Reason `json:"reason"`
}

// errInvalidPath answers a relPath that cannot name a video: the device root,
// or a path that escapes it.
var errInvalidPath = errors.New("invalid relPath")

// errUnreadableVideo is what a caller hears about a file that is there but
// does not read as a video: damaged, or in a container sprocket does not
// parse. sprocket's own reason follows it in the error for the logs.
var errUnreadableVideo = errors.New("can't read this video: it may be damaged or in a format the device doesn't read")

// checkEdit applies the access an edit that writes a new file beside a video
// needs: read on the video (404 without it) and write on its folder (403).
// The caller's own private video is missing while their private collection
// is locked (#3499), so a locked session cannot copy it out from under the
// lock.
func checkEdit(access accessutil.Access, view visibilityutil.View, serial, relPath string) *serverutil.Response {
	if !access.Check(serial, relPath, accessutil.Read).Readable || !view.Servable(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	if !access.Check(serial, path.Dir(accessutil.Canonical(relPath)), accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	return nil
}

// openVideo opens the video at relPath on the device with serial through that
// device's files namespace (#2639), and answers the request itself when it
// cannot: 404 for a device that is not attached, a missing file or a folder,
// 400 for the device root or a path escaping it. The caller closes the video.
func (r *router) openVideo(c *gin.Context, serial, relPath string) (Source, *serverutil.Response) {
	// The caller's own private video reads as missing while their private
	// collection is locked (#3499).
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return Source{}, resp
	}
	if !view.Servable(serial, relPath) {
		return Source{}, serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return Source{}, serverutil.NotFound(fmt.Errorf("video not found: %s", relPath))
	}
	if isRoot(relPath) {
		return Source{}, serverutil.BadRequest(errInvalidPath)
	}
	video, err := OpenSource(c.Request.Context(), OpenSourceParams{FS: fsys, Path: relPath})
	if err != nil {
		return Source{}, openError(err, relPath)
	}
	return video, nil
}

// openError is the response to a video that could not be opened or read:
// 404 for a missing file or a folder, and 422 for a file that does not read as
// a video (#3417).
func openError(err error, relPath string) *serverutil.Response {
	switch {
	case errors.Is(err, vfs.ErrPermissionDenied):
		return serverutil.BadRequest(errInvalidPath)
	case errors.Is(err, vfs.ErrNotFound), errors.Is(err, vfs.ErrIsDirectory):
		return serverutil.NotFound(fmt.Errorf("video not found: %s", relPath))
	case errors.Is(err, ErrNotAVideo):
		return refuseVideo(fmt.Errorf("%w: %w", errUnreadableVideo, err))
	}
	return serverutil.InternalServerError(err)
}

// refuseVideo is the 422 for err, a video that is there but can't be read or
// cut. Its body carries the cause as videoutil.ReasonOf names it, so every
// route says the same thing about the same file (#3423).
func refuseVideo(err error) *serverutil.Response {
	return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).
		WithData(videoRefusalJSON{Error: err.Error(), Reason: ReasonOf(err)})
}

// isRoot reports whether relPath names the device root, which is never a
// video.
func isRoot(relPath string) bool {
	return path.Clean("/"+relPath) == "/"
}

func roundTo(v float64, decimals int) float64 {
	factor := math.Pow(10, float64(decimals))
	return math.Round(v*factor) / factor
}

// VideoMetadataJSON is the response body for GET /videos/metadata.
type VideoMetadataJSON struct {
	FileName   string         `json:"fileName"`
	FileSize   int64          `json:"fileSize"`
	MTime      int64          `json:"mtime"`
	Duration   float64        `json:"duration"` // seconds
	Width      int            `json:"width"`
	Height     int            `json:"height"`
	VideoCodec string         `json:"videoCodec,omitempty"`
	AudioCodec string         `json:"audioCodec,omitempty"`
	Bitrate    int64          `json:"bitrate"` // bits/s
	Framerate  float64        `json:"framerate"`
	Rotation   int            `json:"rotation"` // degrees
	IsFavorite bool           `json:"isFavorite"`
	Albums     []albumRefJSON `json:"albums"`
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
	if !access.CanReadPhoto(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrVideoNotFound)
	}

	video, resp := r.openVideo(c, serial, relPath)
	if resp != nil {
		return resp
	}
	defer video.Close()
	info, err := ProbeSource(c.Request.Context(), video)
	if err != nil {
		return openError(err, relPath)
	}

	ctx := c.Request.Context()

	isFavorite, err := r.deps.Database.Queries.IsFavorite(
		ctx,
		db.IsFavoriteParams{UserID: access.Principal().UserID, DeviceSerial: serial, RelPath: relPath},
	)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		_ = c.Error(fmt.Errorf("check favorite for %q: %w", relPath, err))
	}

	albums, err := r.deps.Database.Queries.ListAccessibleAlbumsContainingPhoto(
		ctx,
		db.ListAccessibleAlbumsContainingPhotoParams{
			UserID:       access.Principal().UserID,
			DeviceSerial: serial,
			RelPath:      relPath,
		},
	)
	if err != nil {
		_ = c.Error(fmt.Errorf("list albums for %q: %w", relPath, err))
		albums = nil
	}
	albumRefs := make([]albumRefJSON, 0, len(albums))
	for _, a := range albums {
		albumRefs = append(albumRefs, albumRefJSON{ID: a.ID, Name: a.Name})
	}

	return serverutil.Ok().WithData(VideoMetadataJSON{
		FileName:   path.Base(relPath),
		FileSize:   video.Size,
		MTime:      video.ModTime.Unix(),
		Duration:   roundTo(info.Duration.Seconds(), 3),
		Width:      info.Width,
		Height:     info.Height,
		VideoCodec: info.VideoCodec,
		AudioCodec: info.AudioCodec,
		Bitrate:    info.Bitrate,
		Framerate:  roundTo(info.Framerate, 3),
		Rotation:   info.Rotation,
		IsFavorite: isFavorite,
		Albums:     albumRefs,
	})
}

func (r *router) listTranscodeFormats(c *gin.Context) *serverutil.Response {
	formats := Formats()
	var inventory transcodeutil.SourceInventory
	if relPath := c.Query("relPath"); relPath != "" {
		serial := c.Query("serial")
		access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
		if resp != nil {
			return resp
		}
		if !access.Check(serial, relPath, accessutil.Read).Readable {
			return serverutil.NotFound(apiutil.ErrVideoNotFound)
		}
		video, resp := r.openVideo(c, serial, relPath)
		if resp != nil {
			return resp
		}
		defer video.Close()
		var err error
		if formats, inventory, err = TargetsAndInventory(video, InspectDeps{
			ListSubtitles: r.deps.ListEmbeddedSubtitles,
			CountChapters: r.deps.CountEmbeddedChapters,
		}); err != nil {
			return openError(err, relPath)
		}
	}
	resp := transcodeFormatsResponse{Formats: make([]transcodeFormatJSON, 0, len(formats))}
	for _, f := range formats {
		item := transcodeFormatJSON{Format: string(f), Label: f.Label()}
		if inventory.DetectionAvailable {
			eval := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
				Source: inventory,
				Target: string(f),
			})
			item.Drops = eval.Drops
			item.Keeps = eval.Keeps
			item.DropWarning = eval.Warning
			item.KeptSummary = eval.KeptSummary
		}
		resp.Formats = append(resp.Formats, item)
	}
	return serverutil.Ok().WithData(resp)
}

func (r *router) transcodeVideo(c *gin.Context) *serverutil.Response {
	var req transcodeVideoRequest
	if err := json.NewDecoder(c.Request.Body).Decode(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}

	// Access comes before validation, so a caller who can't read the video
	// can't tell a missing file from a bad request.
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if resp := checkEdit(access, view, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	result, err := Enqueue(c.Request.Context(), EnqueueParams{
		Queue:    r.deps.JobQueue,
		Registry: r.deps.VFSRegistry,
		Params: Params{
			RelPath: req.RelPath,
			Serial:  req.Serial,
			Format:  Format(req.Format),
			Quality: req.Quality,
		},
		UserID: access.Principal().UserID,
	})
	switch {
	case errors.Is(err, ErrInvalidFormat), errors.Is(err, ErrInvalidQuality),
		errors.Is(err, ErrInvalidPath):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrSourceNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrNotAVideo):
		return openError(err, req.RelPath)
	case err != nil:
		// Nothing else records why, and the job was never created (#3422).
		slog.Error("transcode: could not queue the conversion", "path", req.RelPath, "serial", req.Serial, "format", req.Format, "err", err)
		return serverutil.InternalServerError(fmt.Errorf("couldn't queue the conversion: %w", err))
	}

	return serverutil.Accepted().WithData(transcodeVideoResponse{JobID: result.Job.ID})
}

func (r *router) trimVideo(c *gin.Context) *serverutil.Response {
	var req trimVideoRequest
	if err := json.NewDecoder(c.Request.Body).Decode(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if req.RelPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if resp := checkEdit(access, view, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	job, err := EnqueueTrim(c.Request.Context(), EnqueueTrimParams{
		Queue:    r.deps.JobQueue,
		Registry: r.deps.VFSRegistry,
		Params:   TrimJobParams(req),
		UserID:   access.Principal().UserID,
	})
	switch {
	case errors.Is(err, ErrInvalidTrimWindow), errors.Is(err, ErrInvalidPath):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrStartPastEnd):
		return serverutil.BadRequest(fmt.Errorf("startMs (%d) is at or past the end of the video: %w", req.StartMs, err))
	case errors.Is(err, ErrSourceNotFound):
		return serverutil.NotFound(fmt.Errorf("video not found: %s", req.RelPath))
	case errors.Is(err, ErrCannotTrim):
		return refuseVideo(err)
	case err != nil:
		return openError(err, req.RelPath)
	}
	return serverutil.Accepted().WithData(trimVideoResponse{JobID: job.ID})
}

func (r *router) getVideoEdit(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable || !view.Servable(serial, relPath) {
		return serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.NotFound(fmt.Errorf("video not found: %s", relPath))
	}
	state, err := r.deps.Edits.State(c.Request.Context(), fsys, relPath)
	if err != nil {
		if errors.Is(err, ErrInvalidPath) {
			return serverutil.BadRequest(err)
		}
		return openError(err, relPath)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) editVideo(c *gin.Context) *serverutil.Response {
	var req editVideoRequest
	if err := json.NewDecoder(c.Request.Body).Decode(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if req.RelPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable || !view.Servable(req.Serial, req.RelPath) {
		return serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	writeTarget := req.RelPath
	if req.Mode == EditModeCopy {
		if req.DestDir != "" {
			writeTarget = req.DestDir
		} else {
			writeTarget = path.Dir(accessutil.Canonical(req.RelPath))
		}
	}
	if !access.Check(req.Serial, writeTarget, accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}

	job, err := EnqueueEdit(c.Request.Context(), EnqueueEditParams{
		Queue:    r.deps.JobQueue,
		Registry: r.deps.VFSRegistry,
		Params:   EditJobParams(req),
		UserID:   access.Principal().UserID,
	})
	switch {
	case errors.Is(err, ErrInvalidEdit), errors.Is(err, ErrInvalidPath):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrSourceNotFound):
		return serverutil.NotFound(fmt.Errorf("video not found: %s", req.RelPath))
	case err != nil:
		return openError(err, req.RelPath)
	}
	return serverutil.Accepted().WithData(editVideoResponse{JobID: job.ID})
}

func (r *router) revertVideoEdit(c *gin.Context) *serverutil.Response {
	var req revertVideoEditRequest
	if err := json.NewDecoder(c.Request.Body).Decode(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if req.RelPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable || !view.Servable(req.Serial, req.RelPath) {
		return serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.NotFound(fmt.Errorf("video not found: %s", req.RelPath))
	}
	result, err := r.deps.Edits.Revert(RevertParams{
		Ctx:    c.Request.Context(),
		FS:     fsys,
		Bus:    r.deps.EventBus,
		Serial: req.Serial,
		Path:   req.RelPath,
	})
	if err != nil {
		switch {
		case errors.Is(err, ErrInvalidPath):
			return serverutil.BadRequest(err)
		case errors.Is(err, ErrNoVideoEdit):
			return serverutil.ErrorResponse(err)
		default:
			return openError(err, req.RelPath)
		}
	}
	return serverutil.Ok().WithData(result)
}
