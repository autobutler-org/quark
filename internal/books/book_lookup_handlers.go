package books

// cspell:ignore qdict Kaikki

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

const (
	// lookupRate and lookupBurst bound per-account dictionary lookups per
	// second — generous for interactive reading while preventing abuse.
	lookupRate  = 10.0
	lookupBurst = 30
	// maxBookLookupRequestBytes bounds the JSON body of a lookup request.
	maxBookLookupRequestBytes = 4 << 10
)

// bookLookupRequest is the POST /api/v0/books/dictionary/lookup JSON body.
// Sending the word in a POST body rather than a URL query string keeps queried
// words out of serverutil.AccessLogger() and reverse-proxy logs (#4879).
type bookLookupRequest struct {
	Word string `json:"word" binding:"required"`
	Lang string `json:"lang,omitempty"`
}

// listBookDictionariesResponse lists every installed .qdict pack on disk.
type listBookDictionariesResponse struct {
	Packs []BookLookupInstalledPack `json:"packs"`
}

// listBookDictionaryCatalogResponse lists the remote catalog alongside what is
// currently installed on disk.
type listBookDictionaryCatalogResponse struct {
	Packs     []BookLookupCatalogPack   `json:"packs"`
	Installed []BookLookupInstalledPack `json:"installed"`
}

// installBookDictionaryRequest names a catalog pack to download and install.
type installBookDictionaryRequest struct {
	PackID string `json:"packId" binding:"required"`
}

// installBookDictionaryResponse returns the queued install job id.
type installBookDictionaryResponse struct {
	JobID int64 `json:"jobId"`
}

// AdminDeps holds the dependencies for the /api/v0/books admin dictionary
// pack router, mounted behind middleware.RequireAdmin.
type AdminDeps struct {
	EventBus     *eventbus.Bus
	JobQueue     *jobutil.Queue
	Dictionaries *BookLookupPackSource
}

type adminRouter struct {
	deps AdminDeps
}

// NewAdminRouter returns the admin-only dictionary pack management routes
// (catalog, install, remove). Mount behind middleware.RequireAdmin.
func NewAdminRouter(deps AdminDeps) serverutil.Router {
	if deps.Dictionaries == nil {
		deps.Dictionaries = NewBookLookupPackSource()
	}
	return &adminRouter{deps: deps}
}

var lookupRouteOps = map[string]serverutil.OperationSpec{
	"POST /books/dictionary/lookup": {
		Summary: "Look up a word in an installed local dictionary",
		Description: "Looks up a word or short phrase (1 to 4 words, at most 128 bytes) against the Quark's installed local .qdict dictionary pack with zero external network requests. " +
			"The word is sent in the JSON body rather than a query string so it never appears in access logs, reverse-proxy logs, or server logs, and answers carry Cache-Control: no-store. " +
			"Resolves exact headwords, inflected forms via form_of/alt_of aliases, English possessives, hyphenated forms, and diacritic-folded matches. " +
			"When no pack is installed for the requested language, answers 200 with found=false and packMissing=true.",
		Tags:            []string{"books"},
		Request:         bookLookupRequest{},
		RequestRequired: true,
		RequestDesc:     "Word and optional language code to look up",
		Response:        BookLookupResponse{},
		Errors:          []int{400, 429, 500},
	},
	"GET /books/dictionaries": {
		Summary:     "List installed local dictionary packs",
		Description: "Lists every .qdict dictionary pack currently installed on the Quark. Reads only the local dictionaries directory and never contacts the network.",
		Tags:        []string{"books"},
		Response:    listBookDictionariesResponse{},
		Errors:      []int{500},
	},
}

