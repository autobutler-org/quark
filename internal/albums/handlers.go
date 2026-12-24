package albums

import (
	"context"
	"database/sql"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"strconv"
	"strings"
)

func (r *router) addPhotoToAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	relPath := accessutil.Canonical(req.RelPath)
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	acc, resp := loadAlbumAccess(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID, id, RoleContributor)
	if resp != nil {
		return resp
	}
	album := acc.Album
	if resp := forbidPicking(album); resp != nil {
		return resp
	}
	if !access.Check(req.DeviceSerial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}

	member, err := inAlbum(r.deps.Database.Queries, album, req.DeviceSerial, relPath)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	status := 201
	if member {
		status = 200
	}

	item, err := r.deps.Database.Queries.AddPhotoToAlbum(context.Background(), db.AddPhotoToAlbumParams{
		AlbumID:      id,
		DeviceSerial: req.DeviceSerial,
		RelPath:      relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if album.AutoAdd.Valid {
		if err := Restore(ExclusionParams{
			Ctx:          c.Request.Context(),
			Queries:      r.deps.Database.Queries,
			AlbumID:      album.ID,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		}); err != nil {
			return serverutil.InternalServerError(err)
		}
	}
	if !member {
		if shareCount, countErr := r.deps.Database.Queries.CountAlbumShares(c.Request.Context(), album.ID); countErr == nil && shareCount > 0 {
			publishAlbumChanged(c.Request.Context(), r.deps.Database.Queries, r.deps.EventBus, album.ID)
		}
	}

	return serverutil.Ok().WithStatusCode(status).WithData(AlbumItemJSON{
		ID:           item.ID,
		AlbumID:      item.AlbumID,
		DeviceSerial: item.DeviceSerial,
		RelPath:      item.RelPath,
		AddedAt:      sqlutil.FormatTime(item.AddedAt),
		AutoAdded:    item.AutoAdded,
		AddedByGuest: item.AddedByGuest,
		GuestName:    item.GuestName,
	})
}

func (r *router) convertAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	album, resp := r.loadCollection(c, id)
	if resp == nil {
		resp = forbidToDo(album)
	}
	if resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	result, err := Convert(ConvertParams{
		ListParams: r.collectionListParams(c, access, view, album),
		DB:         r.deps.Database.Db,
	})
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

func (r *router) createAlbum(c *gin.Context) *serverutil.Response {
	var req createAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil || (strings.TrimSpace(req.Name) == "" && req.Preset == "") {
		return serverutil.BadRequest(errors.New("name is required"))
	}

	userID := apiutil.OptionalCallerID(c)
	var parentID sql.NullInt64
	if req.ParentID != nil {
		parent, err := r.deps.Database.Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: *req.ParentID, UserID: userID})
		if err != nil {
			return serverutil.BadRequest(errors.New("parent album not found"))
		}
		if resp := forbidPicking(parent); resp != nil {
			return resp
		}
		parentID = sql.NullInt64{Int64: *req.ParentID, Valid: true}
	}

	if req.Rules == nil && req.Preset == "" {
		result, err := CreateAlbum(c.Request.Context(), CreateAlbumParams{
			Queries:  r.deps.Database.Queries,
			UserID:   userID,
			Name:     req.Name,
			ParentID: parentID,
		})
		if err != nil {
			return albumWriteError(err)
		}
		return serverutil.Ok().WithStatusCode(201).WithData(toAlbumJSON(result.Album, albumSummary{}))
	}

	params := CreateParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		Preset:   req.Preset,
		Name:     req.Name,
		ParentID: parentID,
	}
	if req.Rules != nil {
		params.Rules = *req.Rules
	}
	result, err := Create(params)
	if err != nil {
		return albumWriteError(err)
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	status := 201
	if result.Existed {
		status = 200
	}
	return serverutil.Ok().WithStatusCode(status).WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

func (r *router) deleteAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	userID := apiutil.OptionalCallerID(c)
	if resp := rejectSystemAlbum(c.Request.Context(), r.deps.Database.Queries, userID, id); resp != nil {
		return resp
	}

	audience := albumAudience(c.Request.Context(), r.deps.Database.Queries, id)
	if err := r.deps.Database.Queries.DeleteAlbum(context.Background(), db.DeleteAlbumParams{ID: id, UserID: userID}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if len(audience) > 1 {
		publishAlbumChangedAudience(r.deps.EventBus, id, audience)
	}

	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) exportAlbums(c *gin.Context) *serverutil.Response {
	var req exportAlbumsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid export request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := StartExport(StartExportParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		Registry: r.deps.VFSRegistry,
		Queue:    r.deps.JobQueue,
		Access:   access,
		AlbumIDs: req.AlbumIDs,
		Library:  req.Library,
		Serial:   req.DeviceSerial,
		Folder:   req.Folder,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.RelPath, DeviceSerial: result.Serial})
	}
	return serverutil.Accepted().WithData(AlbumExportJSON{
		JobID:        result.JobID,
		DeviceSerial: result.Serial,
		RelPath:      result.RelPath,
	})
}

