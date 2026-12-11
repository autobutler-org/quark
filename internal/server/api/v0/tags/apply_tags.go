// cspell:ignore phototagutil

package v0_tags

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) applyTags(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	var req applyTagsRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	access, view, failed := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	photos := make([]phototagutil.Photo, 0, len(req.Photos))
	for _, photo := range req.Photos {
		photos = append(photos, phototagutil.Photo{DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath})
	}
	result, err := phototagutil.ApplyTags(phototagutil.ApplyTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Photos:     photos,
		Add:        req.Add,
		Remove:     req.Remove,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	response := applyTagsResponse{Tagged: result.Updated, Skipped: result.Skipped, Tags: make([]tagJSON, 0, len(result.Added))}
	for _, tag := range result.Added {
		response.Tags = append(response.Tags, toTagJSON(tag))
	}
	return serverutil.Ok().WithData(response)
}
