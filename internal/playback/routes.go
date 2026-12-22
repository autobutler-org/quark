package playback

import (
	"context"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"net/http"
	"path"
	"strconv"
)

// Deps holds the dependencies required by the playback router.
type Deps struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps, embedded: ContainerChapters{}, subtitles: ContainerSubtitles{}}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /playback": {
		Summary:     "Get the caller's playback state for a video or audio file",
		Description: "Returns the caller's own resume position and watched flag for the video or audio file (an audiobook, say), all zero with no updatedAt when nothing is stored. Needs read access on the file.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: State{},
		Errors:   []int{400, 404, 500},
	},
	"GET /playback/subtitles": {
		Summary:     "List the subtitle tracks for a video",
		Description: "Returns the subtitle files (.srt, .vtt, .ass, .ssa) in the video's folder whose names start with the video's name without its extension, alone or followed by a dot (Movie.srt, Movie.en.srt and Movie.forced.en.vtt for Movie.mkv), in name order, followed by any subtitle tracks stored inside an MP4, Matroska or WebM video in container order. language is an ISO 639-1 code where known (en, eng and english are all en; pt-br keeps its region), left out when unknown. forced, hearingImpaired and default come from the file name or container track flags; label is the rest of the file name's tags or the track title. Embedded text tracks (SRT, ASS, SSA, WebVTT, mov_text) carry embedded: true, a 1-based track index, format: vtt and codec, and are streamed as WebVTT by GET /playback/subtitles/file with that track parameter. Image-based or unsupported embedded tracks (such as PGS or VobSub) are listed with unavailable: true and cannot be extracted as text. Sidecar files the caller cannot read are left out. Needs read access on the video.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: []Subtitle{},
		Errors:   []int{400, 404, 500},
	},
	"GET /playback/subtitles/file": {
		Summary:     "Stream a subtitle file or embedded subtitle track",
		Description: "Streams one subtitle track. Without track, streams the sidecar subtitle file at relPath as stored with range support: text/vtt for .vtt and text/plain for .srt, .ass and .ssa, with no charset, since the file says nothing of its encoding; a path that is not a subtitle file is refused with 400. With track set to a 1-based embedded subtitle track index, extracts that text subtitle track from the video at relPath and streams it as UTF-8 WebVTT (text/vtt; charset=utf-8); an image-based or unsupported track is refused with 400, and a missing track or unreadable video is 404. Needs read access on the file.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the subtitle file, or of the video file when track is set, as GET /playback/subtitles lists it"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
			{Name: "track", In: "query", Type: "integer", Description: "1-based embedded subtitle track index inside the video at relPath; omit for a sidecar subtitle file"},
		},
		ResponseType: "text/plain",
		Errors:       []int{400, 404, 500},
	},
	"GET /playback/chapters": {
		Summary:     "List a video's or audiobook's chapters",
		Description: "Returns the chapters of the chapter file beside the video, in start order: Movie.chapters.xml (Matroska chapter XML, the default edition's visible chapters), Movie.chapters.txt (OGM chapter text) or Movie.chapters.vtt (WebVTT chapters) for Movie.mkv, ignoring case, the first of those that is there. A file over 1 MiB, with more than 1000 chapters, or that cannot be read as its format gives no chapters, as does one the caller cannot read. A video with no chapter file the caller can read gives the chapters stored inside it: an MP4's QuickTime chapter track, else its Nero chapter list, or a Matroska or WebM file's Chapters, the default edition's visible chapters; none when it carries none or they cannot be read. A chapter file beside the video always wins over chapters inside it, so a user can correct them. An audio file (an audiobook, say) with no chapter file gives the chapters its own tags carry: ID3 chapter frames in an MP3, the Nero chapter list of an M4A or M4B, or a QuickTime chapter text track. A one-book-per-folder audiobook returns one chapter per audio file in natural order. Needs read access on the file or folder.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video, audio file, or audiobook folder"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: []Chapter{},
		Errors:   []int{400, 404, 500},
	},
	"GET /playback/audiobook": {
		Summary:     "Get an audiobook's ordered tracks and unified chapters",
		Description: "Returns the playback manifest for a single-file audiobook (such as an .m4b) or a one-book-per-folder audiobook: its title, authors, total duration, ordered playable audio tracks with cumulative start offsets, and unified chapters across tracks. Passing a chapter file inside a folder audiobook resolves the enclosing folder audiobook. Needs read access on the file or folder.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the audiobook file or folder"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: AudiobookManifest{},
		Errors:   []int{400, 404, 500},
	},
	"GET /playback/next": {
		Summary:     "Get the episode after a video in its show",
		Description: "When a folder above the video, at the top of its drive or up to two folders down, is a TV library (see GET /playback/theater), returns the next episode of the video's show in the theater's order: by season and episode number from the names, on into the next season but never into Specials. next is null when the video is not in a TV library, is its show's last episode, or the caller cannot read what follows. Needs read access on the video.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: UpNext{},
		Errors:   []int{400, 404, 500},
	},
	"GET /playback/in-progress": {
		Summary:     "List the videos or audiobooks the caller has started and not finished",
		Description: "Returns the caller's own started, unfinished items, the most recently played first. kind=video (the default) returns videos for Continue watching; kind=audio returns started audiobooks and long audio files (including folder audiobooks) for Continue listening. Items that are gone, on a device that is not attached, or that the caller can no longer read are left out.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "limit", In: "query", Description: "Most entries to return, 1 to 50; 50 when absent or out of range"},
			{Name: "kind", In: "query", Enum: []string{string(MediaKindVideo), string(MediaKindAudio)}, Description: "Media kind to list: video (default) for Continue watching, or audio for Continue listening"},
		},
		Response: []InProgress{},
		Errors:   []int{400, 500},
	},
	"GET /playback/theater": {
		Summary:     "List the films and shows in the caller's theater libraries",
		Description: "Finds the folders named Movies or Films (films) and TV, TV Shows, TV Series, Shows or Television (shows), ignoring case and separators, at the top of each attached drive or up to two folders down (a home's users/<name>/Movies), and groups what they hold by file and folder names alone, with no lookups. A Movies folder gives one film per title and year (\"Heist (2019).mp4\", \"Heist.2019.1080p.mkv\"). A TV folder gives its show folders, each with seasons from the file name (S01E03, 1x03) or a Season N folder, and episodes in number order. Extras folders and sample files are left out. posterRelPath is a poster.jpg or folder.jpg (or .jpeg, .png) in the film's, show's or season's folder. Each video carries the caller's playback state. Folders and files the caller cannot read are left out.",
		Tags:        []string{"playback"},
		Response:    Theater{},
		Errors:      []int{500},
	},
	"PUT /playback": {
		Summary:         "Save the caller's resume position for a video or audio file",
		Description:     "Stores where the caller's player has got to. A position at or past 95% of the duration marks the video watched and resets the position to 0; an earlier one keeps the stored watched flag. Needs read access on the video.",
		Tags:            []string{"playback"},
		Request:         savePlaybackRequest{},
		RequestRequired: true,
		RequestDesc:     "Video reference, position and duration in milliseconds",
		Response:        State{},
		Errors:          []int{400, 404, 500},
	},
	"GET /playback/bookmarks": {
		Summary:     "List the caller's bookmarks in an audio file",
		Description: "Returns the positions the caller marked in the file (an audiobook, say), each with its note, in the order they come in the file. Another account's bookmarks are never listed. Needs read access on the file.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the audio file"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: []Bookmark{},
		Errors:   []int{400, 404, 500},
	},
	"POST /playback/bookmarks": {
		Summary:         "Bookmark a position in an audio file for the caller",
		Description:     "Marks a position in the file, with an optional note of up to 500 characters, trimmed. A file holds at most 500 of one account's bookmarks. Needs read access on the file.",
		Tags:            []string{"playback"},
		Request:         addBookmarkRequest{},
		RequestRequired: true,
		RequestDesc:     "File reference, position in milliseconds and note",
		ResponseStatus:  201,
		Response:        Bookmark{},
		Errors:          []int{400, 404, 500},
	},
	"DELETE /playback/bookmarks/{id}": {
		Summary:     "Delete one of the caller's bookmarks",
		Description: "Removes the bookmark. Another account's bookmark, or one already gone, is 404.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Bookmark id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 404, 500},
	},
	"PUT /playback/watched": {
		Summary:         "Mark a video watched or unwatched for the caller",
		Description:     "Marking a video watched resets the caller's resume position to 0 and keeps the stored duration. Marking it unwatched forgets the caller's state for it, resume position included, and returns the zero state. Needs read access on the video.",
		Tags:            []string{"playback"},
		Request:         setWatchedRequest{},
		RequestRequired: true,
		RequestDesc:     "Video reference and the watched flag",
		Response:        State{},
		Errors:          []int{400, 404, 500},
	},
}

