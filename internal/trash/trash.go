package trash

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"log/slog"
	"path"
	"strings"
	"time"
)

// ErrNoTrash reports a namespace that has no trash: one that does not
// implement [vfs.Trasher].
var ErrNoTrash = errors.New("this storage has no trash")

// Device names the device whose trash an operation addresses. An unknown
// serial is storageutil.ErrDeviceNotFound.
type Device struct {
	// Ctx is the operation's context; nil is context.Background().
	Ctx context.Context
	// Registry resolves the device's namespace, [vfs.FilesNamespace](Serial).
	// Nil holds no namespaces, so every device is not found.
	Registry vfs.Registry
	// Serial names the device, empty for the internal one.
	Serial string
}

// TrashParams moves files to a device's trash.
type TrashParams struct {
	Device
	// RootDir is the directory Paths are relative to.
	RootDir string
	Paths   []string
	// TrashedBy is the user trashing the files (#1905).
	TrashedBy int64
}

// TrashResult lists what was moved into the trash. When Trash fails partway
// it still lists what was moved before the failure.
type TrashResult struct {
	Trashed []vfs.TrashedItem
}

// Trash moves files into the device's trash. It publishes nothing: the caller
// knows which deletes to announce.
func Trash(params TrashParams) (TrashResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return TrashResult{}, err
	}
	trashed, err := trasher.Trash(ctxOf(params.Device), params.Paths, vfs.TrashOptions{
		RootDir:   params.RootDir,
		TrashedBy: params.TrashedBy,
	})
	return TrashResult{Trashed: trashed}, err
}

// ListParams lists a device's trash.
type ListParams struct {
	Device
}

// ListResult is the device's trash, most recently trashed first.
type ListResult struct {
	Items []vfs.TrashItem
}

// List returns everything in the device's trash.
func List(params ListParams) (ListResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return ListResult{}, err
	}
	items, err := trasher.ListTrash(ctxOf(params.Device))
	return ListResult{Items: items}, err
}

// ListPhotosParams names the trashed items to look for photos in, on one
// device.
type ListPhotosParams struct {
	Device
	// Items are the trashed items the caller may see, from [List] filtered by
	// access; a folder among them is searched all the way down.
	Items []vfs.TrashItem
	// Visibility hides photos the caller may not see right now, such as private
	// photos while the private collection is locked. The zero View hides
	// nothing.
	Visibility visibilityutil.View
}

// TrashPhoto is one image in the trash: a trashed image, or an image inside
// a trashed folder.
type TrashPhoto struct {
	// TrashName and Path address it in a restore or delete, and as
	// .trash/<TrashName>/<Path> in a thumbnail request. Path is empty for a
	// trashed image itself.
	TrashName string `json:"trashName"`
	Path      string `json:"path"`
	Name      string `json:"name"`
	// OriginalPath is where a restore puts it back, relative to the device's
	// files directory. Empty when the trashed item's metadata is missing.
	OriginalPath string    `json:"originalPath"`
	Size         int64     `json:"size"`
	TrashedAt    time.Time `json:"trashedAt"`
	// ExpiresAt is when the hourly purge deletes it for good.
	ExpiresAt time.Time `json:"expiresAt"`
}

// ListPhotosResult is every image in Items, most recently trashed first, and
// by path within one trashed folder.
type ListPhotosResult struct {
	Photos []TrashPhoto
}

// ListPhotos finds the images among a device's trashed items and inside its
// trashed folders, for the Photos page's Recently deleted view (#4180).
func ListPhotos(params ListPhotosParams) (ListPhotosResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return ListPhotosResult{}, err
	}
	photos := []TrashPhoto{}
	for _, item := range params.Items {
		found, err := trashedPhotos(ctxOf(params.Device), trasher, item)
		if err != nil {
			return ListPhotosResult{}, err
		}
		for _, photo := range found {
			if params.Visibility.Servable(params.Serial, storageutil.TrashPath(photo.TrashName, photo.Path)) {
				photos = append(photos, photo)
			}
		}
	}
	return ListPhotosResult{Photos: photos}, nil
}

// ReadEntryParams names one trashed item.
type ReadEntryParams struct {
	Device
	TrashName string
}

