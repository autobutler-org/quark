package v0_trash

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// listTrashPhotos godoc
// @Summary List the photos in the trash
// @Description Lists the images in a device's trash, for the Photos page's Recently deleted view: each trashed image, and each image inside a trashed folder, most recently trashed first. Each carries the trash name and the path inside the trashed item that restore and delete take, and that a thumbnail request names under .trash/, the trash name, then the path. A non-admin sees the photos of the trashed items listing the trash shows them.
// @Tags trash
// @Produce json
// @Param serial query string false "Device serial; empty for internal storage"
// @Success 200 {object} listTrashPhotosResponse
// @Failure 404 {object} serverutil.Response "Unknown device"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /trash/photos [get]
func listTrashPhotos(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	serial := c.Query("serial")

	device := trashDevice(c, deps, serial)
	listed, err := trashutil.List(trashutil.ListParams{Device: device})
	if err != nil {
		return trashError(err)
	}
	visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
		Access:       access,
		DeviceSerial: serial,
		Items:        listed.Items,
	})
	result, err := trashutil.ListPhotos(trashutil.ListPhotosParams{
		Device:     device,
		Items:      visible.Items,
		Visibility: view,
	})
	if err != nil {
		return trashError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(listTrashPhotosResponse{
		RetentionDays: storageutil.TrashRetentionDays,
		Photos:        result.Photos,
	})
}

var listTrashPhotosRoute = serverutil.ApiRoute("GET", "/trash/photos", listTrashPhotos)
