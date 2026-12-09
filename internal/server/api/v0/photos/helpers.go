package v0_photos

// cspell:ignore photoexportutil phototagutil

import (
	"errors"
	"fmt"
	"image/color"
	"log/slog"
	"net/http"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/util/photoretouchutil"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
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

// errBodyTooLarge is the 413 a JSON body over its limit gets.
var errBodyTooLarge = errors.New("request body is too large")

// checkEditAccess checks that the caller may finish an edit of the photo at
// relPath in mode, and returns their access and their view of the library,
// or the response that refuses them. See checkEditOf for the rules.
func checkEditAccess(c *gin.Context, deps deputil.Dependencies, serial, relPath string, mode editMode, destDir string) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	access, view, refused := loadEditAccess(c, deps, mode)
	if refused != nil {
		return access, view, refused
	}
	return access, view, checkEditOf(access, view, serial, relPath, mode, destDir)
}

// loadEditAccess reads the caller's access and their view of the library
// once, for checkEditOf to check one photo or many against.
func loadEditAccess(c *gin.Context, deps deputil.Dependencies, mode editMode) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	if mode != editModeReplace && mode != editModeCopy {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.BadRequest(fmt.Errorf("mode must be %s or %s", editModeReplace, editModeCopy))
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.InternalServerError(err)
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return accessutil.Access{}, visibilityutil.View{}, serverutil.InternalServerError(err)
	}
	return access, view, nil
}

// checkEditOf answers the response that refuses an edit of the photo at
// relPath in mode, or nil. A save over the photo changes the file, so it
// needs write on it. A copy reads the photo and writes beside it or into
// destDir (#1904). A private photo behind a locked collection is 404.
func checkEditOf(access accessutil.Access, view visibilityutil.View, serial, relPath string, mode editMode, destDir string) *serverutil.Response {
	required, writes := accessutil.Write, relPath
	if mode == editModeCopy {
		required = accessutil.Read
		if writes = destDir; writes == "" {
			writes = path.Dir(accessutil.Canonical(relPath))
		}
	}
	check := access.Check(serial, relPath, required)
	if !check.Readable || !view.Servable(serial, relPath) {
		return serverutil.NotFound(errNoAccess)
	}
	if !check.Allowed || !access.Check(serial, writes, accessutil.Write).Allowed {
		return serverutil.Forbidden(errReadOnly)
	}
	return nil
}

// recordCopy makes the caller the owner of a copy saved from the photo at
// from, and gives it the caller's marks on that photo. The copy landed under
// a name nothing had, so its owner row never lands on an existing file.
func recordCopy(c *gin.Context, deps deputil.Dependencies, access accessutil.Access, view visibilityutil.View, serial, from, to string) {
	accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, serial, to)
	carryMarks(c, deps, view, serial, from, serial, to)
}

// acquireDecode takes an IO semaphore Decode slot for rendering an edit, a
// collage or an animation, each of which decodes whole photos, so a burst of previews queues rather than holding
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
// no photo can have, or adjustments, a geometry or a retouch out of range,
// 404 for a missing photo or device, 409 for a revert with nothing to revert
// to or a copy with no free name, 413 for a photo too large to decode, 415
// for content that is not a supported image or a photo the Quark cannot
// decode, and 422 for a save over a photo in another format, which a client
// answers by offering the copy instead.
func photoEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoeditutil.ErrInvalidPath), errors.Is(err, photoadjustutil.ErrInvalidAdjustments),
		errors.Is(err, photogeometryutil.ErrInvalidGeometry), errors.Is(err, photoretouchutil.ErrInvalidRetouch):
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

// presetOwner is the signed-in caller's username and the internal drive their
// home is on, or the response that refuses the request. Presets belong to an
// account, so a request without one has none.
func presetOwner(c *gin.Context, deps deputil.Dependencies) (vfs.VFS, string, *serverutil.Response) {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return nil, "", serverutil.Forbidden(errors.New("presets belong to an account"))
	}
	files, err := authutil.InternalFiles(deps.VFSRegistry())
	if err != nil {
		return nil, "", serverutil.InternalServerError(err)
	}
	return files, username, nil
}

