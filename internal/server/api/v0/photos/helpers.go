package v0_photos

import (
	"errors"
	"fmt"
	"image/color"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// errNoAccess is what a caller hears about a photo they may not see. It reads
// the same as a photo that does not exist, because to them it does not.
var errNoAccess = errors.New("photo not found")

// errReadOnly is what a caller hears when they may see a photo but not change
// it or write beside it.
var errReadOnly = errors.New("you do not have permission to change this")

// photoEditError maps a photoeditutil failure to its response: 400 for a path
// no photo can have, 404 for a missing photo or device, 409 for a revert with
// nothing to revert to or a copy with no free name, 415 for content that is
// not a supported image, and 422 for a save over a photo in another format,
// which a client answers by offering the copy instead.
func photoEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoeditutil.ErrInvalidPath):
		return serverutil.BadRequest(err)
	case errors.Is(err, photoeditutil.ErrNotFound), errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photoeditutil.ErrNoOriginal), errors.Is(err, photoeditutil.ErrNoFreeName):
		return serverutil.Conflict(err)
	case errors.Is(err, photoeditutil.ErrUnsupportedFormat):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnsupportedMediaType).WithError(err)
	case errors.Is(err, photoeditutil.ErrFormatMismatch):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// checkMontageAccess loads the caller's access and checks it for a collage
// or an animation of sources saved in destDir: read on every photo, and
// write on the folder it goes in, on the first photo's device. A photo the
// caller may not see is 404, the same as one that does not exist.
func checkMontageAccess(c *gin.Context, deps deputil.Dependencies, sources []photoutil.MontageSource, destDir string) (accessutil.Access, *serverutil.Response) {
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return access, serverutil.InternalServerError(err)
	}
	if len(sources) == 0 {
		return access, serverutil.BadRequest(errors.New("no photos"))
	}
	for _, src := range sources {
		if !access.Check(src.Serial, src.RelPath, accessutil.Read).Readable {
			return access, serverutil.NotFound(errNoAccess)
		}
	}
	if destDir == "" {
		destDir = path.Dir(accessutil.Canonical(sources[0].RelPath))
	}
	if !access.Check(sources[0].Serial, destDir, accessutil.Write).Allowed {
		return access, serverutil.Forbidden(errReadOnly)
	}
	return access, nil
}

// acquireDecode takes a slot of the decode semaphore, which bounds how many
// full-size images are in memory at once, and returns its release; a
// semaphore still full after the default wait is a 503 to retry.
func acquireDecode(c *gin.Context, deps deputil.Dependencies) (func(), *serverutil.Response) {
	sem := deps.IOSemaphore().For(iosemutil.Decode)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		c.Header("Retry-After", "5")
		return nil, serverutil.NewResponse().WithStatusCode(http.StatusServiceUnavailable).
			WithError(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

// montageError maps a collage or animation failure to its response: 400 for
// a request out of range, 404 for a missing photo or device, 409 for no free
// name, and 422 when too few photos could be decoded.
func montageError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoutil.ErrInvalidMontage):
		return serverutil.BadRequest(err)
	case errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photoutil.ErrNoFreeMontageName):
		return serverutil.Conflict(err)
	case errors.Is(err, photoutil.ErrUndecodable):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// montageOk is the response for a saved collage or animation.
func montageOk(serial, relPath string, skipped []photoutil.MontageSource) *serverutil.Response {
	resp := montageResponse{Serial: serial, RelPath: relPath, Skipped: make([]montagePhoto, len(skipped))}
	for i, s := range skipped {
		resp.Skipped[i] = montagePhoto{Serial: s.Serial, RelPath: s.RelPath}
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(resp)
}

// parseHexColor reads "#rrggbb" as an opaque color; empty is white.
func parseHexColor(s string) (color.RGBA, error) {
	if s == "" {
		return color.RGBA{R: 0xff, G: 0xff, B: 0xff, A: 0xff}, nil
	}
	var r, g, b uint8
	if len(s) != 7 || s[0] != '#' {
		return color.RGBA{}, fmt.Errorf("borderColor %q is not #rrggbb", s)
	}
	if _, err := fmt.Sscanf(s[1:], "%02x%02x%02x", &r, &g, &b); err != nil {
		return color.RGBA{}, fmt.Errorf("borderColor %q is not #rrggbb", s)
	}
	return color.RGBA{R: r, G: g, B: b, A: 0xff}, nil
}

// norm is the rectangle as photoutil takes it.
func (r normRect) norm() photoutil.NormRect {
	return photoutil.NormRect{X: r.X, Y: r.Y, W: r.W, H: r.H}
}
