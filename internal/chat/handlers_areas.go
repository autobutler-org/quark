package chat

import (
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listAreas(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := ListAreas(ListAreasParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) createArea(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "areas"); limited != nil {
		return limited
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxAreaRequestBytes)
	var body createAreaBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidAreaName)
	}
	area, err := CreateArea(CreateAreaParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		Name:      body.Name,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(area)
}

func (r *router) renameArea(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "areas"); limited != nil {
		return limited
	}
	id, failed := areaID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxAreaRequestBytes)
	var body renameAreaBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidAreaName)
	}
	area, err := RenameArea(RenameAreaParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		AreaID:    id,
		Name:      body.Name,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(area)
}

func (r *router) reorderAreas(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "areas"); limited != nil {
		return limited
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxAreaRequestBytes)
	var body reorderAreasBody
	if err := c.ShouldBindJSON(&body); err != nil || body.AreaIDs == nil {
		return serverutil.BadRequest(ErrInvalidAreaOrder)
	}
	result, err := ReorderAreas(ReorderAreasParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		AreaIDs:   body.AreaIDs,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) deleteArea(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "areas"); limited != nil {
		return limited
	}
	id, failed := areaID(c)
	if failed != nil {
		return failed
	}
	if err := DeleteArea(DeleteAreaParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		AreaID:    id,
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func areaID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("areaId"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrAreaNotFound)
	}
	return id, nil
}
