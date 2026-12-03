package v0_photos

import (
	"errors"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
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

// checkEditAccess loads the caller's access and checks it for finishing an
// edit of relPath in mode, answering with the refusal when it falls short. A
// save over the photo changes the file, so it needs write on it. A copy reads
// the photo and writes beside it, or into destDir when one is picked (#1904).
func checkEditAccess(
	c *gin.Context, deps deputil.Dependencies, serial, relPath string, mode editMode, destDir string,
) (accessutil.Access, *serverutil.Response) {
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return access, serverutil.InternalServerError(err)
	}
	required, writes := accessutil.Write, relPath
	if mode == editModeCopy {
		required = accessutil.Read
		if writes = destDir; writes == "" {
			writes = path.Dir(accessutil.Canonical(relPath))
		}
	}
	check := access.Check(serial, relPath, required)
	if !check.Readable {
		return access, serverutil.NotFound(errNoAccess)
	}
	if !check.Allowed || !access.Check(serial, writes, accessutil.Write).Allowed {
		return access, serverutil.Forbidden(errReadOnly)
	}
	return access, nil
}

// photoEditError maps a photoeditutil or photogeometryutil failure to its
// response: 400 for a path no photo can have or a geometry out of range, 404
// for a missing photo or device, 409 for a revert with nothing to revert to
// or a copy with no free name, 413 for a photo too large to decode, 415 for
// content that is not a supported image or a photo the Quark cannot decode,
// and 422 for a save over a photo in another format, which a client answers
// by offering the copy instead.
func photoEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoeditutil.ErrInvalidPath), errors.Is(err, photogeometryutil.ErrInvalidGeometry):
		return serverutil.BadRequest(err)
	case errors.Is(err, photoeditutil.ErrNotFound), errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photoeditutil.ErrNoOriginal), errors.Is(err, photoeditutil.ErrNoFreeName):
		return serverutil.Conflict(err)
	case errors.Is(err, photoutil.ErrImageTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, photoeditutil.ErrUnsupportedFormat), errors.Is(err, photogeometryutil.ErrUnsupportedImage):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnsupportedMediaType).WithError(err)
	case errors.Is(err, photoeditutil.ErrFormatMismatch):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(err)
	default:
		return serverutil.InternalServerError(err)
	}
}
