package music

import (
	"errors"
	"math"
	"net/http"
	"path"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// LyricsLookupDeps holds the dependencies of the online lyrics lookup routes.
type LyricsLookupDeps struct {
	Database *db.DatabaseSqlc
	Storage  *storageutil.StorageService
	// VFSRegistry writes the lyrics file a person saves beside a track.
	VFSRegistry vfs.Registry
	// EventBus announces the saved lyrics file.
	EventBus *eventbus.Bus
	// Settings holds the household's switch. Lookups are refused without it.
	Settings *settingsutil.Store
	// Lookup is the service that asks; the server leaves it nil for the real
	// one, and a test passes one aimed at a fake server.
	Lookup *LyricsLookupService
}

// LyricsLookupAdminDeps holds the dependencies of the route that turns the
// online lyrics lookup on or off.
type LyricsLookupAdminDeps struct {
	Settings *settingsutil.Store
}

// NewLyricsLookupRouter returns the routes that read the household's lookup
// switch, look one song's lyrics up online, and save what was found.
func NewLyricsLookupRouter(deps LyricsLookupDeps) serverutil.Router {
	if deps.Lookup == nil {
		deps.Lookup = NewLyricsLookupService(LyricsLookupServiceParams{})
	}
	return &lyricsLookupRouter{deps: deps}
}

// NewLyricsLookupAdminRouter returns the route that turns the lookup on or
// off. Mount it behind middleware.RequireAdmin: the household decides whether
// anything about its music leaves the Quark.
func NewLyricsLookupAdminRouter(deps LyricsLookupAdminDeps) serverutil.Router {
	return &lyricsLookupAdminRouter{deps: deps}
}

// LyricsLookupSettingsResponse is the household's lookup switch and the
// service a lookup would ask.
type LyricsLookupSettingsResponse struct {
	// Enabled is whether a person may look lyrics up online. Off by default.
	Enabled bool `json:"enabled"`
	// Service is the service's name, for the sentence that says where a
	// song's details go.
	Service string `json:"service"`
	// Host is the only host a lookup contacts.
	Host string `json:"host"`
}

// lyricsLookupSettingsRequest turns the lookup on or off.
type lyricsLookupSettingsRequest struct {
	Enabled bool `json:"enabled"`
}

// lyricsLookupRequest is one song a person asked to look up, with the
// details they confirmed. Serial and RelPath name the track on the Quark and
// are never sent on.
type lyricsLookupRequest struct {
	// Serial is the device holding the file, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
	// Title is the song title to send, required.
	Title string `json:"title"`
	// Artist is the artist to send, required.
	Artist string `json:"artist"`
	// Album is the album to send, left out when empty.
	Album string `json:"album"`
	// DurationSeconds is the track's length to send, left out when it is not
	// between 1 and 3600.
	DurationSeconds float64 `json:"durationSeconds"`
}

// lyricsLookupSaveRequest names the track whose looked-up lyrics to save.
type lyricsLookupSaveRequest struct {
	// Serial is the device holding the file, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
}

var lyricsLookupRouteOps = map[string]serverutil.OperationSpec{
	"GET /music/lyrics/lookup/settings": {
		Summary:     "Get the online lyrics lookup switch",
		Description: "Returns whether the household allows looking lyrics up online, and the name and host of the one service a lookup asks. Off until an admin turns it on. Open to any signed-in account, so the app knows whether to offer the lookup.",
		Tags:        []string{"music"},
		Response:    LyricsLookupSettingsResponse{},
		Errors:      []int{401, 500},
	},
	"PUT /music/lyrics/lookup/settings": {
		Summary:         "Turn the online lyrics lookup on or off",
		Description:     "Saves the household's choice about looking lyrics up online. Turning it on sends nothing by itself: a lookup only runs when a person asks for one song. Admin-only.",
		Tags:            []string{"music"},
		Request:         lyricsLookupSettingsRequest{},
		RequestRequired: true,
		RequestDesc:     "Whether a person may look lyrics up online",
		Response:        LyricsLookupSettingsResponse{},
		Errors:          []int{400, 401, 403, 500},
	},
	"POST /music/lyrics/lookup": {
		Summary:         "Look one song's lyrics up online",
		Description:     "Asks LRCLIB (lrclib.net) for the lyrics of one song, when the household has turned the lookup on (403 when it is off, and nothing is sent). The Quark sends one HTTPS GET carrying only the title, artist, album and length in the body, with a User-Agent naming the Quark software and its release: no file name or path, no account, no device id and no cookie. title and artist are required; album is left out when empty and durationSeconds when it is not between 1 and 3600. The request has a 5-second timeout and its answer is refused above 256 KiB. status is found (lines holds the lyrics, synced when each line carries its time), not_found, or instrumental. The answer is remembered for the track in the Quark's data directory, so asking again with the same details sends nothing; not_found is remembered for a week. Nothing is written to the person's files: POST /music/lyrics/lookup/save does that. Each account may send a few lookups in a row and then one every ten seconds; past that, or when the service asks the Quark to slow down, the answer is 429 with Retry-After. 504 when the service does not answer in time, 502 when its answer cannot be used. Needs read access on the file.",
		Tags:            []string{"music"},
		Request:         lyricsLookupRequest{},
		RequestRequired: true,
		RequestDesc:     "The track and the song details to send",
		Response:        LyricsLookupResult{},
		Errors:          []int{400, 401, 403, 404, 429, 500, 502, 504},
	},
	"POST /music/lyrics/lookup/save": {
		Summary:         "Save looked-up lyrics beside a track",
		Description:     "Writes the lyrics POST /music/lyrics/lookup found for a track to a .lrc file beside it with the same name, and answers with them as GET /music/lyrics now would. Sends nothing online. 404 when no found lookup is remembered for the track, 409 when a .lrc file is already there, 403 when the household has the lookup off or the caller may not write beside the track. Publishes an upload event for the new file.",
		Tags:            []string{"music"},
		Request:         lyricsLookupSaveRequest{},
		RequestRequired: true,
		RequestDesc:     "The track whose looked-up lyrics to save",
		Response:        LyricsResponse{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
}

type lyricsLookupRouter struct {
	deps LyricsLookupDeps
}

func (r *lyricsLookupRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/music/lyrics/lookup/settings", r.getSettings),
		serverutil.ApiRoute("POST", "/music/lyrics/lookup", r.lookup),
		serverutil.ApiRoute("POST", "/music/lyrics/lookup/save", r.save),
	}, lyricsLookupRouteOps)
}

type lyricsLookupAdminRouter struct {
	deps LyricsLookupAdminDeps
}

func (r *lyricsLookupAdminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("PUT", "/music/lyrics/lookup/settings", r.updateSettings),
	}, lyricsLookupRouteOps)
}

