package feeds

import (
	"bytes"
	"errors"
	"io"
	"mime/multipart"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies used by the feeds router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	SyncEngine   *SyncEngine
	imageFetcher imageFetcher
	lookup       IPLookup
}

// NewRouter returns the router for /api/v1/feeds.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /feeds": {
		Summary:     "List the caller's feeds",
		Description: "Returns the caller's subscriptions and every feed published to a group the caller is in (published), folders first, then by the label or the publisher's title. The publisher always sees a feed it published, and an admin sees every published feed, so it can manage one outside its groups. A published feed the caller hid is included with hidden true so it can be shown again. On a published feed url is empty, siteLink is cut to scheme, host and path, and groups is empty unless the caller is an admin; groups lists the groups it is published to, everyone first. Another account's subscriptions are not included. An account with none gets an empty list.",
		Tags:        []string{"feeds"},
		Response:    []Feed{},
		Errors:      []int{401, 500},
	},
	"POST /feeds": {
		Summary:         "Subscribe to a feed, or publish one to groups",
		Description:     "Subscribes the caller to a feed. Without discover, url is the feed address and nothing is fetched. With discover, url is a site page: it is fetched and searched for a feed link. One link is subscribed to. Several links return 409 and the candidates, and store nothing; the caller subscribes to the chosen candidate with discover left false. The address must be http or https and must not resolve to a private, loopback or link-local range. A feed address can carry a private token, and no error repeats it. name is the label and folder is the one folder it is filed under. With groupIds, an admin publishes the feed to those groups (the built-in everyone group reaches every account, current and future), with notifications off; a caller who is not an admin gets 403, a group id that names no group 404, an address another published feed has 409, and an address the admin already subscribes to 409 (publish that subscription with PATCH instead). Anyone else's personal subscription to the same address is unaffected. Publishes feed_changed to the caller's sessions, or to everyone who sees a published feed.",
		Tags:            []string{"feeds"},
		Request:         addRequest{},
		RequestRequired: true,
		RequestDesc:     "The feed or site address",
		ResponseStatus:  201,
		Response:        Feed{},
		Errors:          []int{400, 401, 403, 409, 413, 500},
	},
	"DELETE /feeds/{id}": {
		Summary:     "Unsubscribe from a feed, or remove a published feed",
		Description: "Deletes one of the caller's subscriptions and the entries stored for it. On a published feed it removes the feed for every account; any admin may, whoever published it, and anyone else gets 403 (hiding it is PUT /feeds/{id}/hidden). Another account's subscription id, a published feed the caller does not see, or one that names nothing, is a 404 and deletes nothing. Publishes feed_changed with the feed's id to the caller's sessions, or to everyone who saw a published feed.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 500},
	},
	"GET /feeds/{id}": {
		Summary:     "Get one of the caller's feeds",
		Description: "Returns one subscription of the caller's, or a published feed the caller sees (hidden or not; url and groups empty, and siteLink cut to scheme, host and path, unless the caller is an admin). Another account's subscription id, a published feed the caller does not see, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Response: Feed{},
		Errors:   []int{401, 404, 500},
	},
	"PATCH /feeds/{id}": {
		Summary:     "Rename a feed, file it in a folder, set notification mode, or set the groups it is published to",
		Description: "Changes the label, the folder the feed is filed under, its notifyMode (off, all, or digest), the groups it is published to, or any combination. A missing field is left as it is. An empty name clears the label, so the publisher's title shows, and an empty folder takes the feed out of its folder. groupIds replaces the groups: on the caller's own subscription it publishes it, with notifications off; on a published feed it adds and removes groups, and an empty list unpublishes it back to its publisher's personal subscription, entries and read state kept. Only an admin may send groupIds or change a published feed, whoever published it (403 otherwise); a group id that names no group is a 404 and changes nothing; a notifyMode other than off on a published feed is a 400. Publishing an address another published feed has is a 409. Another account's subscription id, a published feed the caller does not see, or one that names nothing, is a 404 and changes nothing. The feed URL is not changed. Publishes feed_changed to the caller's sessions, or to everyone who saw the feed before or sees it after.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Request:         updateRequest{},
		RequestRequired: true,
		RequestDesc:     "The label, folder, notifyMode, and/or groupIds",
		Response:        Feed{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 500},
	},
	"PUT /feeds/{id}/hidden": {
		Summary:     "Hide a published feed",
		Description: "Hides a published feed the caller sees from the caller's account only: its entries and unread count leave the caller's lists, and it stays in GET /feeds with hidden true. Its publisher and admins may hide it too. Hiding it again is not an error. Any id that is not a published feed the caller sees, a personal subscription included, is a 404. Publishes feed_changed to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Feed id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"DELETE /feeds/{id}/hidden": {
		Summary:     "Show a hidden published feed again",
		Description: "Shows a published feed that the caller hid. Showing one that is not hidden is not an error. Any id that is not a published feed the caller sees, a personal subscription included, is a 404. Publishes feed_changed to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Feed id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"POST /feeds/notifications/dismiss": {
		Summary:     "Dismiss active feed entry notifications",
		Description: "Dismisses active batched feed entry notifications for the caller. Pass an optional feedId to dismiss only single-feed notifications for that subscription, or omit it to dismiss all active feed notifications. Publishes feed_state_changed to the caller's sessions when any batch is dismissed.",
		Tags:        []string{"feeds"},
		Request:     dismissNotificationsRequest{},
		RequestDesc: "Optional feedId filter",
		Response:    DismissNotificationsResult{},
		Errors:      []int{400, 401, 413, 500},
	},
	"POST /feeds/sync": {
		Summary:     "Sync the caller's feed subscriptions",
		Description: "Polls all subscriptions owned by the caller immediately, and every published feed when the caller is an admin, honoring conditional GET and backoff rules. Never polls another account's subscriptions. Publishes feed_synced with IDs and counts.",
		Tags:        []string{"feeds"},
		Response:    SyncSummary{},
		Errors:      []int{401, 500},
	},
	"POST /feeds/{id}/sync": {
		Summary:     "Sync one feed subscription",
		Description: "Polls one of the caller's subscriptions immediately, or a published feed when the caller is an admin (403 otherwise). Another account's subscription id, or one that names nothing, is a 404, for an admin too. Publishes feed_synced with IDs and counts.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Response: FeedSyncSummary{},
		Errors:   []int{401, 403, 404, 500},
	},
	"GET /feeds/entries": {
		Summary:     "List the caller's feed entries",
		Description: "Returns paginated entries from the caller's subscriptions and the published feeds the caller sees and has not hidden, newest-first, joined with per-account read and starred state. Supports optional feedId, folder, unreadOnly, starredOnly, limit, and offset filters.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "feedId", In: "query", Type: "integer", Description: "Filter to one subscription id"},
			{Name: "folder", In: "query", Type: "string", Description: "Filter to subscriptions in this folder (empty string for feeds with no folder)"},
			{Name: "unreadOnly", In: "query", Type: "boolean", Description: "Only return unread entries"},
			{Name: "starredOnly", In: "query", Type: "boolean", Description: "Only return starred entries"},
			{Name: "limit", In: "query", Type: "integer", Description: "Maximum entries to return (default 50, max 200)"},
			{Name: "offset", In: "query", Type: "integer", Description: "Pagination offset (default 0)"},
		},
		Response: EntryListResult{},
		Errors:   []int{400, 401, 500},
	},
	"GET /feeds/entries/{id}": {
		Summary:     "Get one feed entry",
		Description: "Returns one entry from the caller's subscriptions with its per-account read/starred state and rewritten proxy image keys. Another account's entry id, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Entry id"},
		},
		Response: FeedEntry{},
		Errors:   []int{401, 404, 500},
	},
	"GET /feeds/entries/{id}/images/{key}": {
		Summary:     "Proxy a sanitized feed entry image",
		Description: "Fetches and serves a safe raster image referenced by a rewritten data-quark-image key in one of the caller's feed entries. Looks up the stored URL server-side, never accepts a raw URL parameter, enforces SSRF protections on requests and redirects, rejects non-raster content such as SVG or HTML, and returns 404 for unknown keys or another account's entries (including for admins).",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Entry id"},
			{Name: "key", In: "path", Type: "string", Required: true, Description: "Rewritten image key"},
		},
		ResponseDesc: "Proxied raster image bytes",
		ResponseType: "image/png",
		Errors:       []int{400, 401, 404, 413, 415, 500, 502},
	},
	"PATCH /feeds/entries/{id}/state": {
		Summary:     "Update an entry's read or starred state",
		Description: "Explicitly sets read and/or starred state for one entry owned by the caller. Missing or unowned entries return 404, even for an admin. Publishes feed_state_changed to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Entry id"},
		},
		Request:         updateEntryStateRequest{},
		RequestRequired: true,
		RequestDesc:     "Read and/or starred flags to set",
		Response:        EntryState{},
		Errors:          []int{400, 401, 404, 413, 500},
	},
	"POST /feeds/entries/state/reconcile": {
		Summary:         "Reconcile queued offline entry state edits",
		Description:     "Applies a batch of offline entry state edits under #3719's conflict rule (read wins over unread; starred wins over unstarred), skipping missing or unowned entry IDs safely. Publishes feed_state_changed to the caller's sessions when any state changes.",
		Tags:            []string{"feeds"},
		Request:         reconcileEntryStatesRequest{},
		RequestRequired: true,
		RequestDesc:     "Offline entry state edits to reconcile",
		Response:        ReconcileResult{},
		Errors:          []int{400, 401, 413, 500},
	},
	"POST /feeds/mark-read": {
		Summary:     "Mark matching feed entries read",
		Description: "Marks all matching unread entries owned by the caller as read in a single database operation while preserving starred flags and existing read timestamps. Publishes feed_state_changed to the caller's sessions when at least one entry is marked.",
		Tags:        []string{"feeds"},
		Request:     markAllReadRequest{},
		RequestDesc: "Optional feedId, folder, and before timestamp filters",
		Response:    MarkAllReadResult{},
		Errors:      []int{400, 401, 404, 413, 500},
	},
	"GET /feeds/opml": {
		Summary:      "Export the caller's feed subscriptions as OPML 2.0",
		Description:  "Exports all of the caller's subscriptions (never a published feed, for an admin too) as a valid OPML 2.0 XML document, grouping subscriptions with a folder inside folder <outline> containers and keeping unfiled feeds at the top level. Never includes another account's feeds, and sets Cache-Control: private, no-store because feed URLs may carry private tokens.",
		Tags:         []string{"feeds"},
		ResponseDesc: "OPML 2.0 XML document",
		ResponseType: "text/x-opml",
		Errors:       []int{401, 500},
	},
	"POST /feeds/opml/preview": {
		Summary:         "Preview an OPML feed subscription import",
		Description:     "Parses an OPML 1.0/2.0 document (raw XML body, multipart file upload, or JSON {opml}), preserves folder hierarchy, validates every feed URL against SSRF rules, resolves duplicates against the caller's existing subscriptions (a published feed is not one) and earlier entries in the file, and returns a per-item preview without modifying the database. Partial failures never abort valid entries.",
		Tags:            []string{"feeds"},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "OPML 1.0/2.0 XML document (raw XML body, multipart file upload, or JSON {opml})",
		RequestType:     "text/x-opml",
		Response:        OPMLPreviewResult{},
		Errors:          []int{400, 401, 413, 500},
	},
	"POST /feeds/opml/import": {
		Summary:         "Import feed subscriptions from OPML",
		Description:     "Parses an OPML 1.0/2.0 document (raw XML body, multipart file upload, or JSON {opml}), validates every feed URL against SSRF rules, skips duplicates, inserts valid new subscriptions with staggered next_fetch_at schedules and NULL last_fetched_at (so the first poll records FirstSync), and publishes a single feed_changed event when at least one feed is added. Partial failures never abort valid entries.",
		Tags:            []string{"feeds"},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "OPML 1.0/2.0 XML document (raw XML body, multipart file upload, or JSON {opml})",
		RequestType:     "text/x-opml",
		Response:        OPMLImportResult{},
		Errors:          []int{400, 401, 413, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/feeds", r.addFeed),
		serverutil.ApiRoute("GET", "/feeds", r.listFeeds),
		serverutil.ApiRoute("GET", "/feeds/opml", r.exportOPML),
		serverutil.ApiRoute("POST", "/feeds/opml/preview", r.previewOPML),
		serverutil.ApiRoute("POST", "/feeds/opml/import", r.importOPML),
		serverutil.ApiRoute("POST", "/feeds/sync", r.syncUserFeeds),
		serverutil.ApiRoute("GET", "/feeds/entries", r.listEntries),
		serverutil.ApiRoute("GET", "/feeds/entries/:id", r.getEntry),
		serverutil.ApiRoute("GET", "/feeds/entries/:id/images/:key", r.getEntryImage),
		serverutil.ApiRoute("PATCH", "/feeds/entries/:id/state", r.updateEntryState),
		serverutil.ApiRoute("POST", "/feeds/entries/state/reconcile", r.reconcileEntryStates),
		serverutil.ApiRoute("POST", "/feeds/mark-read", r.markAllRead),
		serverutil.ApiRoute("POST", "/feeds/notifications/dismiss", r.dismissNotifications),
		serverutil.ApiRoute("GET", "/feeds/:id", r.getFeed),
		serverutil.ApiRoute("PATCH", "/feeds/:id", r.updateFeed),
		serverutil.ApiRoute("DELETE", "/feeds/:id", r.deleteFeed),
		serverutil.ApiRoute("POST", "/feeds/:id/sync", r.syncFeed),
		serverutil.ApiRoute("PUT", "/feeds/:id/hidden", r.setHidden(true)),
		serverutil.ApiRoute("DELETE", "/feeds/:id/hidden", r.setHidden(false)),
	}, routeOps)
}

