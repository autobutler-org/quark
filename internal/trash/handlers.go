// Package trash owns soft-deleted files, restoration, purging, and HTTP routes.
package trash

import (
	"context"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"log/slog"
	"path"
)

func (r *router) deleteTrash(c *gin.Context) *serverutil.Response {
	req, err := bindTrashItems(c.ShouldBindJSON)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Deleting for good is for the user who trashed an item, anyone who can
	// write where it came from, and admins (#1905). Every item is checked
	// before any is deleted.
	device := r.trashDevice(c, req.Serial)
	for _, item := range req.Items {
		recorded, err := ReadEntry(ReadEntryParams{
			Device:    device,
			TrashName: item.TrashName,
		})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		entry := recorded.Entry
		if !access.CanSeeTrash(req.Serial, item.TrashName, entry.OriginalPath, entry.TrashedBy) {
			return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
		}
		if !access.CanDeleteTrash(req.Serial, entry.OriginalPath, entry.TrashedBy) {
			return serverutil.Forbidden(apiutil.ErrReadOnly)
		}
	}

	result, err := Delete(DeleteParams{
		Device:   device,
		Items:    req.Items,
		EventBus: r.deps.EventBus,
	})
	// Rows go with what was deleted for good, so something created at that
	// path later starts with none (#1905).
	if _, rowErr := accessutil.DeleteRows(accessutil.DeleteRowsParams{
		Ctx:          context.WithoutCancel(c.Request.Context()),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		DeviceSerial: req.Serial,
		Paths:        result.Removed,
	}); rowErr != nil {
		slog.Error("trash: could not delete access rows", "paths", result.Removed, "err", rowErr)
	}
	DropBookEdits(context.WithoutCancel(c.Request.Context()), r.deps.Database, req.Serial, result.Removed)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(deletedResponse{
		Deleted: result.Deleted,
	})
}

func (r *router) emptyTrash(c *gin.Context) *serverutil.Response {
	var req emptyTrashRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	device := r.trashDevice(c, req.Serial)
	var deleted int
	var removed []string
	var emptyErr error
	if access.Principal().IsAdmin {
		result, err := Empty(EmptyParams{
			Device:   device,
			EventBus: r.deps.EventBus,
		})
		deleted, removed, emptyErr = result.Deleted, result.Removed, err
	} else {
		// A non-admin empties only what they could delete one item at a time
		// (#1905); everyone else's items stay.
		listed, err := List(ListParams{Device: device})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		refs := make([]storageutil.TrashRef, 0, len(listed.Items))
		for _, item := range listed.Items {
			if access.CanSeeTrash(req.Serial, item.TrashName, item.OriginalPath, item.TrashedBy) &&
				access.CanDeleteTrash(req.Serial, item.OriginalPath, item.TrashedBy) {
				refs = append(refs, storageutil.TrashRef{TrashName: item.TrashName})
			}
		}
		if len(refs) > 0 {
			result, err := Delete(DeleteParams{
				Device:   device,
				Items:    refs,
				EventBus: r.deps.EventBus,
			})
			deleted, removed, emptyErr = result.Deleted, result.Removed, err
		}
	}

	if _, rowErr := accessutil.DeleteRows(accessutil.DeleteRowsParams{
		Ctx:          context.WithoutCancel(c.Request.Context()),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		DeviceSerial: req.Serial,
		Paths:        removed,
	}); rowErr != nil {
		slog.Error("trash: could not delete access rows", "paths", removed, "err", rowErr)
	}
	DropBookEdits(context.WithoutCancel(c.Request.Context()), r.deps.Database, req.Serial, removed)
	if emptyErr != nil {
		return serverutil.ErrorResponse(emptyErr)
	}
	return serverutil.Ok().WithData(deletedResponse{
		Deleted: deleted,
	})
}

func (r *router) listTrash(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")

	result, err := List(ListParams{Device: r.trashDevice(c, serial)})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
		Access:       access,
		DeviceSerial: serial,
		Items:        result.Items,
	})
	return serverutil.Ok().WithData(listTrashResponse{
		RetentionDays: storageutil.TrashRetentionDays,
		Items:         visible.Items,
	})
}

func (r *router) listTrashContents(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")
	trashName := c.Query("trashName")

	device := r.trashDevice(c, serial)
	recorded, err := ReadEntry(ReadEntryParams{Device: device, TrashName: trashName})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if !access.CanSeeTrash(serial, trashName, recorded.Entry.OriginalPath, recorded.Entry.TrashedBy) {
		return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
	}

	result, err := ListContents(ListContentsParams{
		Device: device,
		Ref:    storageutil.TrashRef{TrashName: trashName, Path: c.Query("path")},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listTrashContentsResponse{
		Items:        result.Items,
		OriginalPath: result.OriginalPath,
		ExpiresAt:    result.ExpiresAt,
	})
}

func (r *router) listTrashPhotos(c *gin.Context) *serverutil.Response {
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")

	device := r.trashDevice(c, serial)
	listed, err := List(ListParams{Device: device})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
		Access:       access,
		DeviceSerial: serial,
		Items:        listed.Items,
	})
	result, err := ListPhotos(ListPhotosParams{
		Device:     device,
		Items:      visible.Items,
		Visibility: view,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listTrashPhotosResponse{
		RetentionDays: storageutil.TrashRetentionDays,
		Photos:        result.Photos,
	})
}

func (r *router) restoreTrash(c *gin.Context) *serverutil.Response {
	req, err := bindTrashItems(c.ShouldBindJSON)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Every item is checked before any is restored, the way the restore
	// checks the batch itself (#1905).
	device := r.trashDevice(c, req.Serial)
	for _, item := range req.Items {
		recorded, err := ReadEntry(ReadEntryParams{
			Device:    device,
			TrashName: item.TrashName,
		})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		entry := recorded.Entry
		if !access.CanSeeTrash(req.Serial, item.TrashName, entry.OriginalPath, entry.TrashedBy) {
			return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
		}
		destination := path.Dir(path.Join(entry.OriginalPath, item.Path))
		if !access.Check(req.Serial, destination, accessutil.Write).Allowed {
			return serverutil.Forbidden(apiutil.ErrReadOnly)
		}
	}

	result, err := Restore(RestoreParams{
		Device:   device,
		Items:    req.Items,
		Database: r.deps.Database,
		EventBus: r.deps.EventBus,
	})
	// Access rows come back out with each item, including the ones a failed
	// batch restored before it stopped (#1905).
	for _, item := range result.Restored {
		if _, rowErr := accessutil.MoveRows(accessutil.MoveRowsParams{
			Ctx:       context.WithoutCancel(c.Request.Context()),
			Database:  r.deps.Database,
			EventBus:  r.deps.EventBus,
			OldSerial: req.Serial,
			OldPath:   item.Source,
			NewSerial: req.Serial,
			NewPath:   item.Path,
		}); rowErr != nil {
			slog.Error("trash: could not carry access rows out of the trash", "from", item.Source, "to", item.Path, "err", rowErr)
		}
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	paths := make([]string, len(result.Restored))
	for i, item := range result.Restored {
		paths[i] = item.Path
	}
	return serverutil.Ok().WithData(restoreTrashResponse{
		RestoredPaths: paths,
	})
}