// ReadEntryResult is what the trash recorded about the item; the zero entry
// when its record is missing.
type ReadEntryResult struct {
	Entry vfs.TrashEntry
}

// ReadEntry reads one trashed item's record, so a caller can decide who may
// act on it before anything is touched (#1905).
func ReadEntry(params ReadEntryParams) (ReadEntryResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return ReadEntryResult{}, err
	}
	entry, err := trasher.ReadTrashEntry(ctxOf(params.Device), params.TrashName)
	return ReadEntryResult{Entry: entry}, err
}

// ListContentsParams names a folder in a device's trash.
type ListContentsParams struct {
	Device
	Ref vfs.TrashRef
}

// ListContentsResult is what the folder holds, where it would be restored to,
// and when the trashed item expires.

// ListContents lists a trashed folder, or a folder inside one.
func ListContents(params ListContentsParams) (vfs.TrashContents,

	error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return vfs.TrashContents{},

			err
	}
	contents, err := trasher.ListTrashContents(ctxOf(params.Device), params.Ref)
	return contents, err
}

// RestoreParams names trashed items to put back.
type RestoreParams struct {
	Device
	Items []vfs.TrashRef
	// Database, when set, brings each restored book's correction back with it
	// (#5228) before anything hears the book is back.
	Database *db.DatabaseSqlc
	// EventBus hears upload (a file) or new_folder (a folder) for each
	// restored item, then trash_changed. Nil skips them.
	EventBus *eventbus.Bus
}

// RestoreResult lists what was restored. When Restore fails partway it still
// lists what made it back before the failure.
type RestoreResult struct {
	Restored []vfs.RestoredItem
}

// Restore moves trashed items back to where they came from.
func Restore(params RestoreParams) (RestoreResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return RestoreResult{}, err
	}
	restored, err := trasher.RestoreTrash(ctxOf(params.Device), params.Items)
	if params.Database != nil {
		restoreCtx := context.WithoutCancel(ctxOf(params.Device))
		for _, item := range restored {
			if rowErr := reading.MoveBookEdits(restoreCtx, params.Database.Queries,
				params.Serial, item.Source, params.Serial, item.Path); rowErr != nil {
				slog.Error("trash: could not bring book corrections back", "from", item.Source, "to", item.Path, "err", rowErr)
			}
		}
		if fsys, fsErr := vfs.FilesFS(params.Registry, params.Serial); fsErr == nil {
			reindexRestoredMedia(restoreCtx, params.Database.Queries, fsys, params.Serial, restored)
		}
	}
	publishRestored(params.EventBus, params.Serial, restored)
	return RestoreResult{Restored: restored}, err
}

// DeleteParams names trashed items to delete for good.
type DeleteParams struct {
	Device
	Items []vfs.TrashRef
	// EventBus hears trash_changed once anything is deleted. Nil skips it.
	EventBus *eventbus.Bus
}

// DeleteResult counts the items deleted and lists each as a TrashPath, so what
// was keyed on it can go too. When the delete fails partway it still lists
// what went.
type DeleteResult struct {
	Deleted int
	Removed []string
}

// Delete permanently deletes the named items from the device's trash.
func Delete(params DeleteParams) (DeleteResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return DeleteResult{}, err
	}
	removed, err := trasher.DeleteTrash(ctxOf(params.Device), params.Items)
	publishTrashChanged(params.EventBus, params.Serial, len(removed))
	return DeleteResult{Deleted: len(removed), Removed: removed}, err
}

// EmptyParams names the device whose trash to empty.
type EmptyParams struct {
	Device
	// EventBus hears trash_changed once anything is deleted. Nil skips it.
	EventBus *eventbus.Bus
}

// EmptyResult counts the items deleted and lists each as a TrashPath.
type EmptyResult struct {
	Deleted int
	Removed []string
}

// Empty permanently deletes everything in the device's trash.
func Empty(params EmptyParams) (EmptyResult, error) {
	trasher, err := trasherFor(params.Device)
	if err != nil {
		return EmptyResult{}, err
	}
	removed, err := trasher.EmptyTrash(ctxOf(params.Device))
	publishTrashChanged(params.EventBus, params.Serial, len(removed))
	return EmptyResult{Deleted: len(removed), Removed: removed}, err
}

