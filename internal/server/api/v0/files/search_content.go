package v0_files

import (
	"strings"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// ContentSearchResult is the JSON shape for a single content search hit.
type ContentSearchResult struct {
	// Serial is the storage device serial number.
	Serial string `json:"serial"`
	// RelPath is the path to the file relative to the device's FilesDir.
	RelPath string `json:"relPath"`
	// Snippet is a highlighted excerpt around the matched terms.
	// Matched terms are enclosed in <b> tags.
	Snippet string `json:"snippet"`
}

func (r *router) searchContent(c *gin.Context) *serverutil.Response {
	q := strings.TrimSpace(c.Query("q"))
	if q == "" {
		return serverutil.BadRequest(nil)
	}

	limit := searchutil.ParseLimit(c.Query("limit"))

	if r.deps.Database == nil || r.deps.Database.Db == nil {
		return serverutil.InternalServerError(v0.ErrDatabaseUnavailable)
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	found, err := searchutil.SearchReadable(searchutil.SearchReadableParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Query:  q,
		Limit:  limit,
		Access: access,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	results := found.Results

	out := make([]ContentSearchResult, len(results))
	for i, hit := range results {
		out[i] = ContentSearchResult{
			Serial:  hit.Serial,
			RelPath: hit.RelPath,
			Snippet: hit.Snippet,
		}
	}
	return serverutil.Ok().WithData(out)
}
