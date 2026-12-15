package feeds

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"strconv"
)

// Deps holds the dependencies used by the feeds router.
type Deps struct {
	Database   *db.DatabaseSqlc
	EventBus   *eventbus.Bus
	SyncEngine *SyncEngine
}

// NewRouter returns the router for /api/v0/feeds.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /feeds": {
		Summary:     "List the caller's feed subscriptions",
		Description: "Returns the caller's subscriptions, folders first, then by the caller's name or the publisher's title. Another account's subscriptions are not included. An account with none gets an empty list.",
		Tags:        []string{"feeds"},
		Response:    []Feed{},
		Errors:      []int{401, 500},
	},
	"POST /feeds": {
		Summary:         "Subscribe to a feed",
		Description:     "Subscribes the caller to a feed. Without discover, url is the feed address and nothing is fetched. With discover, url is a site page: it is fetched and searched for a feed link. One link is subscribed to. Several links return 409 and the candidates, and store nothing; the caller subscribes to the chosen candidate with discover left false. The address must be http or https and must not resolve to a private, loopback or link-local range. A feed address can carry a private token, and no error repeats it. name is the caller's label and folder is the one folder they file it under. Publishes feed_changed to the caller's sessions.",
		Tags:            []string{"feeds"},
		Request:         addRequest{},
		RequestRequired: true,
		RequestDesc:     "The feed or site address",
		ResponseStatus:  201,
		Response:        Feed{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"DELETE /feeds/{id}": {
		Summary:     "Unsubscribe from a feed",
		Description: "Deletes one of the caller's subscriptions and the entries stored for it. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes feed_changed with the subscription's id to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"GET /feeds/{id}": {
		Summary:     "Get one of the caller's feed subscriptions",
		Description: "Returns one subscription of the caller's. Another account's id, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Response: Feed{},
		Errors:   []int{401, 404, 500},
	},
	"PATCH /feeds/{id}": {
		Summary:     "Rename a feed or file it in a folder",
		Description: "Changes the caller's label, the folder they file the subscription under, or both. A missing field is left as it is. An empty name clears the label, so the publisher's title shows, and an empty folder takes the feed out of its folder. Another account's id, or one that names nothing, is a 404, for an admin too, and changes nothing. The feed URL is not changed. Publishes feed_changed to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Request:         updateRequest{},
		RequestRequired: true,
		RequestDesc:     "The label, the folder, or both",
		Response:        Feed{},
		Errors:          []int{400, 401, 404, 413, 500},
	},
	"POST /feeds/sync": {
		Summary:     "Sync the caller's feed subscriptions",
		Description: "Polls all subscriptions owned by the caller immediately, honoring conditional GET and backoff rules. Never polls another account's feeds. Publishes feed_synced with IDs and counts.",
		Tags:        []string{"feeds"},
		Response:    SyncSummary{},
		Errors:      []int{401, 500},
	},
	"POST /feeds/{id}/sync": {
		Summary:     "Sync one feed subscription",
		Description: "Polls one of the caller's subscriptions immediately. Another account's id, or one that names nothing, is a 404, for an admin too. Publishes feed_synced with IDs and counts.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Response: FeedSyncSummary{},
		Errors:   []int{401, 404, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/feeds", r.addFeed),
		serverutil.ApiRoute("GET", "/feeds", r.listFeeds),
		serverutil.ApiRoute("POST", "/feeds/sync", r.syncUserFeeds),
		serverutil.ApiRoute("GET", "/feeds/:id", r.getFeed),
		serverutil.ApiRoute("PATCH", "/feeds/:id", r.updateFeed),
		serverutil.ApiRoute("DELETE", "/feeds/:id", r.deleteFeed),
		serverutil.ApiRoute("POST", "/feeds/:id/sync", r.syncFeed),
	}, routeOps)
}

// addRequest is the body of POST /feeds. discover asks for a site page rather
// than a feed URL.
type addRequest struct {
	URL      string `json:"url"`
	Name     string `json:"name"`
	Folder   string `json:"folder"`
	Discover bool   `json:"discover"`
}

// updateRequest is the body of PATCH /feeds/{id}. A missing field is left as
// it is. An empty string clears the name or moves the feed out of its folder.
type updateRequest struct {
	Name   *string `json:"name"`
	Folder *string `json:"folder"`
}

// ChoiceJSON is the 409 body when a site offers several feeds. The caller
// subscribes to one of Candidates by its URL.
type ChoiceJSON struct {
	Error      string      `json:"error"`
	Candidates []Candidate `json:"candidates"`
}

// errBadRequest is the 400 a malformed body gets. The bind error is not
// returned: it can quote the body, and the body holds the feed URL.
var errBadRequest = errors.New("the request is not valid")

// errBodyTooLarge is the 413 a body over its limit gets.
var errBodyTooLarge = errors.New("request body is too large")

const maxBodyBytes = 16 << 10

// feedID reads the :id path parameter. One that isn't a positive integer
// names no subscription.
func feedID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrNotFound)
	}
	return id, nil
}

