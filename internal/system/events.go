package system

import (
	"context"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"net/http"
	"sync"
)

// EventsDeps holds the dependencies required by the /api/v1/events eventsRouter.
type EventsDeps struct {
	AccessCache *accessutil.Cache
	Background  *sync.WaitGroup
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	// Presence counts each account's live sockets for chat presence
	// (#4636). Nil counts nothing.
	Presence *chat.PresenceTracker
	// OpenApps counts the live sockets of each push device, so a Mac with the
	// app open is not also sent a push (#5901). Nil counts nothing.
	OpenApps *push.OpenApps
	// Shutdown is closed when the server begins graceful shutdown (#2970).
	// Open event sockets close with websocket.StatusServiceRestart (1012) so
	// clients reconnect immediately. Nil disables shutdown notifications.
	Shutdown <-chan struct{}
	Storage  *storageutil.StorageService
}

func NewEventsRouter(deps EventsDeps) serverutil.Router {
	return &eventsRouter{deps: deps}
}

// reload returns a stream's access as of the event with sequence number seq,
// and false when the stream must close: its account was turned off or
// deleted (#1909), its admin role changed since it connected (#1910), or the
// answer could not be had. A demoted admin's stream would otherwise stay
// unfiltered, and a promoted account's would stay filtered; a failed load
// closes rather than filter against a stale snapshot, and requireAuth decides
// when the app reconnects.
//
// Every stream of the account shares one load per change through the access
// cache (#2764). A stream with no account behind it, as background principals
// and tests have, keeps what it has.
func (r *eventsRouter) reload(ctx context.Context, access accessutil.Access, seq uint64) (accessutil.Access, bool) {
	principal := access.Principal()
	if principal.UserID == 0 {
		return access, true
	}
	cache := r.deps.AccessCache
	if cache == nil {
		return access, false
	}
	result, err := cache.Get(accessutil.CacheGetParams{
		Ctx:      ctx,
		Database: r.deps.Database,
		Storage:  r.deps.Storage,
		Bus:      r.deps.EventBus,
		UserID:   principal.UserID,
		Seq:      seq,
	})
	if err != nil || !result.Active || result.Access.Principal().IsAdmin != principal.IsAdmin {
		return access, false
	}
	return result.Access, true
}

var eventsRouteOps = map[string]serverutil.OperationSpec{
	"GET /events": {
		Summary:     "Stream real-time file/device events",
		Description: "Upgrades the connection to WebSocket and pushes JSON events for file system mutations (upload, delete, move, new_folder). Each connection hears only events about paths its user can read; admins hear every event. A live connection makes its account online in chat (GET /chat/presence). A connection closes once its account is turned off, deleted, promoted or demoted.",
		Tags:        []string{"events"},
		Params: []serverutil.ParamSpec{
			{Name: "pushDevice", In: "query", Description: "The deviceId this app registered with PUT /push/tokens. A Mac connected under one shows its own chat alerts, and is sent no push."},
		},
		ResponseStatus: 101,
		ResponseDesc:   "Switching Protocols",
		Response:       "",
		Errors:         []int{400},
	},
}

func (r *eventsRouter) streamEvents(c *gin.Context) {
	if r.deps.EventBus == nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	select {
	case <-r.deps.Shutdown:
		c.Status(http.StatusServiceUnavailable)
		return
	default:
	}
	if r.deps.Background != nil {
		r.deps.Background.Add(1)
		defer r.deps.Background.Done()
	}

	// Subscribe before loading, so a change committed after the load is
	// still heard and reloads it. The subscriber ID only has to be unique
	// within the bus, so mint it per connection rather than from a
	// package-global counter (#1674).
	ch, unsub := r.deps.EventBus.SubscribeLossy(uuid.NewString())
	defer unsub()

	// The filter runs here rather than in the bus: the file index, content
	// indexer and backup sync subscribe to the same bus and must keep hearing
	// everything (#1906). The snapshot is loaded once per connection, and an
	// admin's load makes no query.
	access, err := accessutil.LoadRequest(c, r.deps.Database, r.deps.Storage)
	if err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}

	// InsecureSkipVerify disables the websocket library's built-in origin check.
	// The Flutter web app is served from a different origin than the API server,
	// so the default check (Origin == Host) always fails with 403.
	// Auth is already enforced via the requireAuth middleware (?token= / Bearer).
	conn, err := websocket.Accept(c.Writer, c.Request, &websocket.AcceptOptions{
		InsecureSkipVerify: true,
	})
	if err != nil {
		c.Status(http.StatusBadRequest)
		return
	}
	// Best-effort: the handler is unwinding, so a failed close has nowhere to go.
	defer func() { _ = conn.CloseNow() }()
	// A live socket is what makes its account online in chat (#4636).
	defer r.deps.Presence.Connect(access.Principal().UserID)()
	defer r.deps.OpenApps.Connect(access.Principal().UserID, c.Query("pushDevice"))()

	ctx := conn.CloseRead(c.Request.Context())
	for {
		select {
		case <-r.deps.Shutdown:
			_ = conn.Close(websocket.StatusServiceRestart, "server restarting")
			return
		case <-ctx.Done():
			return
		case evt, ok := <-ch:
			if !ok {
				return
			}
			// requireAuth checked the account only when the socket opened, and
			// rows may have changed since, so a change, or a resync standing in
			// for changes this socket missed, reloads before this event is
			// filtered. An account turned off, deleted, promoted or demoted
			// stops hearing events: the app reconnects and is refused, or is
			// filtered for its new role.
			previous := access
			switch evt.Kind {
			case eventbus.EventAccountChanged, eventbus.EventAccessChanged, eventbus.EventAlbumsChanged, eventbus.EventResync:
				if access, ok = r.reload(ctx, access, evt.Seq); !ok {
					return
				}
			}
			filtered := accessutil.FilterEvent(accessutil.FilterEventParams{
				Access:   access,
				Previous: previous,
				Event:    evt,
			})
			if !filtered.Deliver {
				continue
			}
			if err := wsjson.Write(ctx, conn, filtered.Event); err != nil {
				return
			}
		}
	}
}

type eventsRouter struct {
	deps EventsDeps
}

func (r *eventsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.NewRoute("GET", "/events", r.streamEvents, serverutil.WithQueryToken()),
	}, eventsRouteOps)
}