// PurgeExpiredParams configures a sweep of every device's trash.
type PurgeExpiredParams struct {
	Ctx context.Context
	// Registry holds a namespace per device; every files namespace with a
	// trash is swept. Nil sweeps nothing.
	Registry vfs.Registry
	// EventBus hears trash_changed for each device that lost an item. Nil
	// skips it.
	EventBus *eventbus.Bus
	// Now is when the sweep runs; zero is time.Now().
	Now time.Time
}

// Removal is one item a sweep deleted.
type Removal struct {
	DeviceSerial string
	// Path is the item as a TrashPath.
	Path string
}

// PurgeExpiredResult counts and lists the items the sweep deleted.
type PurgeExpiredResult struct {
	Purged  int
	Removed []Removal
}

// PurgeExpired deletes the items whose retention ran out from the trash of
// every device. A device that fails does not stop the sweep; its error is
// joined into the one returned.
func PurgeExpired(params PurgeExpiredParams) (PurgeExpiredResult, error) {
	return purgeExpired(params)
}

// ctxOf is d's context, or context.Background() when it has none.
func ctxOf(d Device) context.Context {
	if d.Ctx == nil {
		return context.Background()
	}
	return d.Ctx
}

// trasherFor resolves the trash of the device d names. A serial with no
// namespace, or no registry at all, is storageutil.ErrDeviceNotFound, so a
// request for an unplugged drive never lands on another device's trash.
func trasherFor(d Device) (vfs.Trasher, error) {
	fsys, err := vfs.FilesFS(d.Registry, d.Serial)
	if err != nil {
		return nil, fmt.Errorf("%w: %s", storageutil.ErrDeviceNotFound, d.Serial)
	}
	trasher, ok := fsys.(vfs.Trasher)
	if !ok {
		return nil, ErrNoTrash
	}
	return trasher, nil
}

// publishTrashChanged tells open Trash pages to refresh once changed items
// have come or gone. A nil bus is a caller that does not care.
func publishTrashChanged(bus *eventbus.Bus, serial string, changed int) {
	if bus != nil && changed > 0 {
		bus.Publish(eventbus.Event{Kind: eventbus.EventTrashChanged, DeviceSerial: serial})
	}
}

// publishRestored announces restored items the way an uploaded file or a new
// folder is announced, so open file lists, the file index and the content
// indexer all pick them up without learning a new event kind, then that the
// trash changed.
func publishRestored(bus *eventbus.Bus, serial string, restored []vfs.RestoredItem) {
	if bus == nil {
		return
	}
	for _, item := range restored {
		kind := eventbus.EventUpload
		if item.IsDir {
			kind = eventbus.EventNewFolder
		}
		bus.Publish(eventbus.Event{Kind: kind, Path: item.Path, DeviceSerial: serial})
	}
	publishTrashChanged(bus, serial, len(restored))
}

func purgeExpired(params PurgeExpiredParams) (PurgeExpiredResult, error) {
	registry := params.Registry
	if registry == nil {
		return PurgeExpiredResult{}, nil
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	now := params.Now
	if now.IsZero() {
		now = time.Now().UTC()
	}

	var result PurgeExpiredResult
	var errs []error
	for _, ns := range registry.List("") {
		serial, ok := vfs.FilesNamespaceSerial(ns.ID)
		if !ok {
			continue
		}
		fsys, ok := registry.Get(ns.ID)
		if !ok {
			continue // unregistered since the listing
		}
		trasher, ok := fsys.(vfs.Trasher)
		if !ok {
			continue
		}
		removed, err := trasher.PurgeExpiredTrash(ctx, now)
		result.Purged += len(removed)
		for _, p := range removed {
			result.Removed = append(result.Removed, Removal{DeviceSerial: serial, Path: p})
		}
		publishTrashChanged(params.EventBus, serial, len(removed))
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", ns.ID, err))
		}
	}
	return result, errors.Join(errs...)
}

