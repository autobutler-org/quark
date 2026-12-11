package photoutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"math"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// BackfillHashesParams points the backfill at the photo library.
type BackfillHashesParams struct {
	Ctx     context.Context
	Queries db.Querier
	// Registry enumerates the library the way [ListPhotos] does, and each
	// photo is read through its device's namespace in it.
	Registry vfs.Registry
	// IOSemaphore, when set, is held while each photo is read. Photos are
	// read one at a time, so the pass takes at most one slot from requests.
	IOSemaphore *iosemutil.Semaphore
	// Control, when set, hears what the pass counts and holds it between
	// photos while paused (#3556).
	Control *IndexControl
	// EventBus, when set, hears photo_index_changed as the pass starts,
	// makes progress, and finishes.
	EventBus *eventbus.Bus
	// Index, when set, lists the library from memory instead of walking it.
	Index *indexutil.FileIndex
	// Warm, when set, hears every library photo outside the trash once the
	// pass is done, hashed by it or not, so its grid thumbnail can be
	// generated ahead of the first request (#4219). It may block.
	Warm func(DuplicatePhoto)
}

// BackfillHashesResult counts what the backfill did.
type BackfillHashesResult struct {
	// Scanned is the photos in the library.
	Scanned int
	// Hashed is the photos that had no complete row and now have one.
	Hashed int
	// Dated is the photos whose hashes were complete but whose capture date
	// had never been read (#2592), or which had never been looked at for an
	// embedded video (#3502) or a panorama projection (#4505), and now have
	// been.
	Dated int
	// Failed is the photos that could not be read or stored, or that no
	// decoder here could give a perceptual hash.
	Failed int
}

// BackfillHashes hashes every library photo that has no photo_hashes row, or
// a row missing its dHash or content hash, and leaves every complete row
// alone. A complete row whose capture date was never read — every row a
// device stored before #2592 — has its EXIF read, and nothing re-hashed; so
// has one never looked at for an embedded video (#3502) or read for its
// projection (#4505). Photos only used to be hashed when their thumbnail was generated,
// and never by content, so a library whose thumbnails were already cached had
// nothing for [ListDuplicates] to group (#1666). It is idempotent: once
// everything is hashed a run costs one library listing and one query, and a
// pass stopped part way picks up where it left off.
//
// A photo that cannot be decoded keeps the dHash it already had, which a
// client may have sent with its thumbnail, and gains a content hash. Without
// one it is counted failed, with its reason in the [IndexControl].
// ponytail: failures live in memory, so such a photo is read again on every
// run; record them if a library of those shows up.
func BackfillHashes(params BackfillHashesParams) (BackfillHashesResult, error) {
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		return BackfillHashesResult{}, err
	}
	library, err := ListPhotos(ListPhotosParams{
		Ctx: params.Ctx, Registry: params.Registry,
		Access: system.Access, Limit: math.MaxInt, Index: params.Index,
	})
	if err != nil {
		return BackfillHashesResult{}, fmt.Errorf("list photos: %w", err)
	}
	rows, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return BackfillHashesResult{}, fmt.Errorf("list photo hashes: %w", err)
	}
	complete := map[DuplicatePhoto]bool{}
	dated := map[DuplicatePhoto]bool{}
	motionChecked := map[DuplicatePhoto]bool{}
	projected := map[DuplicatePhoto]bool{}
	knownDHash := map[DuplicatePhoto]string{}
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		complete[key] = row.Dhash.Valid && row.HasContentHash
		dated[key] = row.TakenChecked
		motionChecked[key] = row.MotionChecked
		projected[key] = row.ProjectionChecked
		knownDHash[key] = row.Dhash.String
	}

	var todo, listed []DuplicatePhoto
	total, hashed, datesRead := 0, 0, 0
	for _, photo := range library.Photos {
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if storageutil.IsTrashPath(key.RelPath) {
			continue
		}
		total++
		listed = append(listed, key)
		if complete[key] {
			hashed++
		}
		if dated[key] {
			datesRead++
		}
		if !complete[key] || !dated[key] || !motionChecked[key] || !projected[key] {
			todo = append(todo, key)
		}
	}
	params.Control.begin(total, hashed, datesRead)
	publishIndexChanged(params.EventBus)
	result := BackfillHashesResult{Scanned: len(library.Photos)}
	err = backfillPhotos(params, todo, complete, dated, projected, knownDHash, &result)
	params.Control.finish(err == nil)
	publishIndexChanged(params.EventBus)
	if err == nil && params.Warm != nil {
		for _, photo := range listed {
			params.Warm(photo)
		}
	}
	return result, err
}

