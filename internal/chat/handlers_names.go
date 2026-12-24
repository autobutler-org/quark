package chat

import (
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listNicknames(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := ListNicknames(c.Request.Context(), r.deps.Database)
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) setNickname(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "nickname"); limited != nil {
		return limited
	}
	var body setNicknameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidNickname)
	}
	result, err := SetNickname(SetNicknameParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal, Nickname: body.Nickname,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) clearNickname(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	// An id that is no number names no account, which has no nickname to clear.
	userID, _ := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err := ClearNickname(c.Request.Context(), r.deps.Database, r.deps.EventBus, principal, userID); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) setLabel(c *gin.Context) *serverutil.Response {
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
	if limited := r.rateLimited(principal, "label"); limited != nil {
		return limited
	}
	var body setLabelBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidLabel)
	}
	result, err := SetLabel(SetLabelParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal, ChannelID: id, Label: body.Label,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) clearLabel(c *gin.Context) *serverutil.Response {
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
	userID, _ := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err := ClearLabel(c.Request.Context(), r.deps.Database, r.deps.EventBus, principal, id, userID); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
