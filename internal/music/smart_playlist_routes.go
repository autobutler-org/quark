package music

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

type createSmartPlaylistRequest struct {
	Name string               `json:"name"`
	Spec db.SmartPlaylistSpec `json:"spec"`
}

type updateSmartPlaylistRequest struct {
	NewName string                `json:"newName,omitempty"`
	Spec    *db.SmartPlaylistSpec `json:"spec,omitempty"`
}

type previewSmartPlaylistRequest struct {
	Spec  db.SmartPlaylistSpec `json:"spec"`
	Limit int                  `json:"limit,omitempty"`
}

type snapshotSmartPlaylistRequest struct {
	TargetName string `json:"targetName"`
	Seed       int64  `json:"seed,omitempty"`
}

type setTrackRatingRequest struct {
	Serial  string `json:"serial,omitempty"`
	RelPath string `json:"relPath"`
	Rating  *int   `json:"rating,omitempty"`
	Loved   *bool  `json:"loved,omitempty"`
}

var smartPlaylistRouteOps = map[string]serverutil.OperationSpec{
	"POST /music/smart-playlists": {
		Summary:         "Create a smart playlist",
		Description:     "Writes a portable .nsp JSON rule file into the caller's own Playlists folder (users/<username>/Playlists), validates every rule against the strict field/operator allowlist, rejects case-insensitive duplicate names across .m3u8 and .nsp playlists with 409, and returns the evaluated first page of readable matching tracks.",
		Tags:            []string{"music"},
		Request:         createSmartPlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Smart playlist name and rule specification",
		ResponseStatus:  http.StatusCreated,
		Response:        SmartPlaylistDetail{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"POST /music/smart-playlists/preview": {
		Summary:         "Preview unsaved smart playlist rules",
		Description:     "Evaluates an unsaved smart playlist rule specification against the caller's readable library and listening state, returning the bounded match count, plain-English rule summary, and a small sample of matching tracks.",
		Tags:            []string{"music"},
		Request:         previewSmartPlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Draft smart playlist rules and optional sample limit (default 10, max 50)",
		Response:        SmartPlaylistPreviewResult{},
		Errors:          []int{400, 401, 500},
	},
	"GET /music/smart-playlists/{name}": {
		Summary:     "Evaluate one of the caller's smart playlists",
		Description: "Loads the named .nsp smart playlist from the caller's own Playlists folder and evaluates a paginated slice of readable matching tracks on the server. Another account's smart playlists are never reachable.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Smart playlist name without the .nsp extension"},
			{Name: "offset", In: "query", Type: "integer", Description: "Matching tracks to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 100 when absent, at most 200"},
			{Name: "seed", In: "query", Type: "integer", Description: "Deterministic random sort seed returned by the first page"},
		},
		Response: SmartPlaylistDetail{},
		Errors:   []int{400, 401, 404, 413, 500},
	},
	"PUT /music/smart-playlists/{name}": {
		Summary:     "Rename or update a smart playlist",
		Description: "Renames one of the caller's .nsp smart playlists when newName is provided and/or replaces its rule specification when spec is provided.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Current smart playlist name without the .nsp extension"},
		},
		Request:         updateSmartPlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Optional newName and/or updated rule specification",
		Response:        SmartPlaylistDetail{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"DELETE /music/smart-playlists/{name}": {
		Summary:     "Delete a smart playlist",
		Description: "Deletes the named .nsp smart playlist file from the caller's own Playlists folder without deleting any audio files.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Smart playlist name without the .nsp extension"},
		},
		ResponseStatus: http.StatusNoContent,
		Errors:         []int{400, 401, 404, 500},
	},
	"POST /music/smart-playlists/{name}/snapshot": {
		Summary:     "Save a smart playlist's current tracks as a static playlist",
		Description: "Evaluates the caller's smart playlist up to its configured limit and materializes the current matching tracks into a new static .m3u8 playlist.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Smart playlist name without the .nsp extension"},
		},
		Request:         snapshotSmartPlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Target name for the new static .m3u8 playlist",
		ResponseStatus:  http.StatusCreated,
		Response:        Playlist{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"PUT /music/tracks/rating": {
		Summary:         "Set or clear a track's rating and favorite flag",
		Description:     "Updates the caller's per-account 1-5 star rating (0 clears) and/or favorite flag on one readable audio track, backed by the same per-account tables as OpenSubsonic.",
		Tags:            []string{"music"},
		Request:         setTrackRatingRequest{},
		RequestRequired: true,
		RequestDesc:     "Track location plus optional rating (0..5) and loved boolean",
		Response:        TrackRatingResult{},
		Errors:          []int{400, 401, 404, 500},
	},
}

func (r *router) createSmartPlaylist(c *gin.Context) *serverutil.Response {
	var req createSmartPlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	detail, err := CreateSmartPlaylist(CreateSmartPlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Access:   access,
		UserID:   userID,
		Username: username,
		Name:     req.Name,
		Spec:     req.Spec,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(detail)
}

func (r *router) previewSmartPlaylist(c *gin.Context) *serverutil.Response {
	var req previewSmartPlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := PreviewSmartPlaylist(PreviewSmartPlaylistParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		UserID: userID,
		Spec:   req.Spec,
		Limit:  req.Limit,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getSmartPlaylist(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	var seed int64
	if rawSeed := c.Query("seed"); rawSeed != "" {
		parsed, err := strconv.ParseInt(rawSeed, 10, 64)
		if err != nil {
			return serverutil.BadRequest(errors.New("seed must be an integer"))
		}
		seed = parsed
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	detail, err := GetSmartPlaylist(GetSmartPlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Access:   access,
		UserID:   userID,
		Username: username,
		Name:     c.Param("name"),
		Offset:   offset,
		Limit:    limit,
		Seed:     seed,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(detail)
}

func (r *router) updateSmartPlaylist(c *gin.Context) *serverutil.Response {
	var req updateSmartPlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	detail, err := UpdateSmartPlaylist(UpdateSmartPlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Access:   access,
		UserID:   userID,
		Username: username,
		Name:     c.Param("name"),
		NewName:  req.NewName,
		Spec:     req.Spec,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(detail)
}

func (r *router) deleteSmartPlaylist(c *gin.Context) *serverutil.Response {
	username, _, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	if err := DeleteSmartPlaylist(DeleteSmartPlaylistParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Username: username,
		Name:     c.Param("name"),
	}); err != nil {
		return playlistError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) snapshotSmartPlaylist(c *gin.Context) *serverutil.Response {
	var req snapshotSmartPlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlist, err := SnapshotSmartPlaylist(SnapshotSmartPlaylistParams{
		Ctx:        c.Request.Context(),
		DB:         r.deps.Database.Db,
		Registry:   r.deps.VFSRegistry,
		Bus:        r.deps.EventBus,
		Access:     access,
		UserID:     userID,
		Username:   username,
		Name:       c.Param("name"),
		TargetName: req.TargetName,
		Seed:       req.Seed,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(playlist)
}

func (r *router) setTrackRating(c *gin.Context) *serverutil.Response {
	var req setTrackRatingRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if req.Rating == nil && req.Loved == nil {
		return serverutil.BadRequest(errors.New("rating or loved is required"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	res, err := SetTrackRating(SetTrackRatingParams{
		Ctx:     c.Request.Context(),
		DB:      r.deps.Database.Db,
		Bus:     r.deps.EventBus,
		Access:  access,
		UserID:  userID,
		Serial:  req.Serial,
		RelPath: req.RelPath,
		Rating:  req.Rating,
		Loved:   req.Loved,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(res)
}
