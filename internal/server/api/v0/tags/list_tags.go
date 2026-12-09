// cspell:ignore phototagutil

package v0_tags

import (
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
func listTags(c *gin.Context) *serverutil.Response {
	deps, userID, failed := callerContext(c)
	if failed != nil {
		return failed
	}
	access, view, failed := callerAccess(c, deps)
	if failed != nil {
		return failed
	}
	result, err := phototagutil.ListTags(phototagutil.ListTagsParams{
		Ctx:        c.Request.Context(),
		Database:   deps.Database(),
		UserID:     userID,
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

var listTagsRoute = serverutil.ApiRoute("GET", "/photos/tags", listTags)
