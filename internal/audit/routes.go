package audit

import (
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// DefaultPageSize is how many events a list route returns when the request
// names no limit.
const DefaultPageSize = 50

// Deps holds the dependencies required by the audit routers.
type Deps struct {
	Database *db.DatabaseSqlc
}

// NewRouter returns the router for /api/v0/account/activity: what any
// signed-in account reads about itself.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps, view: ViewAccount, path: "/account/activity"}
}

// NewAdminRouter returns the router for /api/v0/admin/activity: the whole
// log. Mount it behind the admin middleware.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &router{deps: deps, view: ViewHousehold, path: "/admin/activity"}
}

// EventResponse is one event as the list routes send it.
type EventResponse struct {
	// ID grows with every event. The oldest one on a page is the next page's
	// before.
	ID         int64     `json:"id"`
	OccurredAt time.Time `json:"occurredAt"`
	// Actor is the username of who did it, as it was then. Empty means the
	// Quark itself.
	Actor string `json:"actor"`
	// Target is the username of the account it was done to, as it was then.
	// Empty means the whole Quark.
	Target string `json:"target"`
	// Action names what happened, such as account.promoted_admin.
	Action string `json:"action"`
	// Scope says what was acted on: a path, or group:Parents.
	Scope  string `json:"scope"`
	Reason string `json:"reason"`
	// Metadata is structured detail, never a secret.
	Metadata map[string]any `json:"metadata"`
}

// ListResponse is a page of events, newest first.
type ListResponse struct {
	// Events is never nil.
	Events []EventResponse `json:"events"`
	// NextBefore is the before to ask the next, older page with. It is left
	// out when this page was not full, so there is nothing older.
	NextBefore int64 `json:"nextBefore,omitempty"`
}

type seenBody struct {
	// EventID is the newest event the account has looked at.
	EventID int64 `json:"eventId"`
}

var pageParams = []serverutil.ParamSpec{
	{Name: "before", In: "query", Type: "integer", Description: "The nextBefore of the page before; omit for the newest events"},
	{Name: "limit", In: "query", Type: "integer", Description: "How many events to return, 1 to 200. Default 50"},
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /account/activity": {
		Summary:     "List what was done to your account",
		Description: "Returns the audit events whose target is the caller, newest first (#5448): what an admin did to the account, its sharing or its links, and changes to how it signs in. It never returns an event about another account. Page with before and limit; nextBefore is absent on the last page. No route edits or deletes an event.",
		Tags:        []string{"audit"},
		Params:      pageParams,
		Response:    ListResponse{},
		Errors:      []int{400, 401, 500},
	},
	"PUT /account/activity/seen": {
		Summary:         "Mark your account activity as seen",
		Description:     "Records the newest event the caller has looked at in its account activity, so GET /notifications stops listing account_activity for it and the events before it. The mark never moves back.",
		Tags:            []string{"audit"},
		Request:         seenBody{},
		RequestRequired: true,
		RequestDesc:     "eventId: the id of the newest event shown",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 401, 500},
	},
	"GET /admin/activity": {
		Summary:     "List every account's audit events",
		Description: "Admin-only (#5448): the household's audit log, newest first. category keeps one group of actions: accounts (accounts and group membership), security (password and recovery changes) or sharing (an admin changing someone's sharing or removing their link). account keeps the events that username did or that were done to it. Page with before and limit; nextBefore is absent on the last page. Scope names a folder at most, never a file's contents. No route edits or deletes an event.",
		Tags:        []string{"audit"},
		Params: append([]serverutil.ParamSpec{
			{Name: "category", In: "query", Type: "string", Description: "Keep one group of actions", Enum: []string{CategoryAccounts, CategorySecurity, CategorySharing}},
			{Name: "account", In: "query", Type: "string", Description: "Keep the events this username did or that were done to it"},
		}, pageParams...),
		Response: ListResponse{},
		Errors:   []int{400, 401, 403, 500},
	},
	"PUT /admin/activity/seen": {
		Summary:         "Mark the activity log as seen",
		Description:     "Admin-only. Records the newest event the caller has looked at in the activity log, so GET /notifications stops listing household_activity for it and the events before it. The mark never moves back.",
		Tags:            []string{"audit"},
		Request:         seenBody{},
		RequestRequired: true,
		RequestDesc:     "eventId: the id of the newest event shown",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 401, 403, 500},
	},
}

type router struct {
	deps Deps
	view View
	path string
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", r.path, r.list),
		serverutil.ApiRoute("PUT", r.path+"/seen", r.markSeen),
	}, routeOps)
}

func (r *router) list(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	params := ListParams{Limit: DefaultPageSize}
	if raw := c.Query("before"); raw != "" {
		before, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || before < 0 {
			return serverutil.BadRequest(errors.New("before is not an event id"))
		}
		params.BeforeID = before
	}
	if raw := c.Query("limit"); raw != "" {
		limit, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || limit < 1 || limit > MaxPageSize {
			return serverutil.BadRequest(fmt.Errorf("limit is not a number from 1 to %d", MaxPageSize))
		}
		params.Limit = limit
	}
	queries := r.deps.Database.Queries
	var events []Event
	var err error
	if r.view == ViewHousehold {
		params.Account = c.Query("account")
		if category := c.Query("category"); category != "" {
			actions, ok := CategoryActions(category)
			if !ok {
				return serverutil.BadRequest(fmt.Errorf("unknown category %q", category))
			}
			params.Actions = actions
		}
		events, err = List(c.Request.Context(), queries, params)
	} else {
		events, err = ListForAccount(c.Request.Context(), queries, userID, params)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result := ListResponse{Events: make([]EventResponse, 0, len(events))}
	for _, event := range events {
		result.Events = append(result.Events, EventResponse{
			ID:         event.ID,
			OccurredAt: event.OccurredAt,
			Actor:      event.Actor.Username,
			Target:     event.Target.Username,
			Action:     event.Action,
			Scope:      event.Scope,
			Reason:     event.Reason,
			Metadata:   event.Metadata,
		})
	}
	if int64(len(events)) == params.Limit {
		result.NextBefore = events[len(events)-1].ID
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) markSeen(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req seenBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if req.EventID < 1 {
		return serverutil.BadRequest(errors.New("eventId is not an event id"))
	}
	if err := MarkSeen(c.Request.Context(), r.deps.Database.Queries, userID, r.view, req.EventID); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