// addRequest is the body of POST /feeds. discover asks for a site page rather
// than a feed URL. groupIds publishes the feed to those groups (admin only).
type addRequest struct {
	URL      string  `json:"url"`
	Name     string  `json:"name"`
	Folder   string  `json:"folder"`
	Discover bool    `json:"discover"`
	GroupIDs []int64 `json:"groupIds"`
}

// updateRequest is the body of PATCH /feeds/{id}. A missing field is left as
// it is. An empty string clears the name or moves the feed out of its folder.
// groupIds sets the groups the feed is published to, and an empty list
// unpublishes it (admin only).
type updateRequest struct {
	Name       *string  `json:"name"`
	Folder     *string  `json:"folder"`
	NotifyMode *string  `json:"notifyMode"`
	GroupIDs   *[]int64 `json:"groupIds"`
}

// dismissNotificationsRequest is the optional body of POST /feeds/notifications/dismiss.
type dismissNotificationsRequest struct {
	FeedID *int64 `json:"feedId,omitempty"`
}

// updateEntryStateRequest is the body of PATCH /feeds/entries/{id}/state.
type updateEntryStateRequest struct {
	Read    *bool `json:"read"`
	Starred *bool `json:"starred"`
}

// reconcileEntryStatesRequest is the body of POST /feeds/entries/state/reconcile.
type reconcileEntryStatesRequest struct {
	Items []ReconcileItem `json:"items"`
}

