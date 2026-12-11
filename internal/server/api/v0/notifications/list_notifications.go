package v0_notifications

import (
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/notificationutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// listNotifications godoc
// @Summary List your notifications
// @Description Returns the caller's current notifications. The list is derived on each request and not stored, so a notification is there for as long as its condition holds. An admin gets backup_due while no snapshot-backup drive holds a complete backup run, and backup_stale, with lastBackupAt, once the newest run on any of them is 30 days old; other accounts get neither. The runs are read from each drive's backup folders as last scanned, so a drive that is away still counts, and deleting or pruning its last run brings backup_due back. A type listed in the caller's disabledNotifications setting (PUT /settings/me) is left out. link is the app route to open. There is no notification event: refetch on backup_completed and backup_deleted, after changing your own settings, and when the app comes back to the foreground.
// @Tags notifications
// @Produce json
// @Success 200 {object} notificationutil.ListResult
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /notifications [get]
func (r *router) listNotifications(c *gin.Context) *serverutil.Response {
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	queries := r.deps.Database.Queries
	settings, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: principal.UserID})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := notificationutil.List(c.Request.Context(), notificationutil.ListParams{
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
