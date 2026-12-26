package cast

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image/jpeg"
	"net/http"
	"net/url"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the /api/v1/cast router.
type Deps struct {
	Database *db.DatabaseSqlc
	Manager  *Manager
	// MultiInstance turns casting off: a cast lives in one process on the home
	// network, and neither holds behind a load balancer (#2969).
	MultiInstance bool
	PhotoUnlocks  *visibilityutil.UnlockStore
	Storage       *storageutil.StorageService
	// Thumbnails serves GET /thumbnails, which renders what the TV shows and
	// checks the account's access to it on every photo.
	Thumbnails serverutil.Router
}

// NewRouter returns the router for /api/v1/cast.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps, source: thumbnailSource(deps)}
}

type router struct {
	deps   Deps
	source PhotoSource
}

// ErrMultiInstance is answered to a cast in multi-instance mode.
var ErrMultiInstance = errors.New("casting is unavailable in multi-instance mode")

const (
	defaultIntervalSeconds = 5
	minIntervalSeconds     = 3
	maxIntervalSeconds     = 3600
	// maxStartBody bounds a start request: a library's worth of paths.
	maxStartBody = 8 << 20
)

// targetResponse is one TV to cast to.
type targetResponse struct {
	// ID names the TV in POST /cast.
	ID string `json:"id"`
	// Name is what the TV calls itself.
	Name string `json:"name"`
}

// listTargetsResponse is the TVs on the home network.
type listTargetsResponse struct {
	Targets []targetResponse `json:"targets"`
}

// startRequest is a cast to start.
type startRequest struct {
	// TargetID is the TV's id, from GET /cast/targets.
	TargetID string `json:"targetId"`
	// Photos are shown in this order.
	Photos []Photo `json:"photos"`
	// StartIndex is the place in photos to begin at, zero-based.
	StartIndex int `json:"startIndex"`
	// IntervalSeconds is how long each photo shows, 3 to 3600; 0 is 5.
	IntervalSeconds int `json:"intervalSeconds"`
}

// commandRequest is one press on the remote.
type commandRequest struct {
	// Action is next, previous, pause or resume.
	Action string `json:"action"`
}

// currentResponse is the caller's cast, null when nothing is being cast.
type currentResponse struct {
	Cast *State `json:"cast"`
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /cast/targets": {
		Summary:     "List the TVs to cast photos to",
		Description: "Searches the Quark's home network for TVs that show photos over DLNA (#4191), sorted by name. The search takes about three seconds and its answer is reused for a minute. targets is empty when there is none, when the Quark cannot reach the network's multicast, as in a container on a bridge network, and in multi-instance mode.",
		Tags:        []string{"cast"},
		Response:    listTargetsResponse{},
		Errors:      []int{403, 500},
	},
	"GET /cast": {
		Summary:     "Get what the caller is casting",
		Description: "Returns the caller's own running cast, or cast null when there is none: never started, stopped, taken over by another cast to the same TV, or ended because the TV stopped answering or six hours went by.",
		Tags:        []string{"cast"},
		Response:    currentResponse{},
		Errors:      []int{403},
	},
	"POST /cast": {
		Summary:         "Cast photos to a TV",
		Description:     "Shows the photos on the TV full screen, in the order given, from startIndex, a new one every intervalSeconds, starting over after the last (#4191). The Quark drives the TV itself, so the cast goes on when the client goes away. It replaces the caller's last cast and any other on that TV. Videos, photos the caller cannot read, and the caller's private photos while their collection is locked are left out; 422 when nothing is left, or nothing left can be rendered. The TV fetches each photo as a JPEG of at most 2048 pixels, turned as the library shows it, from a plain HTTP port open only during a cast, at a URL with a random token that opens these photos and nothing else. Access is checked again as each photo is rendered. 404 for a TV that is not in GET /cast/targets, 409 in multi-instance mode, 502 when the TV does not take the photo.",
		Tags:            []string{"cast"},
		Request:         startRequest{},
		RequestRequired: true,
		RequestDesc:     "The TV and the photos",
		Response:        State{},
		Errors:          []int{400, 403, 404, 409, 422, 500, 502},
	},
	"POST /cast/command": {
		Summary:         "Move, pause or resume the caller's cast",
		Description:     "action next or previous puts that photo on the TV and starts its time over; pause keeps the photo showing until resume. Returns the cast afterwards. 404 when the caller is casting nothing, 502 when the TV does not answer.",
		Tags:            []string{"cast"},
		Request:         commandRequest{},
		RequestRequired: true,
		RequestDesc:     "What to do",
		Response:        State{},
		Errors:          []int{400, 403, 404, 422, 502},
	},
	"DELETE /cast": {
		Summary:        "Stop the caller's cast",
		Description:    "Takes the photo off the TV and revokes the token, so the TV can fetch no more of the photos. Not an error when nothing is being cast.",
		Tags:           []string{"cast"},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{403},
	},
}

// Routes lists the routes the router serves.
func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/cast/targets", r.listTargets),
		serverutil.ApiRoute("GET", "/cast", r.getCast),
		serverutil.ApiRoute("POST", "/cast", r.startCast),
		serverutil.ApiRoute("POST", "/cast/command", r.command),
		serverutil.ApiRoute("DELETE", "/cast", r.stopCast),
	}, routeOps)
}

