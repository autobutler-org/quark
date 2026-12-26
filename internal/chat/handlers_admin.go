package chat

import (
	"errors"
	"io"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getAdminOverview(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := GetAdminOverview(GetAdminOverviewParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listAdminEvents(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	limit := apiutil.ParseLimit(c)
	result, err := ListAdminEvents(ListAdminEventsParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
		Before:    before,
		Limit:     limit,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) transferChannelOwnership(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if !principal.IsAdmin {
		return chatError(ErrChatAdminOnly)
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxAdminRequestBytes)
	var body transferChannelOwnershipBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	result, err := TransferChannelOwnership(TransferChannelOwnershipParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		UserID:    body.UserID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) removeUserFromChannels(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if !principal.IsAdmin {
		return chatError(ErrChatAdminOnly)
	}
	userID, err := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err != nil || userID <= 0 {
		return serverutil.NotFound(accessutil.ErrPrincipalNotFound)
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxAdminRequestBytes)
	var body removeUserFromChannelsBody
	if err := c.ShouldBindJSON(&body); err != nil && !errors.Is(err, io.EOF) {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	result, err := RemoveUserFromChannels(RemoveUserFromChannelsParams{
		Ctx:                       c.Request.Context(),
		Database:                  r.deps.Database,
		EventBus:                  r.deps.EventBus,
		Principal:                 principal,
		UserID:                    userID,
		TransferOwnershipToUserID: body.TransferOwnershipToUserID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}
