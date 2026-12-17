package videos

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// Kind is the jobutil kind transcode jobs are stored, registered, and listed
// under. It is the one place the string is spelled.
const Kind = "video-transcode"

// LaneCopy is the one lane transcode jobs run in, and copyLaneLimit how many
// run at once. A remux mostly waits on the disk.
const (
	LaneCopy      = "copy"
	copyLaneLimit = 2
)

// QualityOriginal is the one quality a conversion has: the streams are copied
// as they are. Params.Quality may name it or be empty.
const QualityOriginal = "original"

var (
	// ErrInvalidFormat is returned for a format that is unknown, that cannot
	// hold the source's codecs, or that is the source's own, which would only
	// copy the file.
	ErrInvalidFormat = errors.New("invalid format")
	// ErrInvalidQuality is returned for a quality other than original, such as
	// the small quality a re-encode used to offer.
	ErrInvalidQuality = errors.New("quality must be original: a conversion copies the streams and never re-encodes them")
	// ErrInvalidPath is returned for an empty relPath, the device's root, or a
	// path that escapes it.
	ErrInvalidPath = errors.New("invalid relPath")
	// ErrSourceNotFound is returned when the source is missing, is a folder,
	// or is on a device that is not attached.
	ErrSourceNotFound = errors.New("video not found or not readable")
	// ErrCreatorForbidden fails a job whose creator can no longer read the
	// source or write its folder (#1979).
	ErrCreatorForbidden = errors.New("the account that queued this job can no longer read the video or save files in its folder")
)

// Params is what a transcode job stores. The device's namespace is looked up
// again every time the job runs, so a retry sees whether it is still attached.
type Params struct {
	RelPath string `json:"relPath"`
	Serial  string `json:"serial"`
	Format  Format `json:"format"`
	// Quality is QualityOriginal or empty. It is kept so a request or a queued
	// job from before conversions became remux-only, asking for small, is
	// refused rather than quietly run at full size.
	Quality string `json:"quality,omitempty"`
}

// RemuxFunc does the conversion. It has the signature of videoutil.Remux,
// which is the default; tests pass a fake.
type RemuxFunc func(ctx context.Context, params RemuxParams) error

// EnqueueParams describes a transcode request.
type EnqueueParams struct {
	Queue *jobutil.Queue
	// Registry holds the device files namespaces the source is found in.
	Registry vfs.Registry
	Params   Params
	// UserID is the account queueing the transcode, which the job runs as. 0
	// records none.
	UserID int64
}

// EnqueueResult carries the queued job.
type EnqueueResult struct {
	Job jobutil.Job
}

// Enqueue checks the request and queues the job. It returns ErrInvalidFormat,
// ErrInvalidQuality, or ErrInvalidPath for a bad request, including a format
// that cannot hold the source's codecs, ErrSourceNotFound when the source is
// missing or its device is not attached, and videoutil.ErrNotAVideo when it
// does not probe as a video.
func Enqueue(ctx context.Context, params EnqueueParams) (EnqueueResult, error) {
	src, err := resolveSource(ctx, params.Registry, params.Params)
	if err != nil {
		return EnqueueResult{}, err
	}

	result, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind: Kind,
		Name: jobName(src, params.Params),
		Params: Params{
			RelPath: src.relPath,
			Serial:  params.Params.Serial,
			Format:  params.Params.Format,
			Quality: params.Params.Quality,
		},
		UserID: params.UserID,
	})
	if err != nil {
		return EnqueueResult{}, err
	}
	return EnqueueResult{Job: result.Job}, nil
}

// NewHandlerParams configures NewHandler.
type NewHandlerParams struct {
	// Storage loads a job's creator and finds the device data dir an output
	// is staged in.
	Storage *storageutil.StorageService
	// Registry holds the device files namespaces sources are read from and
	// outputs land in. Without one every job fails with ErrSourceNotFound.
	Registry vfs.Registry
	// Database holds the accounts and access rows a job's creator is checked
	// against. A job with a creator fails without one.
	Database *db.DatabaseSqlc
	// EventBus receives the upload event for a finished output. Nil publishes
	// nothing.
	EventBus *eventbus.Bus
	// Remux does the conversion. Nil means videoutil.Remux.
	Remux RemuxFunc
}

