// cspell:ignore phototagutil

package v0_albums

import (
	"context"
	"database/sql"
	"errors"
	"log"
	"math"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/autoaddutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// albumWriteError maps an albumutil create, rename or move error onto its
// status: 400 for a '/' in the name, 409 for a sibling holding the name, 404
// for a missing album, and 500 for anything else.
func albumWriteError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, albumutil.ErrNameHasSlash):
		return serverutil.BadRequest(err)
	case errors.Is(err, albumutil.ErrNameConflict):
		return serverutil.Conflict(err)
	case errors.Is(err, sql.ErrNoRows):
		return serverutil.NotFound(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// toAlbumJSON converts an album row plus its item count for a response. A
// collection whose stored rules cannot be read still says it is one, with no
// rules, so the app never offers to put photos in it by hand.
func toAlbumJSON(album db.PhotoAlbum, itemCount int64) AlbumJSON {
	var parentID *int64
	if album.ParentID.Valid {
		parentID = &album.ParentID.Int64
	}
	rules, err := collectionutil.Decode(album.Rules)
	if err != nil {
		log.Printf("[albums] album %d: %v", album.ID, err)
		rules = &collectionutil.Rules{}
	}
	autoAdd, err := autoaddutil.Decode(album.AutoAdd)
	if err != nil {
		log.Printf("[albums] album %d: %v", album.ID, err)
		autoAdd = &autoaddutil.Rule{}
	}
	return AlbumJSON{
		AutoAdd:       autoAdd,
		AutoAddPaused: album.AutoAddPaused,
		ID:            album.ID,
		Name:          album.Name,
		ParentID:      parentID,
		SmartType:     sqlutil.NullStringPtr(album.SmartType),
		Rules:         rules,
		CreatedAt:     sqlutil.FormatTime(album.CreatedAt),
		UpdatedAt:     sqlutil.FormatTime(album.UpdatedAt),
		ItemCount:     itemCount,
	}
}

// errNoAccess is what a caller hears about a photo they may not see. It reads
// the same as a photo that does not exist, because to them it does not.
var errNoAccess = errors.New("photo not found")

// callerAccess loads what the caller can read and their archive and private
// marks (#3499), which every album listing applies together.
func callerAccess(c *gin.Context, deps deputil.Dependencies) (accessutil.Access, visibilityutil.View, error) {
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return accessutil.Access{}, visibilityutil.View{}, err
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	return access, view, err
}

// countItems counts the album's items the caller can read and has not put
// in their private collection (#1904, #3499), or a collection's photos
// (#3570). A failed count reads as zero, as the unfiltered count always has.
func countItems(c *gin.Context, deps deputil.Dependencies, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum) int64 {
	if album.Rules.Valid {
		listed, err := collectionutil.List(collectionListParams(c, deps, access, view, album))
		if err != nil {
			_ = c.Error(err)
		}
		return int64(listed.Total)
	}
	counted, _ := albumutil.CountItems(c.Request.Context(), albumutil.CountItemsParams{
		Queries:    deps.Database().Queries,
		Access:     access,
		AlbumID:    album.ID,
		Visibility: view,
	})
	return counted.Count
}

// collectionListParams lists a collection for the caller, sorted and paged
// as the request asks; Limit is left at zero, which counts without listing.
func collectionListParams(c *gin.Context, deps deputil.Dependencies, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum) collectionutil.ListParams {
	return collectionutil.ListParams{
		Ctx:        c.Request.Context(),
		Queries:    deps.Database().Queries,
		Registry:   deps.VFSRegistry(),
		Index:      deps.FileIndex(),
		Access:     access,
		Visibility: view,
		Album:      album,
		Sort:       photoutil.ParseSort(c.Query("sort")),
		Order:      photoutil.ParseOrder(c.Query("order")),
		Stacks:     c.Query("stacks") == "true",
	}
}

// collectionError maps a collectionutil error onto its status: 400 for rules
// that cannot be read or an unknown preset, 404 for an album that is not a
// collection, and albumWriteError's for the rest.
func collectionError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, collectionutil.ErrInvalidRules), errors.Is(err, collectionutil.ErrUnknownPreset):
		return serverutil.BadRequest(err)
	case errors.Is(err, collectionutil.ErrNotCollection):
		return serverutil.NotFound(err)
	default:
		return albumWriteError(err)
	}
}

// errSystemAlbum is why a system album (Favorites) refuses a user edit. Its
// contents follow photo_favorites, which only favoritesutil writes.
var errSystemAlbum = errors.New("system albums cannot be changed")

