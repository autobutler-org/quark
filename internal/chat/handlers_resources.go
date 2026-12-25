package chat

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listResources(c *gin.Context) *serverutil.Response {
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
	result, err := ListResources(ListResourcesParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) addResource(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "resources"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxResourceRequestBytes)
	var body addResourceBody
	if err := c.ShouldBindJSON(&body); err != nil {
		if tooLarge := new(http.MaxBytesError); errors.As(err, &tooLarge) {
			return chatError(ErrResourceTooLarge)
		}
		return serverutil.BadRequest(ErrInvalidResource)
	}
	result, err := AddResource(AddResourceParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		ChannelID: id, KeyVersion: body.KeyVersion, Ciphertext: body.Ciphertext, Nonce: body.Nonce,
		Signature: body.Signature, SigningPubKey: body.SigningPubKey,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result)
}

func (r *router) removeResource(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "resources"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	resID, err := strconv.ParseInt(c.Param("resourceId"), 10, 64)
	if err != nil || resID <= 0 {
		return serverutil.NotFound(ErrResourceNotFound)
	}
	if err := RemoveResource(RemoveResourceParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		ChannelID: id, ResourceID: resID,
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
