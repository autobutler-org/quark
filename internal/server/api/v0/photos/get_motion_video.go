package v0_photos

import (
	"errors"
	"fmt"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getMotionVideo(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, serial, relPath); resp != nil {
		return resp
	}

	result, err := photoutil.OpenMotionVideo(photoutil.OpenMotionVideoParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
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