// presetError maps a preset failure to its response: 400 for a bad name or
// adjustments, 404 for a preset the caller does not have, 409 for a name
// taken, 422 for a preset past the account's limit, and 500 otherwise, an
// account without a home among them.
func presetError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photopresetutil.ErrInvalidName), errors.Is(err, photoadjustutil.ErrInvalidAdjustments),
		errors.Is(err, photopresetutil.ErrNoPhotos):
		return serverutil.BadRequest(err)
	case errors.Is(err, photopresetutil.ErrNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photopresetutil.ErrNameTaken):
		return serverutil.Conflict(err)
	case errors.Is(err, photopresetutil.ErrTooMany):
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
// it was made from, so a copy of a private photo is private too. Source and
// destination serials may differ when exporting to another drive. A failure is
// logged: the copy is made, and the caller can still mark it.
func carryMarks(c *gin.Context, deps deputil.Dependencies, view visibilityutil.View, fromSerial, from, toSerial, to string) {
	if deps.Database() == nil {
		return
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	userID := principal.UserID
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: view.Archived(fromSerial, from),
		visibilityutil.StatePrivate:  view.Private(fromSerial, from),
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: c.Request.Context(), Queries: deps.Database().Queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: toSerial, RelPath: to}},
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

// checkMontageAccess loads the caller's access and checks it for a collage
// or an animation of sources saved in destDir: read on every photo, and
// write on the folder it goes in, on the first photo's device. A photo the
// caller may not see, including their own private photo while the private
// collection is locked, is 404, the same as one that does not exist. The
// returned view is what carryMontageMarks applies to the saved file.
func checkMontageAccess(c *gin.Context, deps deputil.Dependencies, sources []photoutil.MontageSource, destDir string) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	var view visibilityutil.View
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return access, view, serverutil.InternalServerError(err)
	}
	if len(sources) == 0 {
		return access, view, serverutil.BadRequest(errors.New("no photos"))
	}
	view, err = visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return access, view, serverutil.InternalServerError(err)
	}
	for _, src := range sources {
		if !access.Check(src.Serial, src.RelPath, accessutil.Read).Readable ||
			!view.Servable(src.Serial, src.RelPath) {
			return access, view, serverutil.NotFound(errNoAccess)
		}
	}
	if destDir == "" {
		destDir = path.Dir(accessutil.Canonical(sources[0].RelPath))
	}
	if !access.Check(sources[0].Serial, destDir, accessutil.Write).Allowed {
		return access, view, serverutil.Forbidden(errReadOnly)
	}
	return access, view, nil
}

// carryMontageMarks gives a saved collage or animation the caller's marks on
// its sources, so a private or archived photo does not come out unmarked.
// Sources may sit on another device from the result. A failure is logged:
// the file is saved, and the caller can still mark it.
func carryMontageMarks(c *gin.Context, deps deputil.Dependencies, view visibilityutil.View, sources []photoutil.MontageSource, toSerial, toPath string) {
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	userID := principal.UserID
	if userID == 0 || deps.Database() == nil {
		return
	}
	archived, private := false, false
	for _, src := range sources {
		archived = archived || view.Archived(src.Serial, src.RelPath)
		private = private || view.Private(src.Serial, src.RelPath)
	}
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: archived,
		visibilityutil.StatePrivate:  private,
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: c.Request.Context(), Queries: deps.Database().Queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: toSerial, RelPath: toPath}},
		}); err != nil {
			slog.Error("photos: could not carry a mark to a montage", "state", state, "path", toPath, "err", err)
		}
	}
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