type router struct {
	deps Deps
	// embedded reads the chapters inside a video with no chapter file.
	embedded EmbeddedChapterReader
	// subtitles lists and extracts subtitle tracks stored inside a video.
	subtitles EmbeddedSubtitleReader
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/playback", r.getPlayback),
		serverutil.ApiRoute("GET", "/playback/audiobook", r.getAudiobook),
		serverutil.ApiRoute("GET", "/playback/bookmarks", r.listBookmarks),
		serverutil.ApiRoute("POST", "/playback/bookmarks", r.addBookmark),
		serverutil.ApiRoute("DELETE", "/playback/bookmarks/:id", r.deleteBookmark),
		serverutil.ApiRoute("GET", "/playback/chapters", r.listChapters),
		serverutil.ApiRoute("GET", "/playback/in-progress", r.listInProgress),
		serverutil.ApiRoute("GET", "/playback/next", r.getNext),
		serverutil.ApiRoute("GET", "/playback/subtitles", r.listSubtitles),
		serverutil.ApiRoute("GET", "/playback/theater", r.getTheater),
		serverutil.ApiRoute("GET", "/playback/subtitles/file", r.serveSubtitle),
		serverutil.ApiRoute("PUT", "/playback", r.savePlayback),
		serverutil.ApiRoute("PUT", "/playback/watched", r.setWatched),
	}, routeOps)
}