// markAllReadRequest is the body of POST /feeds/mark-read.
type markAllReadRequest struct {
	FeedID *int64     `json:"feedId"`
	Folder *string    `json:"folder"`
	Before *time.Time `json:"before"`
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

const (
	maxBodyBytes          = 16 << 10
	maxReconcileBodyBytes = 256 << 10
)

func parsePositiveID(raw string, notFoundErr error) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(notFoundErr)
	}
	return id, nil
}

// feedID reads the :id path parameter. One that isn't a positive integer
// names no subscription.
func feedID(c *gin.Context) (int64, *serverutil.Response) {
	return parsePositiveID(c.Param("id"), ErrNotFound)
}

func entryID(c *gin.Context) (int64, *serverutil.Response) {
	return parsePositiveID(c.Param("id"), ErrEntryNotFound)
}

// bindBody decodes a JSON body of at most maxBodyBytes into out. A body over
// the limit is a 413. Any other malformed body is a 400 that does not quote it.
func bindBody(c *gin.Context, out any) *serverutil.Response {
	return bindBodyWithLimit(c, out, maxBodyBytes, false)
}

func bindBodyWithLimit(c *gin.Context, out any, limit int64, allowEmpty bool) *serverutil.Response {
	if allowEmpty && c.Request.Body == nil {
		return nil
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, limit)
	err := c.ShouldBindJSON(out)
	if allowEmpty && errors.Is(err, io.EOF) {
		return nil
	}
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

// publish sends feed_changed to userID's sessions, or to audience when it is
// set.
func (r *router) publish(userID, feedID int64, audience []int64) {
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: userID, FeedID: feedID, Audience: audience})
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
		Database: r.deps.Database,
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		URL:      body.URL,
		Name:     body.Name,
		Folder:   body.Folder,
		Discover: body.Discover,
		GroupIDs: body.GroupIDs,
		IsAdmin:  principal.IsAdmin,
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
	r.publish(principal.UserID, result.Feed.ID, result.Audience)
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
	saw, err := Delete(DeleteParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
		IsAdmin: principal.IsAdmin,
	})
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, id, saw)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// setHidden serves PUT (hidden) and DELETE (shown) /feeds/{id}/hidden.
func (r *router) setHidden(hidden bool) func(c *gin.Context) *serverutil.Response {
	return func(c *gin.Context) *serverutil.Response {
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
		if err := SetHidden(SetHiddenParams{
			Ctx:     c.Request.Context(),
			Queries: r.deps.Database.Queries,
			UserID:  principal.UserID,
			ID:      id,
			Hidden:  hidden,
		}); err != nil {
			return feedError(err)
		}
		r.publish(principal.UserID, id, nil)
		return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
	}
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
		IsAdmin: principal.IsAdmin,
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
		IsAdmin: principal.IsAdmin,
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
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		Queries:    r.deps.Database.Queries,
		UserID:     principal.UserID,
		ID:         id,
		Name:       body.Name,
		Folder:     body.Folder,
		NotifyMode: body.NotifyMode,
		GroupIDs:   body.GroupIDs,
		IsAdmin:    principal.IsAdmin,
	})
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, id, result.Audience)
	return serverutil.Ok().WithData(result.Feed)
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
	summary, err := r.syncEngine().SyncUserFeeds(c.Request.Context(), principal.UserID, principal.IsAdmin)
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
	summary, err := r.syncEngine().SyncFeed(c.Request.Context(), principal.UserID, id, principal.IsAdmin)
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(summary)
}