var adminLookupRouteOps = map[string]serverutil.OperationSpec{
	"GET /books/dictionaries/catalog": {
		Summary:     "List downloadable dictionary packs and installed packs",
		Description: "Admin only. Fetches the dictionary pack catalog and lists every downloadable per-language .qdict pack alongside the packs currently installed on the Quark. Answers 503 when the catalog cannot be reached.",
		Tags:        []string{"books"},
		Response:    listBookDictionaryCatalogResponse{},
		Errors:      []int{500, 503},
	},
	"POST /books/dictionaries": {
		Summary:         "Install a dictionary pack",
		Description:     "Admin only. Queues a background job (kind dictionary-pack-install) that streams one per-language .qdict pack from the catalog into staging, verifies its exact byte size, SHA-256 checksum, format, and open license, and swaps it in atomically. Publishes dictionary_packs_changed when complete. 404 for an unknown pack id, 503 when the catalog cannot be reached.",
		Tags:            []string{"books"},
		Request:         installBookDictionaryRequest{},
		RequestRequired: true,
		RequestDesc:     "The catalog pack id to install",
		Response:        installBookDictionaryResponse{},
		Errors:          []int{400, 404, 500, 503},
	},
	"DELETE /books/dictionaries/{lang}": {
		Summary:     "Remove an installed dictionary pack",
		Description: "Admin only. Removes the installed .qdict pack for the named language and publishes dictionary_packs_changed. Removing a pack that is not installed succeeds with the remaining installed packs.",
		Tags:        []string{"books"},
		Params: []serverutil.ParamSpec{
			{Name: "lang", In: "path", Required: true, Description: "Language pack code, such as en, es, or fr"},
		},
		Response: listBookDictionariesResponse{},
		Errors:   []int{400, 500},
	},
}

func (r *router) lookupRoutes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/books/dictionary/lookup", r.lookupDictionaryWord),
		serverutil.ApiRoute("GET", "/books/dictionaries", r.listInstalledDictionaries),
	}, lookupRouteOps)
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/books/dictionaries/catalog", r.listDictionaryCatalog),
		serverutil.ApiRoute("POST", "/books/dictionaries", r.installDictionaryPack),
		serverutil.ApiRoute("DELETE", "/books/dictionaries/:lang", r.removeDictionaryPack),
	}, adminLookupRouteOps)
}

func (r *router) lookupDictionaryWord(c *gin.Context) *serverutil.Response {
	c.Header("Cache-Control", "no-store")
	if r.deps.LookupRateLimiter != nil {
		key := fmt.Sprintf("user:%d", apiutil.OptionalCallerID(c))
		if key == "user:0" {
			key = "ip:" + c.ClientIP()
		}
		if !r.deps.LookupRateLimiter.Allow(key) {
			c.Header("Retry-After", "1")
			return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(errors.New("too many dictionary lookups; try again in a moment"))
		}
	}

	var req bookLookupRequest
	dec := json.NewDecoder(io.LimitReader(c.Request.Body, maxBookLookupRequestBytes))
	if err := dec.Decode(&req); err != nil {
		return serverutil.BadRequest(errors.New("request body must be valid JSON with a word field"))
	}
	res, err := r.deps.Dictionaries.Lookup(req.Word, req.Lang)
	if errors.Is(err, ErrInvalidLookupWord) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) listInstalledDictionaries(c *gin.Context) *serverutil.Response {
	packs, err := r.deps.Dictionaries.Installed()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(listBookDictionariesResponse{Packs: packs})
}

func (r *adminRouter) listDictionaryCatalog(c *gin.Context) *serverutil.Response {
	installed, err := r.deps.Dictionaries.Installed()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	packs, err := r.deps.Dictionaries.Catalog(c.Request.Context())
	if errors.Is(err, ErrLookupCatalogUnavailable) {
		return serverutil.ServiceUnavailable(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(listBookDictionaryCatalogResponse{
		Packs:     packs,
		Installed: installed,
	})
}

func (r *adminRouter) installDictionaryPack(c *gin.Context) *serverutil.Response {
	var req installBookDictionaryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if r.deps.JobQueue == nil {
		return serverutil.ServiceUnavailable(errors.New("job queue unavailable"))
	}
	jobID, err := r.deps.Dictionaries.StartInstall(
		c.Request.Context(),
		r.deps.JobQueue,
		req.PackID,
		apiutil.OptionalCallerID(c),
	)
	switch {
	case errors.Is(err, ErrUnknownLookupPack):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrLookupCatalogUnavailable):
		return serverutil.ServiceUnavailable(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(installBookDictionaryResponse{JobID: jobID})
}

func (r *adminRouter) removeDictionaryPack(c *gin.Context) *serverutil.Response {
	lang := NormalizeLookupPackID(c.Param("lang"))
	if lang == "" {
		return serverutil.BadRequest(errors.New("invalid dictionary language code"))
	}
	if _, err := r.deps.Dictionaries.Remove(lang, r.deps.EventBus); err != nil {
		return serverutil.InternalServerError(err)
	}
	packs, err := r.deps.Dictionaries.Installed()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(listBookDictionariesResponse{Packs: packs})
}