func (r *router) getAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	acc, resp := loadAlbumAccess(ctx, r.deps.Database.Queries, access.Principal().UserID, id, RoleViewer)
	if resp != nil {
		return resp
	}
	album := acc.Album
	if acc.Role != RoleOwner {
		exclude, err := ownerPrivateFilter(ctx, r.deps.Database.Queries, album.UserID.Int64)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		album.ParentID = sql.NullInt64{}
		result := toAlbumJSON(album, r.countItemsWith(c, access, view, album, true, exclude))
		result.OwnerUsername = acc.OwnerUsername
		result.ShareRole = acc.Role.String()
		result.Children = []AlbumJSON{}
		return serverutil.Ok().WithData(result)
	}

	shareCount, err := r.deps.Database.Queries.CountAlbumShares(ctx, album.ID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	children, _ := r.deps.Database.Queries.ListChildAlbums(ctx, sql.NullInt64{Int64: album.ID, Valid: true})
	result := toAlbumJSON(album, r.countItemsWith(c, access, view, album, shareCount > 0, nil))
	result.SharedWithCount = shareCount
	result.Children = make([]AlbumJSON, 0, len(children))
	for _, ch := range children {
		chShares, _ := r.deps.Database.Queries.CountAlbumShares(ctx, ch.ID)
		childJSON := toAlbumJSON(ch, r.countItemsWith(c, access, view, ch, chShares > 0, nil))
		childJSON.SharedWithCount = chShares
		result.Children = append(result.Children, childJSON)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getAlbumExport(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("jobId"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid job id"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	got, err := r.deps.JobQueue.Get(c.Request.Context(), jobutil.GetParams{ID: id})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return serverutil.NotFound(errExportNotFound)
	case err != nil:
		return serverutil.InternalServerError(err)
	case got.Job.Kind != Kind || !access.CanSeeJob(got.Job):
		return serverutil.NotFound(errExportNotFound)
	}
	serial, relPath := got.Job.Source()
	summary, err := ReadSummary(ReadSummaryParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(AlbumExportSummaryJSON{
		JobID:        got.Job.ID,
		Status:       string(got.Job.Status),
		DeviceSerial: serial,
		RelPath:      relPath,
		Copied:       summary.Copied,
		Failures:     summary.Failures,
		MoreFailures: summary.MoreFailures,
	})
}

func (r *router) listAlbumExclusions(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	album, resp := r.loadExcluding(c, id)
	if resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	listed, err := ListExclusions(ListExclusionsParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Access:     access,
		Visibility: view,
		AlbumID:    album.ID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result := make([]AlbumExclusionJSON, 0, len(listed.Exclusions))
	for _, row := range listed.Exclusions {
		result = append(result, AlbumExclusionJSON{
			DeviceSerial: row.DeviceSerial,
			RelPath:      row.RelPath,
			ExcludedAt:   sqlutil.FormatTime(row.CreatedAt),
		})
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listAlbumItems(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	acc, resp := loadAlbumAccess(ctx, r.deps.Database.Queries, access.Principal().UserID, id, RoleViewer)
	if resp != nil {
		return resp
	}
	album := acc.Album
	keep, resp := r.itemFilter(c, access.Principal().UserID)
	if resp != nil {
		return resp
	}
	if album.Rules.Valid {
		return r.listCollectionItems(c, access, view, album, keep)
	}
	isShared := acc.Role != RoleOwner
	var exclude func(serial, relPath string) bool
	if isShared {
		exclude, err = ownerPrivateFilter(ctx, r.deps.Database.Queries, album.UserID.Int64)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
	} else {
		if shareCount, countErr := r.deps.Database.Queries.CountAlbumShares(ctx, album.ID); countErr == nil && shareCount > 0 {
			isShared = true
		}
	}
	listResult, err := ListItems(ctx, ListItemsParams{
		Queries: r.deps.Database.Queries,
		Access:  access,
		AlbumID: id,
		Sort:    parseItemSort(c.Query("sort")),
		Order:   photos.ParseOrder(c.Query("order")),
		// An archived photo stays in its albums; a private one is out of them.
		Visibility: view,
		Stacks:     c.Query("stacks") == "true",
		Query:      c.Query("q"),
		Keep:       keep,
		Shared:     isShared,
		Exclude:    exclude,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result := make([]AlbumItemJSON, 0, len(listResult.Items))
	for _, item := range listResult.Items {
		result = append(result, AlbumItemJSON{
			ID:           item.ID,
			AlbumID:      item.AlbumID,
			DeviceSerial: item.DeviceSerial,
			RelPath:      item.RelPath,
			AddedAt:      sqlutil.FormatTime(item.AddedAt),
			TakenAt:      takenAt(listResult.TakenAt, item.ID),
			StackID:      listResult.Stacks[item.ID].ID,
			StackKind:    listResult.Stacks[item.ID].Kind,
			AutoAdded:    item.AutoAdded,
			AddedByGuest: item.AddedByGuest,
			GuestName:    item.GuestName,
		})
	}

	return serverutil.Ok().WithData(result)
}

func (r *router) listAlbums(c *gin.Context) *serverutil.Response {
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	userID := access.Principal().UserID
	// Each account's Favorites album is created the first time it lists its
	// albums. A failure only leaves it out of this listing.
	if _, err := favorites.EnsureFavoritesAlbum(ctx, r.deps.Database.Queries, userID); err != nil {
		_ = c.Error(err)
	}
	// The To-Do collection (#978) is made the first time the account lists its
	// albums after a photo reached it by an automatic import.
	if err := r.ensureToDo(ctx, userID); err != nil {
		_ = c.Error(err)
	}
	albums, err := r.deps.Database.Queries.ListAlbums(ctx, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	shareCounts := map[int64]int64{}
	if counts, countErr := r.deps.Database.Queries.CountAlbumSharesForOwner(ctx, userID); countErr == nil {
		for _, row := range counts {
			shareCounts[row.AlbumID] = row.ShareCount
		}
	}

	owned := make([]AlbumJSON, 0, len(albums))
	for _, a := range albums {
		sc := shareCounts[a.ID]
		item := toAlbumJSON(a, r.countItemsWith(c, access, view, a, sc > 0, nil))
		item.SharedWithCount = sc
		owned = append(owned, item)
	}

	sharedRows, err := r.deps.Database.Queries.ListSharedAlbumsForUser(ctx, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	ownerExcludes := map[int64]func(serial, relPath string) bool{}
	shared := make([]AlbumJSON, 0, len(sharedRows))
	for _, row := range sharedRows {
		album := photoAlbumFromSharedRow(row)
		if !ShareableAlbum(album) {
			continue
		}
		ownerID := album.UserID.Int64
		exclude, seen := ownerExcludes[ownerID]
		if !seen {
			exclude, err = ownerPrivateFilter(ctx, r.deps.Database.Queries, ownerID)
			if err != nil {
				return serverutil.InternalServerError(err)
			}
			ownerExcludes[ownerID] = exclude
		}
		item := toAlbumJSON(album, r.countItemsWith(c, access, view, album, true, exclude))
		item.OwnerUsername = row.OwnerUsername
		item.ShareRole = row.ShareRole
		shared = append(shared, item)
	}

	wantTree := c.Query("tree") == "true"
	if wantTree {
		return serverutil.Ok().WithData(append(buildTree(owned), shared...))
	}
	return serverutil.Ok().WithData(append(owned, shared...))
}

func (r *router) moveAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req moveAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	if req.ParentID != nil && *req.ParentID == id {
		return serverutil.BadRequest(errors.New("album cannot be its own parent"))
	}

	userID := apiutil.OptionalCallerID(c)
	if resp := rejectSystemAlbum(c.Request.Context(), r.deps.Database.Queries, userID, id); resp != nil {
		return resp
	}

	var parentID sql.NullInt64
	if req.ParentID != nil {
		parent, err := r.deps.Database.Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: *req.ParentID, UserID: userID})
		if err != nil {
			return serverutil.BadRequest(errors.New("parent album not found"))
		}
		if resp := forbidPicking(parent); resp != nil {
			return resp
		}
		parentID = sql.NullInt64{Int64: *req.ParentID, Valid: true}
	}

	result, err := MoveAlbum(c.Request.Context(), MoveAlbumParams{
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		ID:       id,
		ParentID: parentID,
	})
	if err != nil {
		return albumWriteError(err)
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	shareCount, _ := r.deps.Database.Queries.CountAlbumShares(c.Request.Context(), result.ID)
	if shareCount > 0 {
		publishAlbumChanged(c.Request.Context(), r.deps.Database.Queries, r.deps.EventBus, result.ID)
	}
	count := r.countItemsWith(c, access, view, result, shareCount > 0, nil)
	out := toAlbumJSON(result, count)
	out.SharedWithCount = shareCount

	return serverutil.Ok().WithData(out)
}

func (r *router) removeAlbumAutoAdd(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	return r.writeAutoAdd(c, id, nil, false)
}

func (r *router) removePhotoFromAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	relPath := accessutil.Canonical(req.RelPath)
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	acc, resp := loadAlbumAccess(c.Request.Context(), r.deps.Database.Queries, apiutil.OptionalCallerID(c), id, RoleContributor)
	if resp == nil {
		resp = forbidSystemAlbum(acc.Album)
	}
	if resp != nil {
		return resp
	}
	album := acc.Album

	if album.Rules.Valid || album.AutoAdd.Valid {
		// Excluded first, so an auto-add sweep running now cannot put the
		// photo back between the two statements.
		err = Exclude(ExclusionParams{
			Ctx:          c.Request.Context(),
			Queries:      r.deps.Database.Queries,
			AlbumID:      id,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err == nil && !album.Rules.Valid {
		err = r.deps.Database.Queries.RemovePhotoFromAlbum(context.Background(), db.RemovePhotoFromAlbumParams{
			AlbumID:      id,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if shareCount, countErr := r.deps.Database.Queries.CountAlbumShares(c.Request.Context(), album.ID); countErr == nil && shareCount > 0 {
		publishAlbumChanged(c.Request.Context(), r.deps.Database.Queries, r.deps.EventBus, album.ID)
	}

	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) renameAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req renameAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("name is required"))
	}

	userID := apiutil.OptionalCallerID(c)
	if resp := rejectSystemAlbum(c.Request.Context(), r.deps.Database.Queries, userID, id); resp != nil {
		return resp
	}

	result, err := RenameAlbum(c.Request.Context(), RenameAlbumParams{
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		ID:      id,
		Name:    req.Name,
	})
	if err != nil {
		return albumWriteError(err)
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	shareCount, _ := r.deps.Database.Queries.CountAlbumShares(c.Request.Context(), result.ID)
	if shareCount > 0 {
		publishAlbumChanged(c.Request.Context(), r.deps.Database.Queries, r.deps.EventBus, result.ID)
	}
	count := r.countItemsWith(c, access, view, result, shareCount > 0, nil)
	out := toAlbumJSON(result, count)
	out.SharedWithCount = shareCount

	return serverutil.Ok().WithData(out)
}

// reorderAlbum saves the order the account dragged an album's photos into
// (#4194).
func (r *router) reorderAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req reorderAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("itemIds is required"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID, id)
	if resp != nil {
		return resp
	}
	if resp := forbidPicking(album); resp != nil {
		return resp
	}
	if err := Reorder(c.Request.Context(), ReorderParams{
		Database:   r.deps.Database,
		Access:     access,
		Visibility: view,
		AlbumID:    id,
		ItemIDs:    req.ItemIDs,
	}); err != nil {
		return albumWriteError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) restoreAlbumExclusion(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil || req.RelPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	album, resp := r.loadExcluding(c, id)
	if resp != nil {
		return resp
	}
	if err := Restore(ExclusionParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		AlbumID:      album.ID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if album.AutoAdd.Valid {
		r.fillNow(c, album.ID)
	}
	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) setAlbumAutoAdd(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req setAutoAddRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	return r.writeAutoAdd(c, id, &req.Rule, req.Paused)
}

// setAlbumCover makes one of an album's photos its cover (#4194).
func (r *router) setAlbumCover(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID, id)
	if resp != nil {
		return resp
	}
	if resp := forbidPicking(album); resp != nil {
		return resp
	}
	result, err := SetCover(c.Request.Context(), SetCoverParams{
		Queries:      r.deps.Database.Queries,
		Access:       access,
		UserID:       access.Principal().UserID,
		AlbumID:      id,
		DeviceSerial: req.DeviceSerial,
		RelPath:      accessutil.Canonical(req.RelPath),
	})
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(toAlbumJSON(result, r.countItems(c, access, view, result)))
}

func (r *router) setAlbumRules(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var rules Rules
	if err := c.ShouldBindJSON(&rules); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	userID := apiutil.OptionalCallerID(c)
	if _, resp := loadAlbumAccess(c.Request.Context(), r.deps.Database.Queries, userID, id, RoleOwner); resp != nil {
		return resp
	}
	result, err := SetRules(SetRulesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		AlbumID: id,
		Rules:   rules,
	})
	if err != nil {
		return albumWriteError(err)
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

func (r *router) listAlbumShares(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	callerID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	shares, err := ListShares(c.Request.Context(), r.deps.Database.Queries, callerID, id)
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(shares)
}

func (r *router) setAlbumShare(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	callerID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req setAlbumShareRequest
	if err := c.ShouldBindJSON(&req); err != nil || req.UserID <= 0 {
		return serverutil.BadRequest(errors.New("userId is required"))
	}
	shares, err := SetShare(c.Request.Context(), SetShareParams{
		Queries:      r.deps.Database.Queries,
		EventBus:     r.deps.EventBus,
		CallerID:     callerID,
		AlbumID:      id,
		TargetUserID: req.UserID,
		Role:         req.Role,
	})
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(shares)
}

func (r *router) revokeAlbumShare(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	targetUserID, err := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err != nil || targetUserID <= 0 {
		return serverutil.BadRequest(errors.New("invalid userId"))
	}
	callerID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	shares, err := RevokeShare(c.Request.Context(), RevokeShareParams{
		Queries:      r.deps.Database.Queries,
		EventBus:     r.deps.EventBus,
		CallerID:     callerID,
		AlbumID:      id,
		TargetUserID: targetUserID,
	})
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(shares)
}

// ensureToDo makes the account's To-Do collection once a photo has reached
// it by an automatic import (#978), and leaves an account without one alone.
func (r *router) ensureToDo(ctx context.Context, userID int64) error {
	imported, err := r.deps.Database.Queries.HasPhotoImports(ctx, userID)
	if err != nil || !imported {
		return err
	}
	_, err = EnsureToDo(ctx, r.deps.Database.Queries, userID)
	return err
}