func (r *router) listEntries(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}

	var feedFilter *int64
	if raw, ok := c.GetQuery("feedId"); ok && raw != "" {
		v, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || v <= 0 {
			return serverutil.BadRequest(ErrInvalidQuery)
		}
		feedFilter = &v
	}

	var folderFilter *string
	if raw, ok := c.GetQuery("folder"); ok {
		folderFilter = &raw
	}

	unreadOnly, failed := parseOptionalBoolQuery(c, "unreadOnly")
	if failed != nil {
		return failed
	}
	starredOnly, failed := parseOptionalBoolQuery(c, "starredOnly")
	if failed != nil {
		return failed
	}

	var limit int64
	if raw, ok := c.GetQuery("limit"); ok && raw != "" {
		v, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || v <= 0 {
			return serverutil.BadRequest(ErrInvalidQuery)
		}
		limit = v
	}

	var offset int64
	if raw, ok := c.GetQuery("offset"); ok && raw != "" {
		v, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || v < 0 {
			return serverutil.BadRequest(ErrInvalidQuery)
		}
		offset = v
	}

	result, err := ListEntries(EntryListParams{
		Ctx:         c.Request.Context(),
		Queries:     r.deps.Database.Queries,
		UserID:      principal.UserID,
		FeedID:      feedFilter,
		Folder:      folderFilter,
		UnreadOnly:  unreadOnly,
		StarredOnly: starredOnly,
		Limit:       limit,
		Offset:      offset,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getEntry(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := entryID(c)
	if failed != nil {
		return failed
	}
	entry, err := GetEntry(GetEntryParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(entry)
}

func (r *router) getEntryImage(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := parsePositiveID(c.Param("id"), ErrImageNotFound)
	if failed != nil {
		return failed
	}
	img, err := ProxyEntryImage(ProxyImageParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		EntryID:  id,
		ImageKey: c.Param("key"),
		Fetcher:  r.deps.imageFetcher,
	})
	if err != nil {
		return feedError(err)
	}
	c.Header("X-Content-Type-Options", "nosniff")
	c.Header("Content-Security-Policy", "default-src 'none'; sandbox")
	c.Header("Cache-Control", "private, max-age=86400")
	c.Data(http.StatusOK, img.ContentType, img.Data)
	return nil
}

func (r *router) updateEntryState(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := entryID(c)
	if failed != nil {
		return failed
	}
	var body updateEntryStateRequest
	if failed := bindBody(c, &body); failed != nil {
		return failed
	}
	outcome, err := UpdateEntryState(UpdateEntryStateParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		EntryID:  id,
		Read:     body.Read,
		Starred:  body.Starred,
	})
	if err != nil {
		return feedError(err)
	}
	PublishStateChanged(r.deps.EventBus, eventbus.FeedStateChanged{
		UserID: principal.UserID,
		Entries: []eventbus.FeedEntryStateChange{
			{
				FeedID:  outcome.State.FeedID,
				EntryID: outcome.State.EntryID,
				Read:    outcome.State.Read,
				Starred: outcome.State.Starred,
			},
		},
		UnreadCounts: map[int64]int64{outcome.State.FeedID: outcome.UnreadCount},
	})
	return serverutil.Ok().WithData(outcome.State)
}

func (r *router) reconcileEntryStates(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body reconcileEntryStatesRequest
	if failed := bindBodyWithLimit(c, &body, maxReconcileBodyBytes, false); failed != nil {
		return failed
	}
	outcome, err := ReconcileEntryStates(ReconcileEntryStatesParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		Items:    body.Items,
	})
	if err != nil {
		return feedError(err)
	}
	if outcome.Result.Changed > 0 {
		PublishStateChanged(r.deps.EventBus, eventbus.FeedStateChanged{
			UserID:       principal.UserID,
			Entries:      outcome.Changes,
			UnreadCounts: outcome.UnreadCounts,
		})
	}
	return serverutil.Ok().WithData(outcome.Result)
}