// NewHandler returns the jobutil Handler for Kind, in its one lane. Run reads
// the source through its device's files namespace, writes the output into the
// device data dir's tmp/transcode-jobs, outside the files tree, moves it
// beside the source through the namespace on success without replacing any
// file,
// removes it on failure or cancel, and publishes the same upload event a new
// file does. Run acts as the account that queued the job:
// it needs read on the source and write on its folder when it starts and again
// just before the output lands, fails with ErrCreatorForbidden or
// accessutil.ErrCreatorInactive otherwise, and makes that account the owner of
// the output. Validate refuses a retry whose source no longer exists, and Lane
// probes the source and refuses a format that cannot hold its codecs, at
// enqueue and again at retry.
func NewHandler(params NewHandlerParams) jobutil.Handler {
	remux := params.Remux
	if remux == nil {
		remux = Remux
	}
	h := handler{storage: params.Storage, registry: params.Registry, database: params.Database, bus: params.EventBus, remux: remux}
	return jobutil.Handler{
		Run:      h.run,
		Validate: h.validate,
		Lane:     h.lane,
		Lanes:    map[string]int{LaneCopy: copyLaneLimit},
	}
}

// handler carries what the transcode job kind needs at run time.
type handler struct {
	storage  *storageutil.StorageService
	registry vfs.Registry
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	remux    RemuxFunc
}

// source is a transcode's input: a file in the files namespace of the device
// with serial, at relPath, which the VFS has cleaned.
type source struct {
	fsys    vfs.VFS
	serial  string
	relPath string
}

// processStart is roughly when this process began. A staged file older than
// it was left by a process that is gone; a newer one may belong to a job
// running right now.
var processStart = time.Now()

// stagingDirName is the directory, under a device data dir's tmp area, where
// a remux is written until it finishes. It is deliberately outside the
// files tree, so a partial output never shows up in a listing, and on the same
// device as the output, so moving it into place is a link rather than a copy of
// a file that can be many gigabytes.
const stagingDirName = "transcode-jobs"

// stagingPattern names staged outputs. prepareStaging clears only these.
const stagingPattern = "transcode-*"

// resolveSource checks the format and quality and finds the source with
// findSource.
func resolveSource(ctx context.Context, registry vfs.Registry, p Params) (source, error) {
	if !p.Format.Valid() {
		return source{}, fmt.Errorf("%w: %q is not a video format this device converts to", ErrInvalidFormat, p.Format)
	}
	if p.Quality != "" && p.Quality != QualityOriginal {
		return source{}, ErrInvalidQuality
	}
	if strings.EqualFold(path.Ext(p.RelPath), "."+string(p.Format)) {
		return source{}, fmt.Errorf("%w: the video is already %s", ErrInvalidFormat, p.Format.Label())
	}
	return findSource(ctx, registry, p.Serial, p.RelPath)
}

// findSource finds relPath in the files namespace of the device with that
// serial (#2639). A device that is not attached has no namespace, so its
// videos are ErrSourceNotFound rather than whatever the internal drive holds
// at the same path. An empty path or one escaping the namespace is
// ErrInvalidPath, and one holding no file ErrSourceNotFound.
func findSource(ctx context.Context, registry vfs.Registry, serial, relPath string) (source, error) {
	if relPath == "" {
		return source{}, fmt.Errorf("%w: relPath is required", ErrInvalidPath)
	}
	var fsys vfs.VFS
	if registry != nil {
		fsys, _ = registry.Get(vfs.FilesNamespace(serial))
	}
	if fsys == nil {
		return source{}, fmt.Errorf("%w: no attached device has serial %q", ErrSourceNotFound, serial)
	}
	info, err := fsys.Stat(ctx, relPath)
	switch {
	case errors.Is(err, vfs.ErrPermissionDenied):
		return source{}, ErrInvalidPath
	case err != nil:
		return source{}, fmt.Errorf("%w: %s: %w", ErrSourceNotFound, relPath, err)
	case info.Path == "":
		return source{}, ErrInvalidPath
	case info.IsDir:
		return source{}, fmt.Errorf("%w: %s is a folder", ErrSourceNotFound, relPath)
	}
	return source{fsys: fsys, serial: serial, relPath: info.Path}, nil
}

