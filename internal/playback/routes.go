package playback

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies required by the playback router.
type Deps struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /playback": {
		Summary:     "Get the caller's playback state for a video",
		Description: "Returns the caller's own resume position and watched flag for the video, all zero with no updatedAt when nothing is stored. Needs read access on the video.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: State{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /playback": {
		Summary:         "Save the caller's resume position for a video",
		Description:     "Stores where the caller's player has got to. A position at or past 95% of the duration marks the video watched and resets the position to 0; an earlier one keeps the stored watched flag. Needs read access on the video.",
		Tags:            []string{"playback"},
		Request:         savePlaybackRequest{},
		RequestRequired: true,
		RequestDesc:     "Video reference, position and duration in milliseconds",
		Response:        State{},
		Errors:          []int{400, 404, 500},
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
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/playback", r.getPlayback),
		serverutil.ApiRoute("PUT", "/playback", r.savePlayback),
		serverutil.ApiRoute("PUT", "/playback/watched", r.setWatched),
	}, routeOps)
}

// target is the video a request names, once the caller is known to be able to
// read it and it is known to exist.
type target struct {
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

type setWatchedRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	Watched      bool   `json:"watched"`
}

// resolveTarget checks that the caller may read the file a request names and
// that it is a file on that device, so nobody stores state against a path
// that holds nothing. A non-nil response is the refusal to send.
func (r *router) resolveTarget(c *gin.Context, deviceSerial, relPath string) (target, *serverutil.Response) {
	if relPath == "" {
		return target{}, serverutil.BadRequest(errors.New("relPath is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return target{}, resp
	}
	if resp := apiutil.CheckAccess(access, deviceSerial, relPath, accessutil.Read, apiutil.ErrVideoNotFound); resp != nil {
		return target{}, resp
	}
	fsys, err := files.FilesVFS(r.deps.VFSRegistry, deviceSerial)
	var noDevice *files.NotFoundError
	if errors.As(err, &noDevice) {
		return target{}, serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	if err != nil {
		return target{}, serverutil.InternalServerError(err)
	}
	info, err := fsys.Stat(c.Request.Context(), relPath)
	// A path that climbs out of the files directory is refused by the
	// namespace, and names nothing the caller could play either.
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) || (err == nil && info.IsDir) {
		return target{}, serverutil.NotFound(apiutil.ErrVideoNotFound)
	}
	if err != nil {
		return target{}, serverutil.InternalServerError(err)
	}
	return target{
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