// forbidSystemAlbum answers 403 for a system album and nil for a user one. A
// collection started from a preset is the account's to rename, move and
// delete, so only an album without rules counts.
func forbidSystemAlbum(album db.PhotoAlbum) *serverutil.Response {
	if !album.SmartType.Valid || album.Rules.Valid {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errSystemAlbum)
}

// errCollectionPicked is why a collection refuses a photo, or a sub-album,
// put in it by hand: its rules choose what it holds (#3570).
var errCollectionPicked = errors.New("a collection's photos follow its rules")

// forbidPicking answers 403 for an album the account cannot put things in by
// hand, a system album or a collection, and nil for an ordinary one.
func forbidPicking(album db.PhotoAlbum) *serverutil.Response {
	if album.Rules.Valid {
		return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errCollectionPicked)
	}
	return forbidSystemAlbum(album)
}

// errAlbumNotFound is what a caller hears about an album that does not exist
// or belongs to another account (#1912).
var errAlbumNotFound = errors.New("album not found")

// callerID is the user id of the account the request acts as. Albums belong
// to it, admins included.
func callerID(c *gin.Context) int64 {
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	return principal.UserID
}

// loadAlbum loads the caller's album. A missing album, or another
// account's, answers 404.
func loadAlbum(ctx context.Context, q db.Querier, userID, id int64) (db.PhotoAlbum, *serverutil.Response) {
	album, err := q.GetAlbum(ctx, db.GetAlbumParams{ID: id, UserID: userID})
	if errors.Is(err, sql.ErrNoRows) {
		return db.PhotoAlbum{}, serverutil.NotFound(errAlbumNotFound)
	}
	if err != nil {
		return db.PhotoAlbum{}, serverutil.InternalServerError(err)
	}
	return album, nil
}

// loadExcluding loads the caller's album that keeps a list of photos taken
// out of it by hand: a rule-based collection, or an album that fills itself
// (#3568). Any other album, missing or another account's, answers 404.
func loadExcluding(c *gin.Context, deps deputil.Dependencies, id int64) (db.PhotoAlbum, *serverutil.Response) {
	album, resp := loadAlbum(c.Request.Context(), deps.Database().Queries, callerID(c), id)
	if resp == nil && !album.Rules.Valid && !album.AutoAdd.Valid {
		resp = serverutil.NotFound(collectionutil.ErrNotCollection)
	}
	return album, resp
}