var (
	errLyricsLookupOff      = errors.New("looking up lyrics online is turned off")
	errLyricsLookupReadOnly = errors.New("you can only view this folder")
	errLyricsFileExists     = errors.New("this song already has a lyrics file")
)

func lyricsLookupSettingsResponse(cfg settingsutil.LyricsLookup) LyricsLookupSettingsResponse {
	return LyricsLookupSettingsResponse{Enabled: cfg.Enabled, Service: LyricsLookupServiceName, Host: LyricsLookupHost}
}

func (r *lyricsLookupRouter) getSettings(*gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(lyricsLookupSettingsResponse(r.deps.Settings.GetLyricsLookup()))
}

func (r *lyricsLookupAdminRouter) updateSettings(c *gin.Context) *serverutil.Response {
	var req lyricsLookupSettingsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	cfg := settingsutil.LyricsLookup{Enabled: req.Enabled}
	if err := r.deps.Settings.SetLyricsLookup(cfg); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(lyricsLookupSettingsResponse(cfg))
}

// openTrack checks the lookup is on and that the caller holds level on the
// audio file a request names, which must exist, or returns the response
// refusing it.
func (r *lyricsLookupRouter) openTrack(c *gin.Context, serial, rawPath string, level accessutil.Level) (openedTrack, *serverutil.Response) {
	if !r.deps.Settings.GetLyricsLookup().Enabled {
		return openedTrack{}, serverutil.Forbidden(errLyricsLookupOff)
	}
	relPath := accessutil.Canonical(rawPath)
	if relPath == "" {
		return openedTrack{}, serverutil.BadRequest(errors.New("relPath is required"))
	}
	if !isAudioPath(relPath) {
		return openedTrack{}, serverutil.BadRequest(ErrNotAudio)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return openedTrack{}, resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return openedTrack{}, resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, errTrackNotFound); resp != nil {
		return openedTrack{}, resp
	}
	if level != accessutil.Read && !access.Check(serial, relPath, level).Allowed {
		return openedTrack{}, serverutil.Forbidden(errLyricsLookupReadOnly)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return openedTrack{}, serverutil.ErrorResponse(err)
	}
	info, err := fsys.Stat(c.Request.Context(), relPath)
	if err != nil {
		return openedTrack{}, trackError(err)
	}
	if info.IsDir {
		return openedTrack{}, serverutil.BadRequest(ErrNotAudio)
	}
	return openedTrack{fs: fsys, relPath: relPath, serial: serial, access: access}, nil
}

