// Package photoexportutil exports photos as new files for a purpose: smaller
// for an email, PNG for a document, without the location for a public post
// (#4209). An export always writes a new file, beside the photo or in a folder
// the person picks, or streams one to download; the photo is only read.
//
// A photo is rendered by [photoutil.Render]: decoded within
// [photoutil.MaxDecodePixels], turned upright by its EXIF orientation and the
// viewer's saved rotation, scaled down to a long edge and never up, and
// encoded straight to where it goes with the EXIF its [photoutil.MetadataPolicy]
// allows. An edit saved over a photo is the photo's file, so an export of an
// edited photo is of the edit.
//
// One photo exports in the request. Several run as one [jobutil] job of
// [Kind], as the account that queued it, with the job's progress the share
// of photos done.
package photoexportutil

// cspell:ignore photoexportutil

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Kind is the jobutil kind an export of several photos runs under.
const Kind = "photo-file-export"

// MaxPhotos is the most photos one export takes.
const MaxPhotos = 5000

// MinLongEdge and MaxLongEdge bound the long edge an export may ask for.
// Zero, not in that range, asks for the photo's own size.
const (
	MinLongEdge = 16
	MaxLongEdge = 16384
)

// The failures a caller can fix.
var (
	// ErrInvalidOptions is an option out of range or unknown.
	ErrInvalidOptions error = serverutil.NewHttpError(http.StatusBadRequest, "invalid export options")
	// ErrFormatUnavailable is a format the Quark cannot encode (WebP, AVIF,
	// HEIC): no pure-Go encoder exists for them, and HEIC carries a patent
	// question (#2382).
	ErrFormatUnavailable error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "the Quark cannot save photos in this format")
	// ErrNothingToExport is an export naming no photo.
	ErrNothingToExport error = serverutil.NewHttpError(http.StatusBadRequest, "choose at least one photo")
	// ErrTooManyPhotos is an export naming more than [MaxPhotos].
	ErrTooManyPhotos error = serverutil.NewHttpError(http.StatusBadRequest, fmt.Sprintf("an export takes at most %d photos", MaxPhotos))
	// ErrPhotoNotFound is a photo that is not there, or not one the account
	// can see.
	ErrPhotoNotFound error = serverutil.NewHttpError(http.StatusNotFound, "photo not found")
	// ErrFolderNotFound is a destination that is not a folder.
	ErrFolderNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the folder to export into does not exist")
	// ErrDestinationForbidden is a destination the account cannot add files
	// to.
	ErrDestinationForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you can't add files to that folder")
	// ErrNotAnImage is a photo the Quark cannot decode: not an image, a
	// format it has no decoder for (HEIC, RAW), or larger than
	// [photoutil.MaxDecodePixels].
	ErrNotAnImage error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "the Quark cannot read this photo")
	// ErrNoFreeName is a destination where every export name is taken.
	ErrNoFreeName error = serverutil.NewHttpError(http.StatusConflict, "no free name for the export")
)

// PartialError is an export of several photos that wrote some but not all.
type PartialError struct {
	Failed int
	Total  int
}

func (e *PartialError) Error() string {
	return fmt.Sprintf("%d of %d photos could not be exported", e.Failed, e.Total)
}

// Format is a format an export can be asked for. Only [FormatJPEG] and
// [FormatPNG] are encoded; the rest are [ErrFormatUnavailable].
type Format string // @name PhotoExportFormat

const (
	FormatJPEG Format = "jpeg"
	FormatPNG  Format = "png"
	FormatWebP Format = "webp"
	FormatAVIF Format = "avif"
	FormatHEIC Format = "heic"
)

// Options is how a photo is exported.
type Options struct {
	// LongEdge caps the long edge in pixels. Zero keeps the photo's size, and
	// so does a value over it: an export never upscales.
	LongEdge int    `json:"longEdge"`
	Format   Format `json:"format"`
	// Quality is the JPEG quality, 1 to 100; zero is
	// [photoutil.DefaultRenderQuality]. PNG ignores it.
	Quality int `json:"quality"`
	// Metadata is how much EXIF the export carries; empty is
	// [photoutil.MetadataRemoveLocation].
	Metadata photoutil.MetadataPolicy `json:"metadata"`
} // @name PhotoExportOptions

