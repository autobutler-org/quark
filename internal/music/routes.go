package music

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"strconv"
	"strings"
)

// Deps holds the dependencies used by the music router.
type Deps struct {
	Database *db.DatabaseSqlc
	JobQueue *jobutil.Queue
	Storage  *storageutil.StorageService
}

// AdminDeps holds the dependencies used by the admin music router.
type AdminDeps struct {
	JobQueue *jobutil.Queue
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the route that queues a full library scan. Mount it
// behind middleware.RequireAdmin: a scan reads every device.
func NewAdminRouter(deps AdminDeps) serverutil.Router {
	return &adminRouter{deps: deps}
}

// TracksResponse is a page of tracks and how many the caller can see.
type TracksResponse struct {
	Tracks []Track `json:"tracks"`
	Total  int     `json:"total"`
}

// AlbumsResponse is a page of albums and how many the caller can see.
type AlbumsResponse struct {
	Albums []Album `json:"albums"`
	Total  int     `json:"total"`
}

// ArtistsResponse is a page of album artists and how many the caller can see.
type ArtistsResponse struct {
	Artists []Artist `json:"artists"`
	Total   int      `json:"total"`
}

// GenresResponse is every genre the caller can see.
type GenresResponse struct {
	Genres []Genre `json:"genres"`
}

// SearchResponse is the readable matches, best ranked first.
type SearchResponse struct {
	Results []SearchResult `json:"results"`
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /music/albums": {
		Summary:     "List music albums",
		Description: "Returns a page of albums ordered by album artist and title, and how many there are. An album is listed when the caller can read one of its tracks, and its counts, year and cover come from those tracks alone. coverSerial and coverPath name the track to ask the thumbnail endpoint for.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "artist", In: "query", Description: "Keep one album artist's albums, compared without case; empty names the untagged artist"},
			{Name: "offset", In: "query", Type: "integer", Description: "Albums to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: AlbumsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/artists": {
		Summary:     "List music artists",
		Description: "Returns a page of album artists by name, and how many there are, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "offset", In: "query", Type: "integer", Description: "Artists to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: ArtistsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/genres": {
		Summary:     "List music genres",
		Description: "Returns every genre by name, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Response:    GenresResponse{},
		Errors:      []int{500},
	},
	"POST /music/rescan": {
		Summary:        "Rescan the music library",
		Description:    "Queues a full scan of every device, which reads each changed audio file and drops the tracks whose files are gone. Its progress shows as a music_rescan job. Admin only.",
		Tags:           []string{"music"},
		ResponseStatus: 202,
		Response:       jobutil.Job{},
		Errors:         []int{403, 500},
	},
	"GET /music/search": {
		Summary:     "Search the music library",
		Description: "Matches the query against title, artist, album artist, album and genre, best ranked first, and returns only tracks the caller can read. The snippet is tag text with the matched terms in <b>\u2026</b>; escape it before rendering it as HTML.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "q", In: "query", Required: true, Description: "Search text; FTS5 column filters such as artist:nina pass through"},
			{Name: "limit", In: "query", Type: "integer", Description: "Most results: 50 when absent, at most 200"},
		},
		Response: SearchResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/status": {
		Summary:     "Get the music library's status",
		Description: "Returns how many tracks the caller can read, when the last full scan finished, and the scan pending or running now, so an empty Music page can say \"scanning\" rather than \"no music\".",
		Tags:        []string{"music"},
		Response:    StatusResult{},
		Errors:      []int{500},
	},
	"GET /music/tracks": {
		Summary:     "List music tracks",
		Description: "Returns a sorted page of the tracks the caller can read, and how many there are. The default order is album order: album artist, album, disc, track; every sort breaks ties that way.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "albumKey", In: "query", Description: "Keep one album's tracks"},
			{Name: "artist", In: "query", Description: "Keep one album artist's tracks, compared without case; empty names the untagged artist"},
			{Name: "genre", In: "query", Description: "Keep one genre's tracks, compared without case; empty names the untagged genre"},
			{Name: "sort", In: "query", Description: "Sort key; album order when absent", Enum: []string{"title", "artist", "album", "added", "year"}},
			{Name: "order", In: "query", Description: "Sort direction", Enum: []string{"asc", "desc"}},
			{Name: "offset", In: "query", Type: "integer", Description: "Tracks to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: TracksResponse{},
		Errors:   []int{400, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/music/tracks", r.listTracks),
		serverutil.ApiRoute("GET", "/music/albums", r.listAlbums),
		serverutil.ApiRoute("GET", "/music/artists", r.listArtists),
		serverutil.ApiRoute("GET", "/music/genres", r.listGenres),
		serverutil.ApiRoute("GET", "/music/search", r.searchMusic),
		serverutil.ApiRoute("GET", "/music/status", r.getStatus),
	}, routeOps)
}

// adminRouter holds the route that queues a library scan.
type adminRouter struct {
	deps AdminDeps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/music/rescan", r.rescanLibrary),
	}, routeOps)
}

// queryInt reads a non-negative integer query parameter, 0 when absent.
func queryInt(c *gin.Context, name string) (int, error) {
	raw := c.Query(name)
	if raw == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("%s must be a non-negative integer", name)
	}
	return n, nil
}

// paging reads the offset and limit query parameters.
func paging(c *gin.Context) (offset, limit int, err error) {
	if offset, err = queryInt(c, "offset"); err != nil {
		return 0, 0, err
	}
	limit, err = queryInt(c, "limit")
	return offset, limit, err
}

// optionalQuery is a query parameter that filters when present, even when
// empty: artist= names the untagged artist.
func optionalQuery(c *gin.Context, name string) *string {
	if v, ok := c.GetQuery(name); ok {
		return &v
	}
	return nil
}

func (r *router) getStatus(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := Status(StatusParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Jobs:   r.deps.JobQueue,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listAlbums(c *gin.Context) *serverutil.Response {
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
	result, err := ListAlbums(ListAlbumsParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Artist: optionalQuery(c, "artist"),
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(AlbumsResponse(result))
}

func (r *router) listArtists(c *gin.Context) *serverutil.Response {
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
	result, err := ListArtists(ListArtistsParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(ArtistsResponse(result))
}

func (r *router) listGenres(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListGenres(ListGenresParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(GenresResponse(result))
}

func (r *router) listTracks(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	var descending bool
	switch c.Query("order") {
	case "", "asc":
	case "desc":
		descending = true
	default:
		return serverutil.BadRequest(errors.New("order must be asc or desc"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListTracks(ListTracksParams{
		Ctx:        c.Request.Context(),
		DB:         r.deps.Database.Db,
		Access:     access,
		AlbumKey:   c.Query("albumKey"),
		Artist:     optionalQuery(c, "artist"),
		Genre:      optionalQuery(c, "genre"),
		Sort:       TrackSort(c.Query("sort")),
		Descending: descending,
		Offset:     offset,
		Limit:      limit,
	})
	if errors.Is(err, ErrInvalidSort) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(TracksResponse(result))
}

func (r *adminRouter) rescanLibrary(c *gin.Context) *serverutil.Response {
	result, err := Rescan(RescanParams{
		Ctx:    c.Request.Context(),
		Jobs:   r.deps.JobQueue,
		UserID: apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(result.Job)
}

func (r *router) searchMusic(c *gin.Context) *serverutil.Response {
	query := c.Query("q")
	if strings.TrimSpace(query) == "" {
		return serverutil.BadRequest(errors.New("q is required"))
	}
	limit, err := queryInt(c, "limit")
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
	result, err := Search(SearchParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Query:  query,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(SearchResponse(result))
}
