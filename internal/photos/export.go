package photos

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"log/slog"
	"net/http"
	"path"
)

// renderFormat is the photoutil format o.Format encodes as.
func (o Options) renderFormat() RenderFormat {
	if o.Format == FormatPNG {
		return RenderPNG
	}
	return RenderJPEG
}

// renderFunc encodes a photo to w.
type renderFunc func(w io.Writer) (RenderResult, error)

// openRender opens a photo and returns what renders it as o asks, and what
// closes it. A missing photo is [ErrPhotoNotFound]; one that cannot be
// decoded fails the render with [ErrNotAnImage].
func openRender(ctx context.Context, queries db.Querier, registry vfs.Registry, photo ExportTarget, o Options) (renderFunc, func(), error) {
	fsys, err := vfs.FilesFS(registry, photo.Serial)
	if err != nil {
		return nil, nil, ErrPhotoNotFound
	}
	quarters, err := rotationOf(ctx, queries, photo)
	if err != nil {
		return nil, nil, err
	}
	canonical := accessutil.Canonical(photo.RelPath)
	policy := o.Metadata
	if policy == "" {
		policy = MetadataRemoveLocation
	}
	if IsRawFile(canonical) {
		info, statErr := fsys.Stat(ctx, canonical)
		if errors.Is(statErr, vfs.ErrNotFound) || errors.Is(statErr, vfs.ErrIsDirectory) || (statErr == nil && info.IsDir) {
			return nil, nil, ErrPhotoNotFound
		}
		if statErr != nil {
			return nil, nil, fmt.Errorf("stat %s: %w", photo.RelPath, statErr)
		}
		render := func(w io.Writer) (RenderResult, error) {
			result, err := RenderRaw(RenderRawParams{
				Ctx: ctx, FS: fsys, RelPath: canonical,
				RotationQuarters: quarters, LongEdge: o.LongEdge, Format: o.renderFormat(),
				Quality: o.Quality, Metadata: policy, Dst: w,
			})
			if errors.Is(err, ErrRenderNotStarted) {
				return result, errors.Join(ErrNotAnImage, err)
			}
			return result, err
		}
		return render, func() {}, nil
	}
	file, err := fsys.Open(ctx, canonical)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return nil, nil, ErrPhotoNotFound
	}
	if err != nil {
		return nil, nil, fmt.Errorf("open %s: %w", photo.RelPath, err)
	}
	render := func(w io.Writer) (RenderResult, error) {
		if _, err := file.Seek(0, io.SeekStart); err != nil {
			return RenderResult{}, errors.Join(ErrRenderNotStarted, err)
		}
		result, err := Render(RenderParams{
			Src: file, RotationQuarters: quarters, LongEdge: o.LongEdge, Format: o.renderFormat(),
			Quality: o.Quality, Metadata: policy, Dst: w,
		})
		if errors.Is(err, ErrRenderNotStarted) {
			return result, errors.Join(ErrNotAnImage, err)
		}
		return result, err
	}
	return render, func() { _ = file.Close() }, nil
}

// rotationOf is the viewer's saved turn for a photo, zero when none is saved.
func rotationOf(ctx context.Context, queries db.Querier, photo ExportTarget) (int64, error) {
	quarters, err := queries.GetPhotoRotation(ctx, db.GetPhotoRotationParams{
		DeviceSerial: photo.Serial, RelPath: photo.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("get photo rotation: %w", err)
	}
	return quarters, nil
}

// writeNew writes what render encodes to a new file in dir named name,
// numbered " (1)", " (2)", ... before its extension while that is taken, and
// returns its path. A name already taken is refused before the render
// starts, so trying the next one costs nothing; one taken while the render
// streamed into it costs a second render.
func writeNew(ctx context.Context, fsys vfs.VFS, dir, name, contentType string, render renderFunc) (string, RenderResult, error) {
	ext := path.Ext(name)
	stem := name[:len(name)-len(ext)]
	for i := 0; i <= maxNames; i++ {
		dest := path.Join(dir, name)
		if i > 0 {
			dest = path.Join(dir, fmt.Sprintf("%s (%d)%s", stem, i, ext))
		}
		dest = accessutil.Canonical(dest)
		content := &lazyRender{render: render}
		err := fsys.Write(ctx, dest, content, vfs.WriteOptions{IfNoneMatch: "*", ContentType: contentType})
		result, renderErr := content.wait()
		switch {
		case renderErr != nil:
			return "", result, renderErr
		case errors.Is(err, vfs.ErrConflict):
			continue
		case err != nil:
			return "", result, fmt.Errorf("write %s: %w", dest, err)
		}
		return dest, result, nil
	}
	return "", RenderResult{}, ErrExportNoFreeName
}

// carryMarks gives an exported copy the creator's own archived/private marks
// on the source photo. A failure is logged: the copy is written and the user
// can still mark it.
func carryMarks(ctx context.Context, queries db.Querier, userID int64, view visibilityutil.View, from, to ExportTarget) {
	if queries == nil || userID == 0 {
		return
	}
	for state, marked := range map[string]bool{
		visibilityutil.StateArchived: view.Archived(from.Serial, from.RelPath),
		visibilityutil.StatePrivate:  view.Private(from.Serial, from.RelPath),
	} {
		if !marked {
			continue
		}
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: ctx, Queries: queries, UserID: userID, View: view,
			State: state, Marked: true, Photos: []visibilityutil.Photo{{Serial: to.Serial, RelPath: to.RelPath}},
		}); err != nil {
			slog.Error("photo export: could not carry a mark to an export", "state", state, "path", to.RelPath, "err", err)
		}
	}
}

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
	// ErrExportTooManyPhotos is an export naming more than [MaxPhotos].
	ErrExportTooManyPhotos error = serverutil.NewHttpError(http.StatusBadRequest, fmt.Sprintf("an export takes at most %d photos", MaxPhotos))
	// ErrPhotoNotFound is a photo that is not there, or not one the account
	// can see.
	ErrPhotoNotFound error = serverutil.NewHttpError(http.StatusNotFound, "photo not found")
	// ErrFolderNotFound is a destination that is not a folder.
	ErrFolderNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the folder to export into does not exist")
	// ErrDestinationForbidden is a destination the account cannot add files
	// to.
	ErrDestinationForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you can't add files to that folder")
	// ErrNotAnImage is a photo the Quark cannot decode: not an image, a
	// format it has no decoder for (RAW), or larger than
	// [photoutil.MaxDecodePixels].
	ErrNotAnImage error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "the Quark cannot read this photo")
	// ErrExportNoFreeName is a destination where every export name is taken.
	ErrExportNoFreeName error = serverutil.NewHttpError(http.StatusConflict, "no free name for the export")
)