// Validate reports an option out of range as [ErrInvalidOptions], and a
// format the Quark cannot encode as [ErrFormatUnavailable].
func (o Options) Validate() error {
	switch o.Format {
	case FormatJPEG, FormatPNG:
	case FormatWebP, FormatAVIF, FormatHEIC:
		return fmt.Errorf("%w: %s", ErrFormatUnavailable, o.Format)
	default:
		return fmt.Errorf("%w: unknown format %q", ErrInvalidOptions, o.Format)
	}
	if o.LongEdge != 0 && (o.LongEdge < MinLongEdge || o.LongEdge > MaxLongEdge) {
		return fmt.Errorf("%w: long edge must be 0 or %d to %d", ErrInvalidOptions, MinLongEdge, MaxLongEdge)
	}
	if o.Quality < 0 || o.Quality > 100 {
		return fmt.Errorf("%w: quality must be 1 to 100", ErrInvalidOptions)
	}
	if o.Metadata != "" && !o.Metadata.Valid() {
		return fmt.Errorf("%w: unknown metadata policy %q", ErrInvalidOptions, o.Metadata)
	}
	return nil
}

// Extension is the file extension, dot included, an export in o is named
// with.
func (o Options) Extension() string { return o.renderFormat().Extension() }

// ContentType is the MIME type of an export in o.
func (o Options) ContentType() string { return o.renderFormat().ContentType() }

// Photo is a photo on a device, the empty serial being the internal drive.
type Photo struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
} // @name PhotoExportPhoto

// Folder is a folder on a device an export is written into.
type Folder struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
} // @name PhotoExportFolder

// FileName is the name an export of the photo at relPath in o starts from:
// "<name> (export).<ext>". [ExportPhoto] numbers it when it is taken.
func FileName(relPath string, o Options) string {
	base := path.Base(accessutil.Canonical(relPath))
	return base[:len(base)-len(path.Ext(base))] + " (export)" + o.Extension()
}

// RenderPhotoParams is a photo to render to a writer, for a download.
type RenderPhotoParams struct {
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Access is the account rendering it, which needs read access.
	Access  accessutil.Access
	Photo   Photo
	Options Options
	// Dst receives the encoded export.
	Dst io.Writer
}

// RenderPhotoResult is what was rendered.
type RenderPhotoResult struct {
	Width, Height int
}

// RenderPhoto renders a photo as params.Options asks to params.Dst. A failure
// before the first byte is written also wraps
// [photoutil.ErrRenderNotStarted], so a caller can still answer with an
// error.
func RenderPhoto(params RenderPhotoParams) (RenderPhotoResult, error) {
	if err := params.Options.Validate(); err != nil {
		return RenderPhotoResult{}, errors.Join(photoutil.ErrRenderNotStarted, err)
	}
	if !params.Access.Check(params.Photo.Serial, params.Photo.RelPath, accessutil.Read).Readable {
		return RenderPhotoResult{}, errors.Join(photoutil.ErrRenderNotStarted, ErrPhotoNotFound)
	}
	render, closeSrc, err := openRender(params.Ctx, params.Queries, params.Registry, params.Photo, params.Options)
	if err != nil {
		return RenderPhotoResult{}, errors.Join(photoutil.ErrRenderNotStarted, err)
	}
	defer closeSrc()
	result, err := render(params.Dst)
	return RenderPhotoResult(result), err
}

// ExportPhotoParams is a photo to export as a new file.
type ExportPhotoParams struct {
	Ctx context.Context
	// Database reads the photo's saved rotation and records the account as
	// the new file's owner.
	Database *db.DatabaseSqlc
	Registry vfs.Registry
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Access is the account exporting: it needs read access on the photo and
	// write access on the folder the export goes into.
	Access  accessutil.Access
	Photo   Photo
	Options Options
	// Folder is where the export goes. Nil puts it beside the photo.
	Folder *Folder
}

