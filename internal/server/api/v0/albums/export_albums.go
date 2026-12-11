package v0_albums

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) exportAlbums(c *gin.Context) *serverutil.Response {
	var req exportAlbumsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid export request"))
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := albumexportutil.StartExport(albumexportutil.StartExportParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		Registry: r.deps.VFSRegistry,
		Queue:    r.deps.JobQueue,
		Access:   access,
		AlbumIDs: req.AlbumIDs,
		Library:  req.Library,
		Serial:   req.DeviceSerial,
		Folder:   req.Folder,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.RelPath, DeviceSerial: result.Serial})
	}
	return serverutil.Accepted().WithData(AlbumExportJSON{
		JobID:        result.JobID,
		DeviceSerial: result.Serial,
		RelPath:      result.RelPath,
	})
}
