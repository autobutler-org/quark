package v0_photos

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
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