// ExportPhotoResult is the new file.
type ExportPhotoResult struct {
	Serial  string
	RelPath string
	Width   int
	Height  int
}

// ExportPhoto writes a new file holding the photo rendered as params.Options
// asks, named by [FileName] and numbered " (1)", " (2)", ... when that is
// taken. A name is claimed by the write itself, so two exports at once land
// under two names, and the photo is never touched.
func ExportPhoto(params ExportPhotoParams) (ExportPhotoResult, error) {
	ctx := params.Ctx
	if err := params.Options.Validate(); err != nil {
		return ExportPhotoResult{}, err
	}
	src := accessutil.Canonical(params.Photo.RelPath)
	dest := Folder{Serial: params.Photo.Serial, RelPath: accessutil.Canonical(path.Dir(src))}
	if params.Folder != nil {
		dest = Folder{Serial: params.Folder.Serial, RelPath: accessutil.Canonical(params.Folder.RelPath)}
	}
	if !params.Access.Check(params.Photo.Serial, src, accessutil.Read).Readable {
		return ExportPhotoResult{}, ErrPhotoNotFound
	}
	if !params.Access.Check(dest.Serial, dest.RelPath, accessutil.Write).Allowed {
		return ExportPhotoResult{}, ErrDestinationForbidden
	}
	dst, err := vfs.FilesFS(params.Registry, dest.Serial)
	if err != nil {
		return ExportPhotoResult{}, ErrFolderNotFound
	}
	if info, err := dst.Stat(ctx, dest.RelPath); err != nil || !info.IsDir {
		if err == nil || errors.Is(err, vfs.ErrNotFound) {
			return ExportPhotoResult{}, ErrFolderNotFound
		}
		return ExportPhotoResult{}, fmt.Errorf("stat %s: %w", dest.RelPath, err)
	}

	render, closeSrc, err := openRender(ctx, params.Database.Queries, params.Registry, params.Photo, params.Options)
	if err != nil {
		return ExportPhotoResult{}, err
	}
	defer closeSrc()
	written, size, err := writeNew(ctx, dst, dest.RelPath, FileName(src, params.Options), params.Options.ContentType(), render)
	if err != nil {
		return ExportPhotoResult{}, err
	}
	accessutil.RecordOwner(ctx, params.Database, params.Access, dest.Serial, written)
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: written, DeviceSerial: dest.Serial})
	}
	return ExportPhotoResult{Serial: dest.Serial, RelPath: written, Width: size.Width, Height: size.Height}, nil
}

// JobParams is what an export of several photos stores. Serial and RelPath
// are the folder it writes into, or the first photo's folder when each goes
// beside its photo, under the names [jobutil.Job.Source] reads.
type JobParams struct {
	Serial  string  `json:"serial"`
	RelPath string  `json:"relPath"`
	Photos  []Photo `json:"photos"`
	Options Options `json:"options"`
	// Folder is where every export goes. Nil puts each beside its photo.
	Folder *Folder `json:"folder,omitempty"`
}

// StartExportParams asks for an export of several photos.
type StartExportParams struct {
	Ctx   context.Context
	Queue *jobutil.Queue
	// Access is the account exporting. The job checks each photo against it
	// again as it runs.
	Access  accessutil.Access
	Photos  []Photo
	Options Options
	// Folder is where every export goes. Nil puts each beside its photo.
	Folder *Folder
}

// StartExportResult is the export that was queued.
type StartExportResult struct {
	JobID int64
}