// target is the video a request names, once the caller is known to be able to
// read it and it is known to exist.
type target struct {
	access       accessutil.Access
	fsys         vfs.VFS
	info         vfs.FileInfo
	queries      db.Querier
	userID       int64
	deviceSerial string
	relPath      string
}

type savePlaybackRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	PositionMs   int64  `json:"positionMs"`
	DurationMs   int64  `json:"durationMs"`
}

type addBookmarkRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	PositionMs   int64  `json:"positionMs"`
	Note         string `json:"note"`
}

type setWatchedRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	Watched      bool   `json:"watched"`
}

// resolveTarget checks that the caller may read the file a request names and
// that it is a file on that device, so nobody stores state against a path
// that holds nothing. A non-nil response is the refusal to send.
func (r *router) resolveTarget(c *gin.Context, deviceSerial, relPath string) (target, *serverutil.Response) {
	return r.resolveFile(c, deviceSerial, relPath, apiutil.ErrVideoNotFound)
}

// resolveFile is resolveTarget answering notFound for a file that is absent
// or that the caller may not read.
func (r *router) resolveFile(c *gin.Context, deviceSerial, relPath string, notFound error) (target, *serverutil.Response) {
	if relPath == "" {
		return target{}, serverutil.BadRequest(errors.New("relPath is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return target{}, resp
	}
	if resp := apiutil.CheckAccess(access, deviceSerial, relPath, accessutil.Read, notFound); resp != nil {
		return target{}, resp
	}
	fsys, err := files.FilesVFS(r.deps.VFSRegistry, deviceSerial)
	var noDevice *files.NotFoundError
	if errors.As(err, &noDevice) {
		return target{}, serverutil.NotFound(notFound)
	}
	if err != nil {
		return target{}, serverutil.InternalServerError(err)
	}
	info, err := fsys.Stat(c.Request.Context(), relPath)
	// A path that climbs out of the files directory is refused by the
	// namespace, and names nothing the caller could play either. A directory
	// is allowed only when it is a detected one-book-per-folder audiobook.
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return target{}, serverutil.NotFound(notFound)
	}
	if err != nil {
		return target{}, serverutil.InternalServerError(err)
	}
	if info.IsDir {
		folder, classErr := audiobookutil.ClassifyFolder(c.Request.Context(), fsys, relPath, func(ctx context.Context, fi vfs.FileInfo) string {
			return music.ReadGenre(ctx, fsys, fi)
		})
		if classErr != nil {
			return target{}, serverutil.InternalServerError(classErr)
		}
		if !folder.IsAudiobook {
			return target{}, serverutil.NotFound(notFound)
		}
	}
	return target{
		access:       access,
		fsys:         fsys,
		info:         info,
		queries:      r.deps.Database.Queries,
		userID:       access.Principal().UserID,
		deviceSerial: deviceSerial,
		relPath:      relPath,
	}, nil
}

// stateResponse answers with a playback state, or with the failure that kept
// it from being read or stored.
func stateResponse(state State, err error) *serverutil.Response {
	if errors.Is(err, ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) getPlayback(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveTarget(c, c.Query("deviceSerial"), c.Query("relPath"))
	if refusal != nil {
		return refusal
	}
	result, err := Get(c.Request.Context(), GetParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
	})
	return stateResponse(result.State, err)
}

func (r *router) savePlayback(c *gin.Context) *serverutil.Response {
	var req savePlaybackRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	t, refusal := r.resolveTarget(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := Save(c.Request.Context(), SaveParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
		PositionMs:   req.PositionMs,
		DurationMs:   req.DurationMs,
	})
	return stateResponse(result.State, err)
}

func (r *router) setWatched(c *gin.Context) *serverutil.Response {
	var req setWatchedRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	t, refusal := r.resolveTarget(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := SetWatched(c.Request.Context(), SetWatchedParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
		Watched:      req.Watched,
	})
	return stateResponse(result.State, err)
}

func (r *router) listInProgress(c *gin.Context) *serverutil.Response {
	kind := MediaKind(c.Query("kind"))
	switch kind {
	case "":
		kind = MediaKindVideo
	case MediaKindVideo, MediaKindAudio:
	default:
		return serverutil.BadRequest(errors.New("kind must be video or audio"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	// One namespace per device, looked up once however many of its items
	// the list holds; nil for a device that is not attached.
	devices := map[string]vfs.VFS{}
	folders := map[string]bool{}
	keep := func(deviceSerial, relPath string) (bool, error) {
		if !access.Check(deviceSerial, relPath, accessutil.Read).Readable {
			return false, nil
		}
		fsys, seen := devices[deviceSerial]
		if !seen {
			var err error
			fsys, err = files.FilesVFS(r.deps.VFSRegistry, deviceSerial)
			var noDevice *files.NotFoundError
			if errors.As(err, &noDevice) {
				fsys = nil
			} else if err != nil {
				return false, err
			}
			devices[deviceSerial] = fsys
		}
		if fsys == nil {
			return false, nil
		}
		info, err := fsys.Stat(ctx, relPath)
		if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		if kind == MediaKindVideo {
			return !info.IsDir && storageutil.DetermineFileTypeFromPath(relPath) == storageutil.FileTypeVideo, nil
		}
		if !info.IsDir {
			return music.IsAudioPath(relPath), nil
		}
		folder, err := audiobookutil.ClassifyFolder(ctx, fsys, relPath, func(c context.Context, fi vfs.FileInfo) string {
			return music.ReadGenre(c, fsys, fi)
		})
		if err != nil || !folder.IsAudiobook {
			return false, err
		}
		folders[deviceSerial+"\x00"+relPath] = true
		return true, nil
	}
	rawLimit := apiutil.ParseLimit(c)
	limit := MaxInProgress
	if rawLimit > 0 && rawLimit <= MaxInProgress {
		limit = int(rawLimit)
	}
	entries, err := ListInProgress(ctx, r.deps.Database.Queries, access.Principal().UserID, limit, keep)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for i := range entries {
		if folders[entries[i].DeviceSerial+"\x00"+entries[i].RelPath] {
			entries[i].IsFolder = true
		}
	}
	return serverutil.Ok().WithData(entries)
}

func (r *router) listSubtitles(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveTarget(c, c.Query("deviceSerial"), c.Query("relPath"))
	if refusal != nil {
		return refusal
	}
	video := accessutil.Canonical(t.relPath)
	dir := path.Dir(video)
	if dir == "." {
		dir = ""
	}
	entries, err := t.fsys.List(c.Request.Context(), dir, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	readable := []Subtitle{}
	for _, subtitle := range Sidecars(dir, path.Base(video), entries) {
		if t.access.Check(t.deviceSerial, subtitle.RelPath, accessutil.Read).Readable {
			readable = append(readable, subtitle)
		}
	}
	embedded, err := r.embeddedSubtitles(c, t, video)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	readable = append(readable, embedded...)
	return serverutil.Ok().WithData(readable)
}

// embeddedSubtitles lists the subtitle tracks stored inside the video file,
// returning none when the file carries none or cannot be read as a container.
func (r *router) embeddedSubtitles(c *gin.Context, t target, relPath string) ([]Subtitle, error) {
	file, err := t.fsys.Open(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	tracks, err := r.subtitles.ListEmbeddedSubtitles(file, t.info.Size)
	if errors.Is(err, ErrInvalidSubtitles) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	out := make([]Subtitle, 0, len(tracks))
	for _, track := range tracks {
		format := "vtt"
		if track.Unavailable {
			format = ""
		}
		out = append(out, Subtitle{
			RelPath:         relPath,
			Format:          format,
			Language:        track.Language,
			Default:         track.Default,
			Forced:          track.Forced,
			HearingImpaired: track.HearingImpaired,
			Label:           track.Label,
			Embedded:        true,
			Track:           track.Track,
			Codec:           track.Codec,
			Unavailable:     track.Unavailable,
		})
	}
	return out, nil
}

// errSubtitleNotFound is answered when a subtitle file is absent or
// unreadable by the caller.
var errSubtitleNotFound = errors.New("subtitle file not found")

func (r *router) serveSubtitle(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if rawTrack := c.Query("track"); rawTrack != "" {
		track, err := strconv.Atoi(rawTrack)
		if err != nil || track <= 0 {
			return serverutil.BadRequest(errors.New("track must be a positive integer"))
		}
		return r.serveEmbeddedSubtitle(c, c.Query("deviceSerial"), relPath, track)
	}
	format, ok := SubtitleFormat(relPath)
	if relPath != "" && !ok {
		return serverutil.BadRequest(errors.New("relPath is not a subtitle file"))
	}
	t, refusal := r.resolveFile(c, c.Query("deviceSerial"), relPath, errSubtitleNotFound)
	if refusal != nil {
		return refusal
	}
	file, err := t.fsys.Open(c.Request.Context(), t.relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.NotFound(errSubtitleNotFound)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer file.Close()
	contentType := "text/plain"
	if format == "vtt" {
		contentType = "text/vtt"
	}
	// Set before ServeContent, which would otherwise sniff one and add a
	// charset the file never declared.
	c.Header("Content-Type", contentType)
	c.Header("X-Content-Type-Options", "nosniff")
	http.ServeContent(c.Writer, c.Request, t.info.Name, t.info.ModTime, file)
	return nil
}

// serveEmbeddedSubtitle validates that the requested 1-based subtitle track
// exists and is extractable as text, then streams it as UTF-8 WebVTT directly
// to the response writer.
func (r *router) serveEmbeddedSubtitle(c *gin.Context, deviceSerial, relPath string, track int) *serverutil.Response {
	t, refusal := r.resolveTarget(c, deviceSerial, relPath)
	if refusal != nil {
		return refusal
	}
	ctx := c.Request.Context()
	file, err := t.fsys.Open(ctx, t.relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.NotFound(errSubtitleNotFound)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer file.Close()
	tracks, err := r.subtitles.ListEmbeddedSubtitles(file, t.info.Size)
	if errors.Is(err, ErrInvalidSubtitles) {
		return serverutil.NotFound(errSubtitleNotFound)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if track > len(tracks) {
		return serverutil.NotFound(errSubtitleNotFound)
	}
	if tracks[track-1].Unavailable {
		return serverutil.BadRequest(ErrTrackUnavailable)
	}
	c.Header("Content-Type", "text/vtt; charset=utf-8")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Status(http.StatusOK)
	_ = r.subtitles.WriteEmbeddedSubtitle(ctx, c.Writer, file, t.info.Size, track)
	return nil
}

func (r *router) getTheater(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	theater, err := BuildTheater(c.Request.Context(), TheaterParams{
		Drives: vfs.FilesNamespaces(r.deps.VFSRegistry),
		Readable: func(deviceSerial, relPath string) bool {
			return access.Check(deviceSerial, relPath, accessutil.Read).Readable
		},
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(theater)
}

func (r *router) listChapters(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveTarget(c, c.Query("deviceSerial"), c.Query("relPath"))
	if refusal != nil {
		return refusal
	}
	ctx := c.Request.Context()
	if t.info.IsDir {
		manifest, ok, err := BuildAudiobookManifest(ctx, t.fsys, t.deviceSerial, t.relPath, func(p string) bool {
			return t.access.Check(t.deviceSerial, p, accessutil.Read).Readable
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		if !ok {
			return serverutil.Ok().WithData([]Chapter{})
		}
		chapters := make([]Chapter, 0, len(manifest.Chapters))
		for _, ch := range manifest.Chapters {
			chapters = append(chapters, Chapter{StartMs: ch.BookMs, Title: ch.Title})
		}
		return serverutil.Ok().WithData(chapters)
	}
	video := accessutil.Canonical(t.relPath)
	dir := path.Dir(video)
	if dir == "." {
		dir = ""
	}
	entries, err := t.fsys.List(ctx, dir, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	none := serverutil.Ok().WithData([]Chapter{})
	name, format, ok := ChapterSidecar(path.Base(video), entries)
	relPath := path.Join(dir, name)
	if !ok || !t.access.Check(t.deviceSerial, relPath, accessutil.Read).Readable {
		if music.IsAudioPath(video) {
			return r.tagChapters(c, t, video)
		}
		return r.embeddedChapters(c, t, video)
	}
	file, err := t.fsys.Open(ctx, relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return none
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer file.Close()
	chapters, err := ReadChapters(file, format)
	if errors.Is(err, ErrInvalidChapters) {
		return none
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(chapters)
}

func (r *router) getAudiobook(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveFile(c, c.Query("deviceSerial"), c.Query("relPath"), errAudioNotFound)
	if refusal != nil {
		return refusal
	}
	manifest, ok, err := BuildAudiobookManifest(c.Request.Context(), t.fsys, t.deviceSerial, t.relPath, func(p string) bool {
		return t.access.Check(t.deviceSerial, p, accessutil.Read).Readable
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !ok {
		return serverutil.NotFound(errAudioNotFound)
	}
	// The player names the book as the library does, any correction applied
	// (#5228).
	correction, err := books.GetCorrection(c.Request.Context(), r.deps.Database.Queries, manifest.DeviceSerial, manifest.RelPath)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	details := correction.Apply(books.Details{Title: manifest.Title, Authors: manifest.Authors})
	manifest.Title, manifest.Authors = details.Title, details.Authors
	manifest.HasCover = manifest.HasCover || correction.Cover != ""
	manifest.CoverVersion = correction.Cover
	return serverutil.Ok().WithData(manifest)
}

func (r *router) getNext(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveTarget(c, c.Query("deviceSerial"), c.Query("relPath"))
	if refusal != nil {
		return refusal
	}
	next, err := FindNextEpisode(c.Request.Context(), t.fsys, t.deviceSerial, t.relPath, func(relPath string) bool {
		return t.access.Check(t.deviceSerial, relPath, accessutil.Read).Readable
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(UpNext{Next: next})
}

// embeddedChapters answers with the chapters stored inside a video file (an
// MP4's chapter track or chapter list, a Matroska file's Chapters), none when
// it carries none or they cannot be read.
func (r *router) embeddedChapters(c *gin.Context, t target, relPath string) *serverutil.Response {
	file, err := t.fsys.Open(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.Ok().WithData([]Chapter{})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer file.Close()
	chapters, err := r.embedded.ReadEmbeddedChapters(file, t.info.Size)
	if errors.Is(err, ErrInvalidChapters) {
		return serverutil.Ok().WithData([]Chapter{})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(chapters)
}

// tagChapters answers with the chapters an audio file's own tags carry (ID3
// CHAP frames, an MP4 chapter list), none when its tags cannot be read.
func (r *router) tagChapters(c *gin.Context, t target, relPath string) *serverutil.Response {
	file, err := t.fsys.Open(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.Ok().WithData([]Chapter{})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer file.Close()
	found, err := music.ReadChapters(music.ReadParams{File: file, Size: t.info.Size})
	chapters := make([]Chapter, 0, len(found))
	if err != nil {
		// A file whose tags cannot be read plays all the same, without chapters.
		return serverutil.Ok().WithData(chapters)
	}
	for _, chapter := range found {
		chapters = append(chapters, Chapter{StartMs: chapter.StartMs, Title: clipTitle(chapter.Title)})
	}
	return serverutil.Ok().WithData(chapters)
}

// errBookmarkNotFound is answered when the caller has no bookmark by that id.
var errBookmarkNotFound = errors.New("bookmark not found")

// errAudioNotFound is answered when the file a bookmark names is absent or
// unreadable by the caller.
var errAudioNotFound = errors.New("audio file not found")

func (r *router) listBookmarks(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveFile(c, c.Query("deviceSerial"), c.Query("relPath"), errAudioNotFound)
	if refusal != nil {
		return refusal
	}
	result, err := ListBookmarks(c.Request.Context(), ListBookmarksParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Bookmarks)
}

func (r *router) addBookmark(c *gin.Context) *serverutil.Response {
	var req addBookmarkRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	t, refusal := r.resolveFile(c, req.DeviceSerial, req.RelPath, errAudioNotFound)
	if refusal != nil {
		return refusal
	}
	result, err := AddBookmark(c.Request.Context(), AddBookmarkParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
		PositionMs:   req.PositionMs,
		Note:         req.Note,
	})
	if errors.Is(err, ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result.Bookmark)
}

func (r *router) deleteBookmark(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return serverutil.BadRequest(errors.New("invalid bookmark id"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := DeleteBookmark(c.Request.Context(), DeleteBookmarkParams{
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
		ID:      id,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return serverutil.NotFound(errBookmarkNotFound)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