func (r *lyricsLookupRouter) lookup(c *gin.Context) *serverutil.Response {
	var req lyricsLookupRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	track, resp := r.openTrack(c, req.Serial, req.RelPath, accessutil.Read)
	if resp != nil {
		return resp
	}
	seconds := 0
	if req.DurationSeconds >= 1 && req.DurationSeconds <= lyricsLookupMaxDurationSeconds {
		seconds = int(math.Round(req.DurationSeconds))
	}
	result, err := r.deps.Lookup.Lookup(LookupParams{
		Ctx:     c.Request.Context(),
		UserID:  track.access.Principal().UserID,
		Serial:  track.serial,
		RelPath: track.relPath,
		Query:   LyricsLookupQuery{Title: req.Title, Artist: req.Artist, Album: req.Album, DurationSeconds: seconds},
	})
	if err != nil {
		return lyricsLookupError(c, err)
	}
	return serverutil.Ok().WithData(result)
}

// lyricsLookupError answers a failed lookup or save.
func lyricsLookupError(c *gin.Context, err error) *serverutil.Response {
	if throttled, ok := errors.AsType[*LyricsLookupThrottledError](err); ok {
		c.Header("Retry-After", strconv.Itoa(int(math.Ceil(throttled.RetryAfter.Seconds()))))
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
	}
	switch {
	case errors.Is(err, ErrLyricsLookupInvalid):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrLyricsLookupNoResult):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrLyricsLookupTimeout):
		return serverutil.NewResponse().WithStatusCode(http.StatusGatewayTimeout).WithError(err)
	case errors.Is(err, ErrLyricsLookupUpstream):
		return serverutil.NewResponse().WithStatusCode(http.StatusBadGateway).WithError(err)
	}
	return serverutil.InternalServerError(err)
}

func (r *lyricsLookupRouter) save(c *gin.Context) *serverutil.Response {
	var req lyricsLookupSaveRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	track, resp := r.openTrack(c, req.Serial, req.RelPath, accessutil.Write)
	if resp != nil {
		return resp
	}
	base := strings.TrimSuffix(track.relPath, path.Ext(track.relPath))
	sidecar := base + ".lrc"
	if !track.access.Check(track.serial, sidecar, accessutil.Write).Allowed {
		return serverutil.Forbidden(errLyricsLookupReadOnly)
	}
	found, err := r.deps.Lookup.Saved(track.serial, track.relPath)
	if err != nil {
		return lyricsLookupError(c, err)
	}
	ctx := c.Request.Context()
	// The lowercase name is refused by the write itself; a .LRC beside the
	// track would shadow nothing but is the same lyrics file to a person.
	if _, err := track.fs.Stat(ctx, base+".LRC"); err == nil {
		return serverutil.Conflict(errLyricsFileExists)
	}
	text := FormatLRC(found.Lines, found.Synced)
	err = track.fs.Write(ctx, sidecar, strings.NewReader(text), vfs.WriteOptions{
		ContentType:  "text/plain; charset=utf-8",
		IfNoneMatch:  "*",
		ExpectedSize: int64(len(text)),
	})
	if errors.Is(err, vfs.ErrConflict) {
		return serverutil.Conflict(errLyricsFileExists)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: sidecar, DeviceSerial: track.serial})
	}
	return serverutil.Ok().WithData(LyricsResponse{
		Lyrics:   &Lyrics{Source: LyricsSourceLRC, Synced: found.Synced, Lines: found.Lines},
		Editable: true,
		CanEmbed: CanWriteTags(track.relPath),
	})
}