// bindBody decodes a JSON body of at most maxBodyBytes into out. A body over
// the limit is a 413. Any other malformed body is a 400 that does not quote it.
func bindBody(c *gin.Context, out any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
	err := c.ShouldBindJSON(out)
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
	}
	if err != nil {
		return serverutil.BadRequest(errBadRequest)
	}
	return nil
}

// feedError delegates typed domain HTTP errors to serverutil.ErrorResponse.
// Anything else becomes a fixed sentence, so a database detail that repeats a
// feed URL is not sent.
func feedError(err error) *serverutil.Response {
	if serverutil.HTTPStatusOf(err) != 0 {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.InternalServerError(ErrStoreFailed)
}

func (r *router) publish(userID, feedID int64) {
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: userID, FeedID: feedID})
}

func (r *router) addFeed(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body addRequest
	if failed := bindBody(c, &body); failed != nil {
		return failed
	}
	result, err := Add(AddParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		URL:      body.URL,
		Name:     body.Name,
		Folder:   body.Folder,
		Discover: body.Discover,
	})
	if errors.Is(err, ErrSeveralFeeds) {
		return serverutil.NewResponse().WithStatusCode(http.StatusConflict).WithData(ChoiceJSON{
			Error:      ErrSeveralFeeds.Error(),
			Candidates: result.Candidates,
		})
	}
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, result.Feed.ID)
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result.Feed)
}

func (r *router) deleteFeed(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := feedID(c)
	if failed != nil {
		return failed
	}
	if err := Delete(DeleteParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
	}); err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, id)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) getFeed(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := feedID(c)
	if failed != nil {
		return failed
	}
	result, err := Get(GetParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result.Feed)
}

func (r *router) listFeeds(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := List(ListParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result.Feeds)
}

func (r *router) updateFeed(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := feedID(c)
	if failed != nil {
		return failed
	}
	var body updateRequest
	if failed := bindBody(c, &body); failed != nil {
		return failed
	}
	result, err := Update(UpdateParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
		Name:    body.Name,
		Folder:  body.Folder,
	})
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, result.ID)
	return serverutil.Ok().WithData(result)
}

func (r *router) syncEngine() *SyncEngine {
	if r.deps.SyncEngine != nil {
		return r.deps.SyncEngine
	}
	return NewSyncEngine(DefaultSyncConfig(r.deps.Database, r.deps.EventBus))
}

func (r *router) syncUserFeeds(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	summary, err := r.syncEngine().SyncUserFeeds(c.Request.Context(), principal.UserID)
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(summary)
}

func (r *router) syncFeed(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := feedID(c)
	if failed != nil {
		return failed
	}
	summary, err := r.syncEngine().SyncFeed(c.Request.Context(), principal.UserID, id)
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(summary)
}