func (r *router) markAllRead(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body markAllReadRequest
	if failed := bindBodyWithLimit(c, &body, maxBodyBytes, true); failed != nil {
		return failed
	}
	outcome, err := MarkAllRead(MarkAllReadParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		FeedID:   body.FeedID,
		Folder:   body.Folder,
		Before:   body.Before,
	})
	if err != nil {
		return feedError(err)
	}
	if outcome.Result.MarkedCount > 0 || outcome.DismissedNotifications > 0 {
		var feedIDVal int64
		if body.FeedID != nil {
			feedIDVal = *body.FeedID
		}
		var beforeUTC *time.Time
		if body.Before != nil {
			t := body.Before.UTC()
			beforeUTC = &t
		}
		PublishStateChanged(r.deps.EventBus, eventbus.FeedStateChanged{
			UserID:       principal.UserID,
			MarkAllRead:  outcome.Result.MarkedCount > 0,
			FeedID:       feedIDVal,
			Folder:       outcome.Folder,
			Before:       beforeUTC,
			MarkedCount:  outcome.Result.MarkedCount,
			UnreadCounts: outcome.UnreadCounts,
		})
	}
	return serverutil.Ok().WithData(outcome.Result)
}

func (r *router) dismissNotifications(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body dismissNotificationsRequest
	if failed := bindBodyWithLimit(c, &body, maxBodyBytes, true); failed != nil {
		return failed
	}
	result, err := DismissNotifications(DismissNotificationsParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		FeedID:  body.FeedID,
	})
	if err != nil {
		return feedError(err)
	}
	if result.DismissedCount > 0 {
		var feedIDVal int64
		if body.FeedID != nil {
			feedIDVal = *body.FeedID
		}
		PublishStateChanged(r.deps.EventBus, eventbus.FeedStateChanged{
			UserID: principal.UserID,
			FeedID: feedIDVal,
		})
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) exportOPML(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	c.Header("Content-Type", "text/x-opml; charset=utf-8")
	c.Header("Content-Disposition", `attachment; filename="quark-feeds.opml"`)
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	err := ExportOPML(ExportOPMLParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		Writer:  c.Writer,
	})
	if err != nil && !c.Writer.Written() {
		c.Writer.Header().Del("Content-Type")
		c.Writer.Header().Del("Content-Disposition")
		c.Writer.Header().Del("Cache-Control")
		c.Writer.Header().Del("X-Content-Type-Options")
		return feedError(err)
	}
	return nil
}