// StartExport checks the options and the folder and queues the job that
// exports the photos. A photo the account cannot read or a folder it cannot
// write is found as the job runs, and counted as not exported.
func StartExport(params StartExportParams) (StartExportResult, error) {
	switch {
	case len(params.Photos) == 0:
		return StartExportResult{}, ErrNothingToExport
	case len(params.Photos) > MaxPhotos:
		return StartExportResult{}, ErrTooManyPhotos
	}
	if err := params.Options.Validate(); err != nil {
		return StartExportResult{}, err
	}
	job := JobParams{Photos: params.Photos, Options: params.Options, Folder: params.Folder}
	job.Serial, job.RelPath = params.Photos[0].Serial, accessutil.Canonical(path.Dir(accessutil.Canonical(params.Photos[0].RelPath)))
	if params.Folder != nil {
		job.Serial, job.RelPath = params.Folder.Serial, accessutil.Canonical(params.Folder.RelPath)
		if !params.Access.Check(job.Serial, job.RelPath, accessutil.Write).Allowed {
			return StartExportResult{}, ErrDestinationForbidden
		}
	}
	queued, err := params.Queue.Enqueue(params.Ctx, jobutil.EnqueueParams{
		Kind:   Kind,
		Name:   fmt.Sprintf("Export %d photos", len(params.Photos)),
		Params: job,
		UserID: params.Access.Principal().UserID,
	})
	if err != nil {
		return StartExportResult{}, fmt.Errorf("queue the export: %w", err)
	}
	return StartExportResult{JobID: queued.Job.ID}, nil
}

// NewHandlerParams configures [NewHandler].
type NewHandlerParams struct {
	Database *db.DatabaseSqlc
	Storage  *storageutil.StorageService
	Registry vfs.Registry
	EventBus *eventbus.Bus
	// IOSemaphore throttles full-photo decodes to yield to interactive
	// requests. Nil does not throttle.
	IOSemaphore *iosemutil.Semaphore
}

// NewHandler returns the jobutil Handler for [Kind]. It exports each photo
// as the account that queued the job, with its access as it stands now.
// Private photos are skipped because background jobs have no unlocked session,
// and archived marks are carried onto exported copies. One that fails is
// counted and the rest go on; the job then fails with a [PartialError]. A
// canceled job stops between photos.
func NewHandler(params NewHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode export params: %w", err)
			}
			creator, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
				Ctx: ctx, Database: params.Database, Storage: params.Storage, UserID: jobutil.UserID(ctx),
			})
			if err != nil {
				return err
			}
			userID := creator.Access.Principal().UserID
			marks, err := visibilityutil.Load(visibilityutil.LoadParams{
				Ctx: ctx, Queries: params.Database.Queries, UserID: userID,
			})
			if err != nil {
				return err
			}
			exportOne := func(photo Photo) (ExportPhotoResult, error) {
				if params.IOSemaphore != nil {
					if !params.IOSemaphore.AcquireDefault(ctx) {
						if err := ctx.Err(); err != nil {
							return ExportPhotoResult{}, err
						}
						return ExportPhotoResult{}, fmt.Errorf("export: IO semaphore timeout decoding %s", photo.RelPath)
					}
					defer params.IOSemaphore.Release()
				}
				return ExportPhoto(ExportPhotoParams{
					Ctx: ctx, Database: params.Database, Registry: params.Registry, EventBus: params.EventBus,
					Access: creator.Access, Photo: photo, Options: job.Options, Folder: job.Folder,
				})
			}
			failed := 0
			for i, photo := range job.Photos {
				if err := ctx.Err(); err != nil {
					return err
				}
				if !marks.View.Servable(photo.Serial, photo.RelPath) {
					failed++
				} else if exported, err := exportOne(photo); err != nil {
					if ctx.Err() != nil {
						return ctx.Err()
					}
					failed++
				} else {
					carryMarks(ctx, params.Database.Queries, userID, marks.View, photo, Photo{Serial: exported.Serial, RelPath: exported.RelPath})
				}
				report(float64(i+1) / float64(len(job.Photos)))
			}
			if failed > 0 {
				return &PartialError{Failed: failed, Total: len(job.Photos)}
			}
			return nil
		},
		Validate: func(raw json.RawMessage) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode export params: %w", err)
			}
			return job.Options.Validate()
		},
	}
}
