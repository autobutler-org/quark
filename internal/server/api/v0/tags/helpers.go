// cspell:ignore phototagutil

package v0_tags

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/gin-gonic/gin"
)

// errBadRequest is the 400 a malformed body gets.
var errBadRequest = errors.New("the request is not valid")

// errBodyTooLarge is the 413 a body over its limit gets.
var errBodyTooLarge = errors.New("request body is too large")

// maxBodyBytes bounds a request body. An apply names up to
// phototagutil.MaxPhotosPerApply photos, each a serial and a path.
const maxBodyBytes = 2 << 20

// tagID reads the :id path parameter. One that isn't a positive integer
// names no tag.
func tagID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(phototagutil.ErrNotFound)
	}
	return id, nil
}

// bindBody decodes a JSON body of at most maxBodyBytes into out. A body over
// the limit is a 413; any other malformed body is a 400.
func bindBody(c *gin.Context, out any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
	err := c.ShouldBindJSON(out)
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
	}
	if err != nil {
		return serverutil.BadRequest(errBadRequest)
	}
	return nil
}

// tagError maps a phototagutil error onto its status.
func tagError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, phototagutil.ErrInvalidName), errors.Is(err, phototagutil.ErrTooManyPhotos):
		return serverutil.BadRequest(err)
	case errors.Is(err, phototagutil.ErrNameConflict), errors.Is(err, phototagutil.ErrTooManyTags):
		return serverutil.Conflict(err)
	case errors.Is(err, phototagutil.ErrNotFound):
		return serverutil.NotFound(err)
	}
	return serverutil.InternalServerError(err)
}

// publish tells the account's sessions its tags changed.
func (r *router) publish(userID int64) {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventPhotoTagsChanged, Data: eventbus.PhotoTagsChanged{UserID: userID}})
	}
}

// toTagJSON is the wire form of one of the caller's tags.
func toTagJSON(tag db.PhotoTag) tagJSON {
	return tagJSON{ID: tag.ID, Name: tag.Name, CreatedAt: sqlutil.FormatTime(tag.CreatedAt)}
}
