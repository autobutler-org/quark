package shares

import (
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listShares(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	res, err := List(c.Request.Context(), r.deps, access, c.Query("serial"), c.Query("relPath"))
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) createShare(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body createShareBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(errInvalidBody)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	link, err := Create(c.Request.Context(), r.deps, CreateParams{
		Access:           access,
		DeviceSerial:     body.DeviceSerial,
		RelPath:          body.RelPath,
		ExpiresInSeconds: body.ExpiresInSeconds,
		Password:         body.Password,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(link)
}

func (r *router) updateShare(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return serverutil.BadRequest(errInvalidID)
	}
	var body updateShareBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(errInvalidBody)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	link, err := UpdateExpiry(c.Request.Context(), r.deps, access, id, body.ExpiresInSeconds)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(link)
}

func (r *router) deleteShare(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return serverutil.BadRequest(errInvalidID)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if err := Revoke(c.Request.Context(), r.deps, access, id); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
