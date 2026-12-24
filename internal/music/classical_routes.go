package music

import (
	"errors"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// ComposersResponse is a page of credited composers and how many the caller
// can see.
type ComposersResponse struct {
	Composers []Composer `json:"composers"`
	Total     int        `json:"total"`
}

// WorksResponse is a page of grouped musical works and how many the caller can
// see.
type WorksResponse struct {
	Works []Work `json:"works"`
	Total int    `json:"total"`
}

var classicalRouteOps = map[string]serverutil.OperationSpec{
	"GET /music/composers": {
		Summary:     "List classical music composers",
		Description: "Returns a page of credited composers derived from embedded file tags, sorted by composer sort name when tagged and by display name otherwise. Counts and covers reflect only tracks the caller can read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "offset", In: "query", Type: "integer", Description: "Composers to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: ComposersResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/works": {
		Summary:     "List classical musical works",
		Description: "Returns a page of musical works grouped from embedded WORK or shared GROUPING tags, optionally filtered to one composer. Counts and covers reflect only tracks the caller can read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "composer", In: "query", Description: "Keep works credited to one composer, compared without case"},
			{Name: "offset", In: "query", Type: "integer", Description: "Works to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: WorksResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/works/{workKey}": {
		Summary:     "Get a classical work and its recordings",
		Description: "Returns one musical work together with every recording the caller can read, each containing its movement tracks in playback order. Returns 404 when no readable tracks exist for workKey.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "workKey", In: "path", Required: true, Description: "Canonical work key from GET /music/works or a track's workKey"},
		},
		Response: WorkDetail{},
		Errors:   []int{404, 500},
	},
	"GET /music/people/{name}": {
		Summary:     "Get a musician's roles, works, recordings, and albums",
		Description: "Returns a multi-role view for one person across composer, conductor, ensemble, soloist, performer, and album artist credits over the tracks the caller can read. Returns 404 when the caller can read nothing crediting this person.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Musician or ensemble name, matched without case"},
		},
		Response: PersonDetail{},
		Errors:   []int{404, 500},
	},
}

func (r *router) listComposers(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListComposers(ListComposersParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(ComposersResponse(result))
}

func (r *router) listWorks(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListWorks(ListWorksParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Access:   access,
		Composer: optionalQuery(c, "composer"),
		Offset:   offset,
		Limit:    limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(WorksResponse(result))
}

func (r *router) getWork(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := GetWork(GetWorkParams{
		Ctx:     c.Request.Context(),
		DB:      r.deps.Database.Db,
		Access:  access,
		WorkKey: c.Param("workKey"),
	})
	if errors.Is(err, ErrWorkNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getPerson(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := GetPerson(GetPersonParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Name:   c.Param("name"),
	})
	if errors.Is(err, ErrPersonNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