// autoAddError maps an autoaddutil error onto its status: 400 for a rule it
// refuses, 404 for an album that cannot carry one.
func autoAddError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, autoaddutil.ErrInvalidRule):
		return serverutil.BadRequest(err)
	case errors.Is(err, autoaddutil.ErrNotAlbum):
		return serverutil.NotFound(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// loadCollection loads the caller's rule-based collection. A missing album,
// another account's, or an ordinary album answers 404.
func loadCollection(c *gin.Context, deps deputil.Dependencies, id int64) (db.PhotoAlbum, *serverutil.Response) {
	album, resp := loadAlbum(c.Request.Context(), deps.Database().Queries, callerID(c), id)
	if resp == nil && !album.Rules.Valid {
		resp = serverutil.NotFound(collectionutil.ErrNotCollection)
	}
	return album, resp
}

// rejectSystemAlbum loads the caller's album and applies forbidSystemAlbum. A
// missing album, or another account's, answers 404.
func rejectSystemAlbum(ctx context.Context, q db.Querier, userID, id int64) *serverutil.Response {
	album, resp := loadAlbum(ctx, q, userID, id)
	if resp != nil {
		return resp
	}
	return forbidSystemAlbum(album)
}

// buildTree converts a flat album list into a nested tree.
// Uses a child-index map to avoid value-copy aliasing issues when building
// multi-level hierarchies.
func buildTree(albums []AlbumJSON) []AlbumJSON {
	// Map album ID → its children IDs.
	childIDs := make(map[int64][]int64, len(albums))
	byID := make(map[int64]AlbumJSON, len(albums))
	for _, a := range albums {
		byID[a.ID] = a
	}
	for _, a := range albums {
		if a.ParentID != nil {
			childIDs[*a.ParentID] = append(childIDs[*a.ParentID], a.ID)
		}
	}

	// build recursively populates Children before returning a copy.
	var build func(id int64) AlbumJSON
	build = func(id int64) AlbumJSON {
		a := byID[id]
		for _, cid := range childIDs[id] {
			a.Children = append(a.Children, build(cid))
		}
		return a
	}

	roots := []AlbumJSON{}
	for _, a := range albums {
		if a.ParentID == nil {
			roots = append(roots, build(a.ID))
		}
	}
	return roots
}

// takenAt formats an item's capture date the way AddedAt is formatted, or
// returns "" when the listing has none for it.
func takenAt(dates map[int64]time.Time, id int64) string {
	t, ok := dates[id]
	if !ok {
		return ""
	}
	return sqlutil.FormatTime(t)
}

// inAlbum reports whether the album already holds the photo at relPath on
// serial, so a repeated add can answer that nothing changed (#3361).
func inAlbum(q db.Querier, album db.PhotoAlbum, serial, relPath string) (bool, error) {
	holding, err := q.ListAlbumsContainingPhoto(context.Background(), db.ListAlbumsContainingPhotoParams{
		UserID:       album.UserID.Int64,
		DeviceSerial: serial,
		RelPath:      relPath,
	})
	if err != nil {
		return false, err
	}
	return slices.ContainsFunc(holding, func(a db.PhotoAlbum) bool { return a.ID == album.ID }), nil
}

// errExportNotFound is what a caller hears about an export job that does not
// exist, is not an export, or is not theirs to see.
var errExportNotFound = errors.New("export not found")

// exportError maps an albumexportutil.StartExport error onto its status.
func exportError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, albumexportutil.ErrNothingToExport):
		return serverutil.BadRequest(err)
	case errors.Is(err, albumexportutil.ErrDestinationForbidden):
		return serverutil.Forbidden(err)
	case errors.Is(err, albumexportutil.ErrAlbumNotFound), errors.Is(err, albumexportutil.ErrFolderNotFound):
		return serverutil.NotFound(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

// listCollectionItems answers GET /albums/{id}/items for a collection: its
// photos, worked out now, in the album item shape. An item has no row, so its
// id is 0 and its addedAt is when the file arrived.
func listCollectionItems(c *gin.Context, deps deputil.Dependencies, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum, keep func(serial, relPath string) bool) *serverutil.Response {
	params := collectionListParams(c, deps, access, view, album)
	params.Limit = math.MaxInt
	params.Query = c.Query("q")
	params.Keep = keep
	listed, err := collectionutil.List(params)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result := make([]AlbumItemJSON, 0, len(listed.Photos))
	for _, photo := range listed.Photos {
		item := AlbumItemJSON{
			AlbumID:      album.ID,
			DeviceSerial: photo.Serial,
			RelPath:      photo.RelPath,
			AddedAt:      sqlutil.FormatTime(time.Unix(photo.MTime, 0)),
			StackID:      photo.StackID,
			StackKind:    photo.StackKind,
		}
		if photo.TakenAt != 0 {
			item.TakenAt = sqlutil.FormatTime(time.Unix(photo.TakenAt, 0))
		}
		result = append(result, item)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(result)
}

// fillNow runs the auto-add rule of album id, so the caller sees it filled.
// A run that fails is recorded on the request and left for the watcher's next
// run.
func fillNow(c *gin.Context, deps deputil.Dependencies, id int64) {
	if _, err := autoaddutil.Fill(autoaddutil.FillParams{
		Ctx:      c.Request.Context(),
		Database: deps.Database(),
		Storage:  deps.StorageService(),
		Registry: deps.VFSRegistry(),
		Index:    deps.FileIndex(),
		AlbumID:  id,
	}); err != nil {
		_ = c.Error(err)
	}
}

// writeAutoAdd sets, pauses or (with a nil rule) removes the auto-add rule of
// the caller's album id, runs it at once so the album answers filled, and
// answers the album.
func writeAutoAdd(c *gin.Context, id int64, rule *autoaddutil.Rule, paused bool) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	result, err := autoaddutil.Set(autoaddutil.SetParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		UserID:  callerID(c),
		AlbumID: id,
		Rule:    rule,
		Paused:  paused,
	})
	if err != nil {
		return autoAddError(err)
	}
	fillNow(c, deps, id)
	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).
		WithData(toAlbumJSON(result.Album, countItems(c, deps, access, view, result.Album)))
}

// itemFilter reads the tag and favorite query parameters (#4551) into the
// predicate album items are narrowed by, or nil when neither was given. A tag
// id that is not the caller's is a 404.
func itemFilter(c *gin.Context, deps deputil.Dependencies, userID int64) (func(serial, relPath string) bool, *serverutil.Response) {
	ids, err := phototagutil.ParseTagIDs(c.QueryArray("tag"))
	if err != nil {
		return nil, serverutil.NotFound(err)
	}
	filter, err := phototagutil.Filter(phototagutil.FilterParams{
		Ctx:      c.Request.Context(),
		Database: deps.Database(),
		UserID:   userID,
		TagIDs:   ids,
		Favorite: c.Query("favorite") == "true",
	})
	if errors.Is(err, phototagutil.ErrNotFound) {
		return nil, serverutil.NotFound(err)
	}
	if err != nil {
		return nil, serverutil.InternalServerError(err)
	}
	return filter.Keep, nil
}
