package v0_photos

import (
	"errors"
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// getMotionVideo godoc
// @Summary Play the video embedded in a motion photo
// @Description Streams the short video an Android phone stores inside the same file as the still, read out of the photo as it is; the photo is never changed and nothing is transcoded. Honors Range requests, so a player can seek. The photo's metadata says whether it has one.
// @Tags photos
// @Produce video/mp4
// @Param serial query string false "Device serial"
// @Param relPath query string true "Relative path to the photo file"
// @Success 200 {file} file
// @Success 206 {file} file "Partial Content"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "No such photo, or no video embedded in it"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/motion-video [get]
func getMotionVideo(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(errNoAccess)
	}
	if _, resp := servableView(c, deps, serial, relPath); resp != nil {
		return resp
	}

	result, err := photoutil.OpenMotionVideo(photoutil.OpenMotionVideoParams{
		Ctx:      c.Request.Context(),
		Registry: deps.VFSRegistry(),
		Serial:   serial,
		RelPath:  relPath,
	})
	switch {
	case errors.Is(err, storageutil.ErrPathNotFound):
		return serverutil.NotFound(fmt.Errorf("photo not found: %s", relPath))
	case errors.Is(err, photoutil.ErrNoMotionVideo), errors.Is(err, photoutil.ErrMotionVideoMissing):
		return serverutil.NotFound(fmt.Errorf("%s: %w", relPath, err))
	case errors.Is(err, photoutil.ErrInvalidRelPath):
		return serverutil.BadRequest(fmt.Errorf("invalid relPath"))
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	defer result.Video.Close()

	// The URL names the photo, and an edited photo keeps its URL, so the
	// response is revalidated rather than reused (see downloadFile).
	c.Header("Cache-Control", "no-cache")
	c.Header("Content-Type", "video/mp4")
	// The video seeks inside the photo, so http.ServeContent honors Range
	// requests, which a player needs to seek.
	http.ServeContent(c.Writer, c.Request, result.Name, result.ModTime, result.Video)
	return nil
}

var getMotionVideoRoute = serverutil.ApiRoute(
	"GET", "/photos/motion-video", getMotionVideo,
)
