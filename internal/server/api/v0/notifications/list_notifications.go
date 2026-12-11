package v0_notifications

import (
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/notificationutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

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