// backfillPhotos indexes each photo in todo, waiting out a pause before each
// one, and counts what happened in result.
func backfillPhotos(
	params BackfillHashesParams, todo []DuplicatePhoto,
	complete, dated, projected map[DuplicatePhoto]bool, knownDHash map[DuplicatePhoto]string,
	result *BackfillHashesResult,
) error {
	for _, key := range todo {
		// Checked between photos, with no IO slot held, so a paused pass
		// leaves every slot to requests.
		if err := params.Control.waitWhilePaused(params.Ctx); err != nil {
			return err
		}
		var err error
		failure := ""
		hashedNow, datedNow := false, false
		if complete[key] {
			err = backfillHeaders(params, key, dated[key], projected[key])
			datedNow = err == nil && !dated[key]
		} else {
			var decodeErr error
			decodeErr, err = backfillPhoto(params, key, knownDHash[key])
			if err == nil {
				hashedNow, datedNow = decodeErr == nil, !dated[key]
			}
			if decodeErr != nil {
				log.Printf("[photo-hashes] %q (serial=%q): no perceptual hash: %v", key.RelPath, key.DeviceSerial, decodeErr)
				failure = indexFailureReason(key.RelPath, decodeErr)
			}
		}
		if err != nil {
			log.Printf("[photo-hashes] %q (serial=%q): %v", key.RelPath, key.DeviceSerial, err)
			failure = IndexFailureUnreadable
		}
		switch {
		case failure != "":
			result.Failed++
		case complete[key]:
			result.Dated++
		default:
			result.Hashed++
		}
		progress := params.Control.indexed(hashedNow, datedNow)
		if failure != "" {
			progress = params.Control.failed(IndexFailure{
				Serial: key.DeviceSerial, RelPath: key.RelPath, Reason: failure,
			}) || progress
		}
		if progress {
			publishIndexChanged(params.EventBus)
		}
	}
	return nil
}

// indexFailureReason names why relPath would not decode. A camera RAW is
// missing a converter only when it has no embedded preview to decode instead.
func indexFailureReason(relPath string, decodeErr error) string {
	switch {
	case errors.Is(decodeErr, ErrImageTooLarge):
		return IndexFailureTooLarge
	case IsRawFile(relPath) && (errors.Is(decodeErr, ErrNoRawPreview) || errors.Is(decodeErr, errNoRawConverter)) &&
		!IsRawConverterAvailable():
		return IndexFailureMissingConverter
	default:
		return IndexFailureUndecodable
	}
}

// backfillPhoto hashes one photo under the IO semaphore, keeping dhash when
// the file will not decode. decodeErr is why the photo still has no dHash
// once its content hash is stored; err is why nothing was stored.
func backfillPhoto(params BackfillHashesParams, photo DuplicatePhoto, dhash string) (decodeErr, err error) {
	release, err := acquireBackfillSlot(params)
	if err != nil {
		return nil, err
	}
	defer release()
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return nil, err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	decoded, decodeErr := DHashSource(params.Ctx, fsys, photo.RelPath, f)
	if decodeErr == nil {
		dhash = decoded
	}
	if _, err := StorePhotoHashes(StorePhotoHashesParams{
		Ctx: params.Ctx, Queries: params.Queries,
		Serial: photo.DeviceSerial, RelPath: photo.RelPath,
		DHash: dhash, Source: f,
	}); err != nil {
		return nil, err
	}
	if dhash != "" {
		return nil, nil
	}
	return decodeErr, nil
}

// backfillHeaders reads what one already-hashed photo's headers hold, under
// the IO semaphore: its capture date and GPS position, unless dated says that
// was read before, its projection, unless projected says the same, and the
// size of a video embedded in it. Only the EXIF header and the file's trailer
// are read, not the whole file.
func backfillHeaders(params BackfillHashesParams, photo DuplicatePhoto, dated, projected bool) error {
	release, err := acquireBackfillSlot(params)
	if err != nil {
		return err
	}
	defer release()
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return err
	}
	defer f.Close()
	if !dated || !projected {
		facts, err := readExifFacts(f, photo.RelPath)
		if err != nil {
			return err
		}
		if !dated {
			if err := params.Queries.SetPhotoTakenAt(params.Ctx, facts.setParams(photo)); err != nil {
				return err
			}
		}
		if !projected {
			if err := params.Queries.SetPhotoProjection(params.Ctx, db.SetPhotoProjectionParams{
				Projection:   sql.NullString{String: facts.projection, Valid: true},
				DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
			}); err != nil {
				return err
			}
		}
	}
	motionVideoBytes, ok := readMotionVideoBytes(f, photo.RelPath)
	if !ok {
		return fmt.Errorf("look for an embedded video in %q", photo.RelPath)
	}
	return params.Queries.SetPhotoMotionVideo(params.Ctx, db.SetPhotoMotionVideoParams{
		MotionVideoBytes: sql.NullInt64{Int64: motionVideoBytes, Valid: true},
		DeviceSerial:     photo.DeviceSerial, RelPath: photo.RelPath,
	})
}

// acquireBackfillSlot waits for the IO semaphore, when there is one, and
// returns its release.
func acquireBackfillSlot(params BackfillHashesParams) (func(), error) {
	sem := params.IOSemaphore
	if sem == nil {
		return func() {}, nil
	}
	// Wait as long as it takes: requests come first.
	for !sem.AcquireDefault(params.Ctx) {
		if err := params.Ctx.Err(); err != nil {
			return nil, err
		}
	}
	return sem.Release, nil
}