func (r *router) listTargets(c *gin.Context) *serverutil.Response {
	if _, resp := apiutil.CallerID(c); resp != nil {
		return resp
	}
	response := listTargetsResponse{Targets: []targetResponse{}}
	if r.deps.MultiInstance {
		return serverutil.Ok().WithData(response)
	}
	tvs, err := r.deps.Manager.Targets(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for _, tv := range tvs {
		response.Targets = append(response.Targets, targetResponse{ID: tv.ID, Name: tv.Name})
	}
	return serverutil.Ok().WithData(response)
}

func (r *router) getCast(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var response currentResponse
	if state, ok := r.deps.Manager.State(userID); ok {
		response.Cast = &state
	}
	return serverutil.Ok().WithData(response)
}

func (r *router) startCast(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstance)
	}
	var req startRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxStartBody)
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid cast request"))
	}
	if req.IntervalSeconds == 0 {
		req.IntervalSeconds = defaultIntervalSeconds
	}
	if req.IntervalSeconds < minIntervalSeconds || req.IntervalSeconds > maxIntervalSeconds {
		return serverutil.BadRequest(fmt.Errorf("intervalSeconds must be %d to %d", minIntervalSeconds, maxIntervalSeconds))
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	castable := make([]Photo, 0, len(req.Photos))
	startIndex := 0
	for i, photo := range req.Photos {
		if i == req.StartIndex {
			// A start on a photo left out lands on the first one after it.
			startIndex = len(castable)
		}
		if storageutil.DetermineFileTypeFromPath(photo.RelPath) == storageutil.FileTypeImage &&
			!storageutil.IsTrashPath(photo.RelPath) &&
			access.Check(photo.Serial, photo.RelPath, accessutil.Read).Readable &&
			view.Servable(photo.Serial, photo.RelPath) {
			castable = append(castable, photo)
		}
	}
	state, err := r.deps.Manager.Start(c.Request.Context(), StartParams{
		Caller:     Caller{UserID: userID, PrivateUnlocked: view.Unlocked()},
		TargetID:   req.TargetID,
		Photos:     castable,
		StartIndex: startIndex,
		Interval:   time.Duration(req.IntervalSeconds) * time.Second,
		Source:     r.source,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) command(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req commandRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid cast command"))
	}
	state, err := r.deps.Manager.Command(userID, req.Action)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) stopCast(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	r.deps.Manager.Stop(userID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// errAccountOff is a photo asked for by an account that was turned off or
// deleted while its cast ran.
var errAccountOff = errors.New("the account is not active")

// thumbnailSource renders photos through the thumbnail route, in process, as
// the account casting: its grants, private collection, key photos and decode
// limits all apply as they do to the app. The result is the screen-sized
// preview with the user's rotation applied, or for a photo with no preview,
// such as a HEIC no app has opened, its thumbnail.
func thumbnailSource(deps Deps) PhotoSource {
	type callerKey struct{}
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		caller, _ := c.Request.Context().Value(callerKey{}).(callerContext)
		ctxutil.With(c, "userID", caller.principal.UserID)
		ctxutil.With(c, "principal", caller.principal)
		ctxutil.With(c, "privateUnlocked", caller.privateUnlocked)
	})
	serverutil.RegisterRouterWithGroup(engine.Group("/api/v1"), deps.Thumbnails)

	fetch := func(ctx context.Context, photo Photo, size string) ([]byte, error) {
		target := url.URL{
			Path:     "/api/v1/thumbnails/" + photo.RelPath,
			RawQuery: url.Values{"serial": {photo.Serial}, "size": {size}}.Encode(),
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, target.String(), nil)
		if err != nil {
			return nil, err
		}
		recorder := &recorder{header: http.Header{}, status: http.StatusOK}
		engine.ServeHTTP(recorder, req)
		if recorder.status != http.StatusOK {
			return nil, serverutil.NewHttpError(recorder.status, "the photo could not be rendered")
		}
		return recorder.body.Bytes(), nil
	}

	return func(ctx context.Context, caller Caller, photo Photo) ([]byte, error) {
		user, err := deps.Database.Queries.GetUserByID(ctx, caller.UserID)
		if err != nil {
			return nil, err
		}
		if user.Status != authutil.StatusActive {
			return nil, errAccountOff
		}
		ctx = context.WithValue(ctx, callerKey{}, callerContext{
			principal:       accessutil.Principal{UserID: user.ID, IsAdmin: user.IsAdmin != 0},
			privateUnlocked: caller.PrivateUnlocked,
		})
		body, err := fetch(ctx, photo, string(photos.SizePreview))
		if serverutil.HTTPStatusOf(err) == http.StatusNotFound {
			// A thumbnail is already turned.
			return fetch(ctx, photo, string(photos.SizeLg))
		}
		if err != nil {
			return nil, err
		}
		return turned(ctx, deps.Database.Queries, photo, body)
	}
}

// callerContext carries the account a photo is rendered for to the thumbnail
// route.
type callerContext struct {
	principal       accessutil.Principal
	privateUnlocked bool
}

// turned applies the rotation the user gave the photo to its preview, which is
// kept without it for the app's viewer.
func turned(ctx context.Context, queries db.Querier, photo Photo, body []byte) ([]byte, error) {
	rotation, err := photos.Rotation(photos.RotationParams{Ctx: ctx, Queries: queries, Serial: photo.Serial, RelPath: photo.RelPath})
	if err != nil {
		return nil, err
	}
	if rotation == 0 {
		return body, nil
	}
	img, err := jpeg.Decode(bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("decode the preview: %w", err)
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, photos.ApplyRotation(img, rotation), &jpeg.Options{Quality: 85}); err != nil {
		return nil, fmt.Errorf("encode the preview: %w", err)
	}
	return out.Bytes(), nil
}

// recorder keeps a response in memory. Only rendered previews go through it,
// each a JPEG the Quark made, at most 2048 pixels a side.
type recorder struct {
	header http.Header
	status int
	body   bytes.Buffer
}

func (r *recorder) Header() http.Header         { return r.header }
func (r *recorder) WriteHeader(status int)      { r.status = status }
func (r *recorder) Write(p []byte) (int, error) { return r.body.Write(p) }