func (r *router) previewOPML(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	reader, contentType, failed := readOPMLUpload(c)
	if failed != nil {
		return failed
	}
	result, err := PreviewOPML(OPMLImportParams{
		Ctx:         c.Request.Context(),
		Queries:     r.deps.Database.Queries,
		UserID:      principal.UserID,
		Reader:      reader,
		ContentType: contentType,
		Lookup:      r.deps.lookup,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) importOPML(c *gin.Context) *serverutil.Response {
	if failed := apiutil.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	reader, contentType, failed := readOPMLUpload(c)
	if failed != nil {
		return failed
	}
	result, err := ImportOPML(OPMLImportParams{
		Ctx:         c.Request.Context(),
		Queries:     r.deps.Database.Queries,
		UserID:      principal.UserID,
		Reader:      reader,
		ContentType: contentType,
		Lookup:      r.deps.lookup,
	})
	if err != nil {
		return feedError(err)
	}
	if result.Added > 0 {
		r.publish(principal.UserID, 0, nil)
	}
	return serverutil.Ok().WithData(result)
}

type opmlJSONRequest struct {
	OPML string `json:"opml"`
}

func readOPMLUpload(c *gin.Context) (io.Reader, string, *serverutil.Response) {
	if c.Request.Body == nil {
		return nil, "", feedError(ErrInvalidOPML)
	}
	switch mediaType(c.GetHeader("Content-Type")) {
	case "multipart/form-data":
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxOPMLBodyBytes)
		if err := c.Request.ParseMultipartForm(maxOPMLBytes); err != nil {
			if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
				return nil, "", feedError(ErrOPMLTooLarge)
			}
			return nil, "", feedError(ErrInvalidOPML)
		}
		if c.Request.MultipartForm != nil {
			defer func() { _ = c.Request.MultipartForm.RemoveAll() }()
		}
		fh := firstMultipartFile(c.Request.MultipartForm)
		if fh == nil {
			return nil, "", feedError(ErrInvalidOPML)
		}
		f, err := fh.Open()
		if err != nil {
			return nil, "", feedError(ErrInvalidOPML)
		}
		defer f.Close()
		data, err := io.ReadAll(io.LimitReader(f, maxOPMLBytes+1))
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge || int64(len(data)) > maxOPMLBytes {
			return nil, "", feedError(ErrOPMLTooLarge)
		}
		if err != nil {
			return nil, "", feedError(ErrInvalidOPML)
		}
		return bytes.NewReader(data), fh.Header.Get("Content-Type"), nil
	case "application/json":
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxOPMLBodyBytes)
		var req opmlJSONRequest
		if err := c.ShouldBindJSON(&req); err != nil {
			if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
				return nil, "", feedError(ErrOPMLTooLarge)
			}
			return nil, "", feedError(ErrInvalidOPML)
		}
		if int64(len(req.OPML)) > maxOPMLBytes {
			return nil, "", feedError(ErrOPMLTooLarge)
		}
		if strings.TrimSpace(req.OPML) == "" {
			return nil, "", feedError(ErrInvalidOPML)
		}
		return strings.NewReader(req.OPML), "", nil
	default:
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxOPMLBytes)
		return c.Request.Body, c.GetHeader("Content-Type"), nil
	}
}

func firstMultipartFile(form *multipart.Form) *multipart.FileHeader {
	if form == nil {
		return nil
	}
	for _, key := range []string{"file", "opml"} {
		if files := form.File[key]; len(files) > 0 && files[0] != nil {
			return files[0]
		}
	}
	for _, files := range form.File {
		if len(files) > 0 && files[0] != nil {
			return files[0]
		}
	}
	return nil
}

func parseOptionalBoolQuery(c *gin.Context, key string) (bool, *serverutil.Response) {
	raw, ok := c.GetQuery(key)
	if !ok || raw == "" {
		return false, nil
	}
	v, err := strconv.ParseBool(raw)
	if err != nil {
		return false, serverutil.BadRequest(ErrInvalidQuery)
	}
	return v, nil
}
