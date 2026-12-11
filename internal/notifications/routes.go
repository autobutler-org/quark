package notifications

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
	"time"
)

// Deps holds the dependencies required by the notifications router.
type Deps struct {
	Database *db.DatabaseSqlc
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /notifications": {
		Summary:     "List your notifications",
		Description: "Returns the caller's current notifications. The list is derived on each request and not stored, so a notification is there for as long as its condition holds. An admin gets backup_due while no snapshot-backup drive holds a complete backup run, and backup_stale, with lastBackupAt, once the newest run on any of them is 30 days old; other accounts get neither. The runs are read from each drive's backup folders as last scanned, so a drive that is away still counts, and deleting or pruning its last run brings backup_due back. A type listed in the caller's disabledNotifications setting (PUT /settings/me) is left out. link is the app route to open. There is no notification event: refetch on backup_completed and backup_deleted, after changing your own settings, and when the app comes back to the foreground.",
		Tags:        []string{"notifications"},
		Response:    ListResult{},
		Errors:      []int{401, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/notifications", r.listNotifications),
	}, routeOps)
}

func (r *router) listNotifications(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	queries := r.deps.Database.Queries
	settings, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: principal.UserID})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := List(c.Request.Context(), ListParams{
		Queries:  queries,
		IsAdmin:  principal.IsAdmin,
		Disabled: settings.Settings.DisabledNotifications,
		Now:      time.Now(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
