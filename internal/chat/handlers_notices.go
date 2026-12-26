package chat

import (
	"context"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// PostSystemNotice posts a local system notice using the router's configured
// database and event bus (#3566, #5550).
func (r *router) PostSystemNotice(ctx context.Context, category, dedupeKey, summary string) (*SystemNotice, error) {
	return PostSystemNotice(ctx, r.deps.Database, r.deps.EventBus, category, dedupeKey, summary)
}

func (r *router) getNoticeSettings(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := GetSystemNoticeSettings(c.Request.Context(), r.deps.Database, principal)
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) putNoticeSettings(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if !principal.IsAdmin {
		return chatError(ErrNoticeSettingsAdminOnly)
	}
	if limited := r.rateLimited(principal, "notices_settings"); limited != nil {
		return limited
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxNoticeSettingsRequestBytes)
	var body updateNoticeSettingsBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidNoticeSettings)
	}
	result, err := UpdateSystemNoticeSettings(UpdateSystemNoticeSettingsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		Principal:  principal,
		Enabled:    body.Enabled,
		ChannelID:  body.ChannelID,
		Categories: body.Categories,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listNotices(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	limit := apiutil.ParseLimit(c)
	result, err := ListSystemNotices(ListSystemNoticesParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
		ChannelID: id,
		Before:    before,
		Limit:     limit,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}