// photoExportError maps a photoexportutil error onto its status.
func photoExportError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, photoexportutil.ErrInvalidOptions), errors.Is(err, photoexportutil.ErrNothingToExport),
		errors.Is(err, photoexportutil.ErrTooManyPhotos):
		return serverutil.BadRequest(err)
	case errors.Is(err, photoexportutil.ErrDestinationForbidden):
		return serverutil.Forbidden(err)
	case errors.Is(err, photoexportutil.ErrPhotoNotFound):
		return serverutil.NotFound(errNoAccess)
	case errors.Is(err, photoexportutil.ErrFolderNotFound):
		return serverutil.NotFound(photoexportutil.ErrFolderNotFound)
	case errors.Is(err, photoexportutil.ErrNoFreeName):
		return serverutil.Conflict(err)
	case errors.Is(err, photoexportutil.ErrNotAnImage):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnsupportedMediaType).WithError(photoexportutil.ErrNotAnImage)
	case errors.Is(err, photoexportutil.ErrFormatUnavailable):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(photoexportutil.ErrFormatUnavailable)
	default:
		return serverutil.InternalServerError(err)
	}
}

// libraryParams reads what GET /photos and GET /photos/timeline share: the
// caller's access, collection, folders and view of the library, and the
// serial, sort, order, q, includeVideos and stacks query parameters. It
// leaves Offset and Limit to the listing. The response it returns instead
// refuses an unknown collection.
func libraryParams(c *gin.Context, deps deputil.Dependencies) (photoutil.ListPhotosParams, *serverutil.Response) {
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return photoutil.ListPhotosParams{}, serverutil.InternalServerError(err)
	}
	collection, err := visibilityutil.ParseCollection(c.Query("collection"))
	if err != nil {
		return photoutil.ListPhotosParams{}, serverutil.BadRequest(err)
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return photoutil.ListPhotosParams{}, serverutil.InternalServerError(err)
	}
	// Capture dates are read from the database, and recorded there as the
	// listing reads them; without one, the taken sort falls back to the date
	// added.
	var queries db.Querier
	if database := deps.Database(); database != nil {
		queries = database.Queries
	}
	folders, err := callerPhotoFolders(c, queries)
	if err != nil {
		return photoutil.ListPhotosParams{}, serverutil.InternalServerError(err)
	}
	keep, resp := libraryFilter(c, deps, access)
	if resp != nil {
		return photoutil.ListPhotosParams{}, resp
	}
	return photoutil.ListPhotosParams{
		Ctx:      c.Request.Context(),
		Registry: deps.VFSRegistry(),
		Serial:   c.Query("serial"),
		Access:   access,
		Sort:     photoutil.ParseSort(c.Query("sort")),
		Order:    photoutil.ParseOrder(c.Query("order")),
		Query:    c.Query("q"),
		// Opt-in, so an app that only opens images never lists a video.
		IncludeVideos: c.Query("includeVideos") == "true",
		Stacks:        c.Query("stacks") == "true",
		Queries:       queries,
		Index:         deps.FileIndex(),
		Visibility:    view,
		Collection:    collection,
		Folders:       folders,
		Keep:          keep,
	}, nil
}

// libraryFilter reads the tag and favorite query parameters (#4551) into the
// Keep a listing narrows itself by, or nil when neither was given. The
// listing applies it after its access check, so it never widens what the
// caller sees. A tag id that is not the caller's is a 404.
func libraryFilter(c *gin.Context, deps deputil.Dependencies, access accessutil.Access) (func(photoutil.PhotoSummary) bool, *serverutil.Response) {
	ids, err := phototagutil.ParseTagIDs(c.QueryArray("tag"))
	if err != nil {
		return nil, serverutil.NotFound(err)
	}
	filter, err := phototagutil.Filter(phototagutil.FilterParams{
		Ctx:      c.Request.Context(),
		Database: deps.Database(),
		UserID:   access.Principal().UserID,
		TagIDs:   ids,
		Favorite: c.Query("favorite") == "true",
	})
	if errors.Is(err, phototagutil.ErrNotFound) {
		return nil, serverutil.NotFound(err)
	}
	if err != nil {
		return nil, serverutil.InternalServerError(err)
	}
	if filter.Keep == nil {
		return nil, nil
	}
	return func(p photoutil.PhotoSummary) bool { return filter.Keep(p.Serial, p.RelPath) }, nil
}