// ExportPartialError is an export of several photos that wrote some but not all.
type ExportPartialError struct {
	Failed int
	Total  int
}

func (e *ExportPartialError) Error() string {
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
	Metadata MetadataPolicy `json:"metadata"`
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

// ExportTarget is a photo on a device, the empty serial being the internal drive.
type ExportTarget struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
} // @name PhotoExportPhoto

// Folder is a folder on a device an export is written into.
type Folder struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
} // @name PhotoExportFolder

// FileName is the name an export of the photo at relPath in o starts from:
// "<name> (export).<ext>". [ExportTarget] numbers it when it is taken.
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
	Photo   ExportTarget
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
		return RenderPhotoResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	if !params.Access.CanReadPhoto(params.Photo.Serial, params.Photo.RelPath) {
		return RenderPhotoResult{}, errors.Join(ErrRenderNotStarted, ErrPhotoNotFound)
	}
	render, closeSrc, err := openRender(params.Ctx, params.Queries, params.Registry, params.Photo, params.Options)
	if err != nil {
		return RenderPhotoResult{}, errors.Join(ErrRenderNotStarted, err)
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
	Photo   ExportTarget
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

// ExportTarget writes a new file holding the photo rendered as params.Options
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
	Serial  string         `json:"serial"`
	RelPath string         `json:"relPath"`
	Photos  []ExportTarget `json:"photos"`
	Options Options        `json:"options"`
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
	Photos  []ExportTarget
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
		return StartExportResult{}, ErrExportTooManyPhotos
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
// counted and the rest go on; the job then fails with a [ExportPartialError]. A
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
			exportOne := func(photo ExportTarget) (ExportPhotoResult, error) {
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
					carryMarks(ctx, params.Database.Queries, userID, marks.View, photo, ExportTarget{Serial: exported.Serial, RelPath: exported.RelPath})
				}
				report(float64(i+1) / float64(len(job.Photos)))
			}
			if failed > 0 {
				return &ExportPartialError{Failed: failed, Total: len(job.Photos)}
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

// maxNames bounds how many numbered names an export tries before it gives up
// on finding a free one.
const maxNames = 100

// errAbandoned stops a render whose write gave up on it.
var errAbandoned = errors.New("export write abandoned")

// lazyRender is a reader over a render that starts on the first Read, so a
// write refused before it reads costs no render. The render runs in its own
// goroutine and streams through a pipe.
type lazyRender struct {
	render  renderFunc
	pipe    *io.PipeReader
	done    chan struct{}
	result  RenderResult
	err     error
	started bool
}

func (l *lazyRender) Read(p []byte) (int, error) {
	if !l.started {
		l.started = true
		pr, pw := io.Pipe()
		l.pipe, l.done = pr, make(chan struct{})
		go func() {
			defer close(l.done)
			l.result, l.err = l.render(pw)
			pw.CloseWithError(l.err)
		}()
	}
	return l.pipe.Read(p)
}

// wait stops the render if it is still going, waits for it, and returns what
// it rendered and its error. A render the write abandoned is no error of the
// render's.
func (l *lazyRender) wait() (RenderResult, error) {
	if !l.started {
		return RenderResult{}, nil
	}
	l.pipe.CloseWithError(errAbandoned)
	<-l.done
	if errors.Is(l.err, errAbandoned) {
		return l.result, nil
	}
	return l.result, l.err
}