// open opens the source for reading. A file that has gone is
// ErrSourceNotFound.
func (src source) open(ctx context.Context) (Source, error) {
	video, err := OpenSource(ctx, OpenSourceParams{FS: src.fsys, Path: src.relPath})
	if err != nil {
		return Source{}, fmt.Errorf("%w: %s: %w", ErrSourceNotFound, src.relPath, err)
	}
	return video, nil
}

// jobName is the job's display text: "Convert clip.mov to MKV".
func jobName(src source, p Params) string {
	return "Convert " + path.Base(src.relPath) + " to " + p.Format.Label()
}

func decodeParams(raw json.RawMessage) (Params, error) {
	var p Params
	if err := json.Unmarshal(raw, &p); err != nil {
		return Params{}, fmt.Errorf("decode transcode params: %w", err)
	}
	return p, nil
}

// validate refuses a retry whose source no longer resolves to a file, or
// whose device is no longer attached.
func (h handler) validate(raw json.RawMessage) error {
	p, err := decodeParams(raw)
	if err != nil {
		return err
	}
	_, err = resolveSource(context.Background(), h.registry, p)
	return err
}

// lane puts every job in LaneCopy once the source probes as a video that
// videoutil.Targets offers the format for, which is the list the formats
// endpoint returns and a dry run of Remux agrees with. A source that does not probe is
// videoutil.ErrNotAVideo, with sprocket's reason still in the chain.
func (h handler) lane(ctx context.Context, raw json.RawMessage) (string, error) {
	p, err := decodeParams(raw)
	if err != nil {
		return "", err
	}
	src, err := resolveSource(ctx, h.registry, p)
	if err != nil {
		return "", err
	}
	video, err := src.open(ctx)
	if err != nil {
		return "", err
	}
	defer video.Close()
	targets, err := Targets(video)
	if err != nil {
		return "", fmt.Errorf("%s: %w", p.RelPath, err)
	}
	if !slices.Contains(targets, p.Format) {
		return "", fmt.Errorf("%w: this video's streams can't be copied into %s", ErrInvalidFormat, p.Format.Label())
	}
	return LaneCopy, nil
}

func (h handler) run(ctx context.Context, raw json.RawMessage, report func(float64)) error {
	p, err := decodeParams(raw)
	if err != nil {
		return err
	}
	src, err := resolveSource(ctx, h.registry, p)
	if err != nil {
		return err
	}
	if _, err := checkCreator(ctx, h.database, h.storage, src); err != nil {
		return err
	}

	ext := "." + string(p.Format)
	staged, err := h.remuxToStaging(ctx, src, p.Format, ext, report)
	// Cleans up after a failure or cancel; once the move succeeds the staged
	// name is already gone.
	if staged != "" {
		defer func() { _ = os.Remove(staged) }()
	}
	if err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	// Hours may have passed since the job started, so the creator is checked
	// again before anything lands in the files tree.
	creator, err := checkCreator(ctx, h.database, h.storage, src)
	if err != nil {
		return err
	}
	output, err := moveIntoPlace(ctx, src, staged, ext)
	if err != nil {
		return err
	}

	// The creator owns the output, as they would a file they uploaded (#1904).
	// It has already landed, so a failure is logged rather than failing the
	// job: the creator still reaches it through the write access that let it
	// land.
	if _, err := accessutil.GrantOwnerIfNeeded(accessutil.GrantOwnerIfNeededParams{
		Ctx:          context.WithoutCancel(ctx),
		Database:     h.database,
		Access:       creator,
		DeviceSerial: p.Serial,
		Path:         output,
	}); err != nil {
		slog.Error("access: could not record the owner of a converted video", "path", output, "serial", p.Serial, "err", err)
	}

	// The event a restored or uploaded file publishes, so open file browsers,
	// the file index, and the content indexer all see the new file.
	if h.bus != nil {
		h.bus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         output,
			DeviceSerial: p.Serial,
		})
	}
	return nil
}

