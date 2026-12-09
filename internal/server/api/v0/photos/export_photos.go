package v0_photos

// cspell:ignore photoexportutil

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// exportPhotos godoc
// @Summary Export photos as new files: size, format, quality and metadata
// @Description Writes each photo anew as a new file, beside the photo under its name followed by " (export)" (numbered " (1)", " (2)", ... when taken) or in the folder given; the photos are never touched (#4209). The export is upright, scaled down to longEdge and never up, in JPEG (quality 1-100, default 90) or PNG, with the EXIF metadata allows: keep, remove-location (the default) or remove-location-camera. An edit saved over a photo is exported as edited. One photo is exported in the request and answered with the new file; several are a photo-file-export job, answered 202 with its id. webp, avif and heic are 422: the Quark cannot encode them. Needs read access on each photo and write access on where its export goes.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body exportPhotosRequest true "Photos, options and destination"
// @Success 200 {object} exportPhotosResponse "One photo, exported"
// @Success 202 {object} exportPhotosResponse "Several photos, queued"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: the caller cannot add files there"
// @Failure 404 {object} serverutil.Response "No such photo, or no such folder"
// @Failure 409 {object} serverutil.Response "No free name for the export"
// @Failure 415 {object} serverutil.Response "The Quark cannot read the photo"
// @Failure 422 {object} serverutil.Response "The Quark cannot encode that format"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/export [post]
func exportPhotos(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req exportPhotosRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid export request"))
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	if len(req.Photos) != 1 {
		view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		for _, photo := range req.Photos {
			if !view.Servable(photo.Serial, photo.RelPath) {
				return serverutil.NotFound(errNoAccess)
			}
		}
		result, err := photoexportutil.StartExport(photoexportutil.StartExportParams{
			Ctx: c.Request.Context(), Queue: deps.JobQueue(), Access: access,
			Photos: req.Photos, Options: req.Options, Folder: req.Folder,
		})
		if err != nil {
			return photoExportError(err)
		}
		return serverutil.NewResponse().
			WithStatusCode(http.StatusAccepted).
			WithContentType(serverutil.ContentTypeJSON).
			WithData(exportPhotosResponse{JobID: result.JobID})
	}

	photo := req.Photos[0]
	view, resp := servableView(c, deps, photo.Serial, photo.RelPath)
	if resp != nil {
		return resp
	}
	release, busy := acquireDecode(c, deps)
	if busy != nil {
		return busy
	}
	result, err := photoexportutil.ExportPhoto(photoexportutil.ExportPhotoParams{
		Ctx: c.Request.Context(), Database: deps.Database(), Registry: deps.VFSRegistry(), EventBus: deps.EventBus(),
		Access: access, Photo: photo, Options: req.Options, Folder: req.Folder,
	})
	release()
	if err != nil {
		return photoExportError(err)
	}
	carryMarks(c, deps, view, photo.Serial, photo.RelPath, result.Serial, result.RelPath)
	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(exportPhotosResponse{Serial: result.Serial, RelPath: result.RelPath})
}

var exportPhotosRoute = serverutil.ApiRoute("POST", "/photos/export", exportPhotos)