// trashedPhotos is item itself when it is an image, and every image inside it
// when it is a folder, walked one folder listing at a time.
func trashedPhotos(ctx context.Context, trasher vfs.Trasher, item vfs.TrashItem) ([]TrashPhoto, error) {
	photo := TrashPhoto{
		TrashName: item.TrashName, Name: item.Name, OriginalPath: item.OriginalPath,
		Size: item.Size, TrashedAt: item.TrashedAt, ExpiresAt: item.ExpiresAt,
	}
	if !item.IsDir {
		if !isImage(item.Name) {
			return nil, nil
		}
		return []TrashPhoto{photo}, nil
	}
	var photos []TrashPhoto
	folders := []string{""}
	for len(folders) > 0 {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		folder := folders[0]
		folders = folders[1:]
		contents, err := trasher.ListTrashContents(ctx, vfs.TrashRef{TrashName: item.TrashName, Path: folder})
		if err != nil {
			return nil, err
		}
		for _, entry := range contents.Items {
			if entry.IsDir {
				folders = append(folders, entry.Path)
				continue
			}
			if !isImage(entry.Name) {
				continue
			}
			inside := photo
			inside.Path = entry.Path
			inside.Name = entry.Name
			inside.Size = entry.Size
			if item.OriginalPath != "" {
				inside.OriginalPath = path.Join(item.OriginalPath, entry.Path)
			}
			photos = append(photos, inside)
		}
	}
	return photos, nil
}

// isImage reports whether name is an image by its extension, the way the
// photo library decides what it lists.
func isImage(name string) bool {
	return strings.HasPrefix(vfs.MimeTypeForName(name), "image/")
}

// reindexRestoredMedia synchronously hashes restored images and videos back
// into photo_hashes and bumps the library hash epoch so backup status stops
// reporting restored items as deleted on the Quark (#3701).
func reindexRestoredMedia(
	ctx context.Context,
	queries db.Querier,
	fsys vfs.VFS,
	serial string,
	restored []vfs.RestoredItem,
) {
	if queries == nil || fsys == nil || len(restored) == 0 {
		return
	}
	indexedAny := false
	for _, item := range restored {
		if !item.IsDir {
			if indexRestoredMediaFile(ctx, queries, fsys, serial, item.Path) {
				indexedAny = true
			}
			continue
		}
		dirs := []string{item.Path}
		for len(dirs) > 0 {
			dir := dirs[0]
			dirs = dirs[1:]
			entries, err := fsys.List(ctx, dir, nil)
			if err != nil {
				slog.Warn("trash: list restored folder for photo hash reindex", "path", dir, "err", err)
				continue
			}
			for _, entry := range entries {
				child := path.Join(dir, entry.Name)
				if entry.IsDir {
					dirs = append(dirs, child)
					continue
				}
				if indexRestoredMediaFile(ctx, queries, fsys, serial, child) {
					indexedAny = true
				}
			}
		}
	}
	if indexedAny {
		if _, err := queries.BumpPhotoHashEpoch(ctx); err != nil {
			slog.Warn("trash: bump photo hash epoch after restore", "err", err)
		}
	}
}

func indexRestoredMediaFile(ctx context.Context, queries db.Querier, fsys vfs.VFS, serial, relPath string) bool {
	clean := accessutil.Canonical(relPath)
	if clean == "" || storageutil.IsTrashPath(clean) || storageutil.IsBackupPath(clean) {
		return false
	}
	ft := storageutil.DetermineFileTypeFromPath(clean)
	if ft != storageutil.FileTypeImage && ft != storageutil.FileTypeVideo {
		return false
	}
	info, err := fsys.Stat(ctx, clean)
	if err != nil {
		slog.Warn("trash: stat restored media for hash reindex", "path", clean, "err", err)
		return false
	}
	f, err := fsys.Open(ctx, clean)
	if err != nil {
		slog.Warn("trash: open restored media for hash reindex", "path", clean, "err", err)
		return false
	}
	h := sha256.New()
	n, copyErr := io.Copy(h, f)
	_ = f.Close()
	if copyErr != nil {
		slog.Warn("trash: hash restored media", "path", clean, "err", copyErr)
		return false
	}
	if err := queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		DeviceSerial: serial,
		RelPath:      clean,
		ContentHash:  sql.NullString{String: hex.EncodeToString(h.Sum(nil)), Valid: true},
		FileSize:     sql.NullInt64{Int64: n, Valid: true},
		FileMtime:    sql.NullTime{Time: info.ModTime.UTC(), Valid: !info.ModTime.IsZero()},
	}); err != nil {
		slog.Warn("trash: store restored media hash", "path", clean, "err", err)
		return false
	}
	return true
}