// remuxToStaging remuxes the source into a new file in its device's staging
// dir and returns that file's host path, which is set whenever the file was
// created, failure or not, so the caller can remove it.
func (h handler) remuxToStaging(ctx context.Context, src source, format Format, ext string, report func(float64)) (string, error) {
	video, err := src.open(ctx)
	if err != nil {
		return "", err
	}
	defer video.Close()
	staging, err := prepareStaging(stagingDataDir(h.storage, src.serial))
	if err != nil {
		return "", err
	}
	file, err := os.CreateTemp(staging, stagingPattern+ext)
	if err != nil {
		return "", fmt.Errorf("create staging file: %w", err)
	}
	err = h.remux(ctx, RemuxParams{
		Source:     video,
		Output:     file,
		Format:     format,
		OnProgress: report,
	})
	return file.Name(), errors.Join(err, file.Close())
}

// checkCreator loads the access of the account that queued the running job,
// as it stands now, and requires read on src and write on its folder (#1979).
// A job with no creator runs as the system.
func checkCreator(ctx context.Context, database *db.DatabaseSqlc, storage *storageutil.StorageService, src source) (accessutil.Access, error) {
	result, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
		Ctx:      ctx,
		Database: database,
		Storage:  storage,
		UserID:   jobutil.UserID(ctx),
	})
	if err != nil {
		return accessutil.Access{}, err
	}
	creator := result.Access
	if !creator.Check(src.serial, src.relPath, accessutil.Read).Readable ||
		!creator.Check(src.serial, path.Dir(accessutil.Canonical(src.relPath)), accessutil.Write).Allowed {
		return accessutil.Access{}, ErrCreatorForbidden
	}
	return creator, nil
}

// stagingDataDir is the data dir of the device with this serial, which holds
// its tmp area: on the same filesystem as its files, so moving a staged
// output into place is a link rather than a copy. A device the storage
// service cannot report stages under the system data dir; the move then
// copies.
func stagingDataDir(storage *storageutil.StorageService, serial string) string {
	if storage != nil {
		if device, err := storage.FindManagedDeviceBySerial(serial); err == nil && device != nil && device.DataDir != "" {
			return device.DataDir
		}
	}
	return storageutil.GetDataDir()
}

// prepareStaging returns this instance's staging directory under dataDir's
// instance-scoped tmp area (<dataDir>/tmp/<instanceID>/transcode-jobs), emptied
// of outputs an earlier run of this same instance left behind (#2968). Because
// each instance stages under its own instance ID, another instance's live
// transcode output is never touched. Two jobs on this instance can run at the
// same time, so only files older than this process are removed.
func prepareStaging(dataDir string) (string, error) {
	dir := filepath.Join(storageutil.InstanceTmpDir(dataDir), stagingDirName)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", fmt.Errorf("create staging dir: %w", err)
	}
	// Glob fails only on a malformed pattern, and stagingPattern is constant.
	leftovers, _ := filepath.Glob(filepath.Join(dir, stagingPattern))
	for _, leftover := range leftovers {
		if info, err := os.Stat(leftover); err == nil && info.ModTime().Before(processStart) {
			_ = os.Remove(leftover)
		}
	}
	return dir, nil
}

// moveIntoPlace moves the staged output beside the source under the first free
// name, never replacing a file, and returns its path in the namespace. The
// name is chosen now, when the remux is done, and by trying it rather than
// looking first, so it reflects files that appeared while the remux ran.
// MoveFileIn hard-links when it can and otherwise streams a copy through a
// hidden write temp, the same way a finished upload lands.
func moveIntoPlace(ctx context.Context, src source, staged, ext string) (string, error) {
	mover, ok := src.fsys.(vfs.FileMover)
	if !ok {
		return "", errors.New("move transcoded file into place: the namespace cannot take a staged file")
	}
	name := path.Base(src.relPath)
	out, err := PlaceUnderFreeName(PlaceUnderFreeNameParams{
		Dir:  path.Dir(src.relPath),
		Name: strings.TrimSuffix(name, path.Ext(name)) + ext,
		Place: func(p string) error {
			return mover.MoveFileIn(ctx, staged, p, vfs.WriteOptions{IfNoneMatch: "*"})
		},
	})
	if err != nil {
		return "", fmt.Errorf("move transcoded file into place: %w", err)
	}
	return out, nil
}
