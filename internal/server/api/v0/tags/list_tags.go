// cspell:ignore phototagutil

package v0_tags

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/gin-gonic/gin"
)

// listTags godoc
// @Summary List the caller's photo tags
// @Description Returns the caller's own tags, ordered by name ignoring case, each with how many photos carry it. A count leaves out photos the caller cannot read and photos in the caller's archive or private collection. Another account's tags never appear, for an admin too.
// @Tags photo-tags
// @Produce json
// @Success 200 {array} tagCountJSON
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags [get]
func (r *router) listTags(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	access, view, failed := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	result, err := phototagutil.ListTags(phototagutil.ListTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
	})
	if err != nil {
		return tagError(err)
	}
	tags := make([]tagCountJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, tagCountJSON{
			ID:        tag.Tag.ID,
			Name:      tag.Tag.Name,
			Count:     tag.Count,
			CreatedAt: sqlutil.FormatTime(tag.Tag.CreatedAt),
		})
	}
	return serverutil.Ok().WithData(tags)
}
