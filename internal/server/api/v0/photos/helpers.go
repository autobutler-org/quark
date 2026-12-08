package v0_photos

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// errNoAccess is what a caller hears about a photo they may not see. It reads
// the same as a photo that does not exist, because to them it does not.
var errNoAccess = errors.New("photo not found")

// errReadOnly is what a caller hears when they may see a photo but not change
// it or write beside it.
var errReadOnly = errors.New("you do not have permission to change this")

// checkEditAccess checks that the caller may finish an edit of the photo at
// relPath in mode, and returns their access and their view of the library,
// or the response that refuses them. A save over the photo changes the file,
// so it needs write on it. A copy reads the photo and writes beside it or
// into destDir (#1904). A private photo behind a locked collection is 404.
func checkEditAccess(c *gin.Context, deps deputil.Dependencies, serial, relPath string, mode editMode, destDir string) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	if mode != editModeReplace && mode != editModeCopy {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.BadRequest(fmt.Errorf("mode must be %s or %s", editModeReplace, editModeCopy))
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.InternalServerError(err)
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
		return accessutil.Access{}, visibilityutil.View{}, serverutil.NotFound(errNoAccess)
	}
	if !check.Allowed || !access.Check(serial, writes, accessutil.Write).Allowed {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.Forbidden(errReadOnly)
	}
	view, resp := servableView(c, deps, serial, relPath)
	return access, view, resp
}

// recordCopy makes the caller the owner of a copy saved from the photo at
// from, and gives it the caller's marks on that photo. The copy landed under
// a name nothing had, so its owner row never lands on an existing file.
func recordCopy(c *gin.Context, deps deputil.Dependencies, access accessutil.Access, view visibilityutil.View, serial, from, to string) {
	accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, serial, to)
	carryMarks(c, deps, view, serial, from, to)
}

// acquireDecode takes an IO semaphore Decode slot for rendering an edit, which
// decodes the whole photo, so a burst of previews queues rather than holding
// many decoded photos at once. It answers 503 when no slot frees up in time;
// otherwise the caller calls release when done.
func acquireDecode(c *gin.Context, deps deputil.Dependencies) (release func(), busy *serverutil.Response) {
	sem := deps.IOSemaphore().For(iosemutil.Decode)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		slog.Warn("photos: IO semaphore timed out", "available", sem.Available(), "cap", sem.Cap())
		c.Header("Retry-After", "5")
		return nil, serverutil.NewResponse().WithStatusCode(http.StatusServiceUnavailable).
			WithError(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

// photoEditError maps a photo edit failure to its response: 400 for a path
// no photo can have, or adjustments or a geometry out of range, 404 for a
// missing photo or device, 409 for a revert with nothing to revert to or a
// copy with no free name, 413 for a photo too large to decode, 415 for
// content that is not a supported image or a photo the Quark cannot decode,
// and 422 for a save over a photo in another format, which a client answers
// by offering the copy instead.
func photoEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoeditutil.ErrInvalidPath), errors.Is(err, photoadjustutil.ErrInvalidAdjustments),
		errors.Is(err, photogeometryutil.ErrInvalidGeometry):
		return serverutil.BadRequest(err)
	case errors.Is(err, photoeditutil.ErrNotFound), errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photoeditutil.ErrNoOriginal), errors.Is(err, photoeditutil.ErrNoFreeName):
		return serverutil.Conflict(err)
	case errors.Is(err, photoutil.ErrImageTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, photoeditutil.ErrUnsupportedFormat), errors.Is(err, photorenderutil.ErrUnsupportedImage):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnsupportedMediaType).WithError(err)
	case errors.Is(err, photoeditutil.ErrFormatMismatch):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// servableView reads the caller's archive and private marks (#3499) and
// answers 404, as for a photo they cannot read, when the photo is their own
// private one and their private collection is locked. Another account's marks
// never come into it, so an admin who did not mark a photo is served it.
func servableView(c *gin.Context, deps deputil.Dependencies, serial, relPath string) (visibilityutil.View, *serverutil.Response) {
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return view, serverutil.InternalServerError(err)
	}
	if !view.Servable(serial, relPath) {
		return view, serverutil.NotFound(errNoAccess)
	}
	return view, nil
}

// carryMarks gives a new copy of a photo the caller's own marks on the photo
// it was made from, so a copy of a private photo is private too. A failure is
// logged: the copy is made, and the caller can still mark it.
func carryMarks(c *gin.Context, deps deputil.Dependencies, view visibilityutil.View, serial, from, to string) {
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	userID := principal.UserID
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: view.Archived(serial, from),
		visibilityutil.StatePrivate:  view.Private(serial, from),
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: c.Request.Context(), Queries: deps.Database().Queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: serial, RelPath: to}},
		}); err != nil {
			slog.Error("photos: could not carry a mark to a copy", "state", state, "path", to, "err", err)
		}
	}
}

// privateStatus is the status a session whose unlock ends at until reports;
// the zero time is locked.
func privateStatus(until time.Time) privateStatusResponse {
	if until.IsZero() {
		return privateStatusResponse{}
	}
	until = until.UTC()
	return privateStatusResponse{Unlocked: true, ExpiresAt: &until}
}

// callerPhotoFolders is the signed-in caller's choice of folders that feed
// Photos (#4172). With no database or no account, nothing is filtered.
func callerPhotoFolders(c *gin.Context, queries db.Querier) (*photoutil.FolderFilter, error) {
	principal, ok := ctxutil.Get[accessutil.Principal](c, "principal")
	if queries == nil || !ok || principal.UserID == 0 {
		return nil, nil
	}
	result, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: principal.UserID})
	if err != nil {
		return nil, err
	}
	return result.Settings.PhotoFolders, nil
}
