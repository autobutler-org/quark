package v0_albums

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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

// toAlbumJSON converts an album row plus its item count for a response.
func toAlbumJSON(album db.PhotoAlbum, itemCount int64) AlbumJSON {
	var parentID *int64
	if album.ParentID.Valid {
		parentID = &album.ParentID.Int64
	}
	return AlbumJSON{
		ID:        album.ID,
		Name:      album.Name,
		ParentID:  parentID,
		SmartType: sqlutil.NullStringPtr(album.SmartType),
		CreatedAt: sqlutil.FormatTime(album.CreatedAt),
		UpdatedAt: sqlutil.FormatTime(album.UpdatedAt),
		ItemCount: itemCount,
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
// in their private collection (#1904, #3499). A failed
// count reads as zero, as the unfiltered count always has.
func countItems(q db.Querier, access accessutil.Access, view visibilityutil.View, albumID int64) int64 {
	counted, _ := albumutil.CountItems(context.Background(), albumutil.CountItemsParams{
		Queries:    q,
		Access:     access,
		AlbumID:    albumID,
		Visibility: view,
	})
	return counted.Count
}

// errSystemAlbum is why a system album (Favorites) refuses a user edit. Its
// contents follow photo_favorites, which only favoritesutil writes.
var errSystemAlbum = errors.New("system albums cannot be changed")

// forbidSystemAlbum answers 403 for a system album and nil for a user one.
func forbidSystemAlbum(album db.PhotoAlbum) *serverutil.Response {
	if !album.SmartType.Valid {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errSystemAlbum)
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

// rejectSystemAlbum loads the caller's album and applies forbidSystemAlbum. A
// missing album, or another account's, answers 404.
func rejectSystemAlbum(ctx context.Context, q db.Querier, userID, id int64) *serverutil.Response {
	album, err := q.GetAlbum(ctx, db.GetAlbumParams{ID: id, UserID: userID})
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.NotFound(errAlbumNotFound)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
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
