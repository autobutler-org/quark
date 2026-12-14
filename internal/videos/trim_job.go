package videos

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TrimKind is the jobutil kind trim jobs are stored, registered, and listed
// under (#3426). A trim copies streams the way a conversion does, so it runs
// in LaneCopy too, with its own limit.
const TrimKind = "video-trim"

// ErrInvalidTrimWindow is returned for a start before zero or an end that is
// not after the start.
var ErrInvalidTrimWindow = errors.New("startMs must be >= 0 and endMs greater than startMs")

// TrimJobParams is what a trim job stores.
type TrimJobParams struct {
	RelPath string `json:"relPath"`
	Serial  string `json:"serial"`
	StartMs int64  `json:"startMs"`
	EndMs   int64  `json:"endMs"`
}

func (p TrimJobParams) start() time.Duration { return time.Duration(p.StartMs) * time.Millisecond }
func (p TrimJobParams) end() time.Duration   { return time.Duration(p.EndMs) * time.Millisecond }

// TrimJobDetail is the job detail a trim saves once its clip has landed, which
// GET /jobs/{id} and the job_completed event carry.
type TrimJobDetail struct {
	// RelPath is the clip's path on the source's device.
	RelPath string `json:"relPath"`
	// ActualStartMs is where the clip is shown from in the source: TrimResult.Start.
	ActualStartMs int64 `json:"actualStartMs"`
}

// EnqueueTrimParams describes a trim request.
type EnqueueTrimParams struct {
	Queue *jobutil.Queue
	// Registry holds the device files namespaces the source is found in.
	Registry vfs.Registry
	Params   TrimJobParams
	// UserID is the account queueing the trim, which the job runs as. 0
	// records none.
	UserID int64
}

// EnqueueTrim checks the request and queues the trim. Besides findSource's
// errors it returns ErrInvalidTrimWindow, and from probing the source
// ErrNotAVideo, ErrStartPastEnd and ErrCannotTrim, so a trim that could not
// run is refused here rather than failing as a job.
func EnqueueTrim(ctx context.Context, params EnqueueTrimParams) (jobutil.Job, error) {
	p := params.Params
	if p.StartMs < 0 || p.EndMs <= p.StartMs {
		return jobutil.Job{}, ErrInvalidTrimWindow
	}
	src, err := findSource(ctx, params.Registry, p.Serial, p.RelPath)
	if err != nil {
		return jobutil.Job{}, err
	}
	p.RelPath = src.relPath
	result, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   TrimKind,
		Name:   "Trim " + path.Base(src.relPath),
		Params: p,
		UserID: params.UserID,
	})
	if err != nil {
		return jobutil.Job{}, err
	}
	return result.Job, nil
}

// NewTrimHandlerParams configures NewTrimHandler.
type NewTrimHandlerParams struct {
	// Storage loads a job's creator.
	Storage *storageutil.StorageService
	// Registry holds the device files namespaces sources are read from and
	// clips land in.
	Registry vfs.Registry
	// Database holds the accounts and access rows a job's creator is checked
	// against, and the job row its detail is saved to.
	Database *db.DatabaseSqlc
	// EventBus receives the upload event for a finished clip. Nil publishes
	// nothing.
	EventBus *eventbus.Bus
}

// NewTrimHandler returns the jobutil Handler for TrimKind. Run acts as the
// account that queued the job, which needs read on the video and write on its
// folder, and writes the clip with TrimFile: under a name nothing had, and
// never under any name until it is whole, so a canceled or failed trim
// leaves nothing behind. It reports the share of the clip written as
// progress, makes the creator the clip's owner, publishes the upload event a
// new file does, and saves a TrimJobDetail. Lane probes the source at enqueue
// and at retry, refusing one that cannot be trimmed.
func NewTrimHandler(params NewTrimHandlerParams) jobutil.Handler {
	h := trimHandler(params)
	return jobutil.Handler{
		Run:      h.run,
		Validate: h.validate,
		Lane:     h.lane,
		Lanes:    map[string]int{LaneCopy: copyLaneLimit},
	}
}

type trimHandler NewTrimHandlerParams

func decodeTrimParams(raw json.RawMessage) (TrimJobParams, error) {
	var p TrimJobParams
	if err := json.Unmarshal(raw, &p); err != nil {
		return TrimJobParams{}, fmt.Errorf("decode trim params: %w", err)
	}
	return p, nil
}

// validate refuses a retry whose source no longer resolves to a file.
func (h trimHandler) validate(raw json.RawMessage) error {
	p, err := decodeTrimParams(raw)
	if err != nil {
		return err
	}
	_, err = findSource(context.Background(), h.Registry, p.Serial, p.RelPath)
	return err
}

// lane puts every trim in LaneCopy once the source probes as a video whose
// start falls before its end and a dry run of Trim gets as far as writing.
func (h trimHandler) lane(ctx context.Context, raw json.RawMessage) (string, error) {
	p, err := decodeTrimParams(raw)
	if err != nil {
		return "", err
	}
	src, err := findSource(ctx, h.Registry, p.Serial, p.RelPath)
	if err != nil {
		return "", err
	}
	video, err := src.open(ctx)
	if err != nil {
		return "", err
	}
	defer video.Close()
	info, err := ProbeSource(ctx, video)
	if err != nil {
		return "", err
	}
	if p.start() >= info.Duration {
		return "", fmt.Errorf("%w: start %d ms, video %d ms", ErrStartPastEnd, p.StartMs, info.Duration.Milliseconds())
	}
	_, err = Trim(ctx, TrimParams{Source: video, Output: dryRunWriter{}, Start: p.start(), End: min(p.end(), info.Duration)})
	if err != nil && !errors.Is(err, errDryRunDone) {
		return "", err
	}
	return LaneCopy, nil
}

func (h trimHandler) run(ctx context.Context, raw json.RawMessage, report func(float64)) error {
	p, err := decodeTrimParams(raw)
	if err != nil {
		return err
	}
	src, err := findSource(ctx, h.Registry, p.Serial, p.RelPath)
	if err != nil {
		return err
	}
	creator, err := checkCreator(ctx, h.Database, h.Storage, src)
	if err != nil {
		return err
	}
	result, err := TrimFile(ctx, TrimFileParams{
		FS:         src.fsys,
		Path:       src.relPath,
		Start:      p.start(),
		End:        p.end(),
		OnProgress: report,
	})
	if err != nil {
		return err
	}

	// The clip has landed, so the rest is logged rather than failing the job.
	settle := context.WithoutCancel(ctx)
	// TrimFile wrote the clip under a name nothing had, so it never takes
	// ownership of a file that was already there.
	accessutil.RecordOwner(settle, h.Database, creator, p.Serial, result.Path)
	if h.EventBus != nil {
		h.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: result.Path, DeviceSerial: p.Serial})
	}
	detail, err := json.Marshal(TrimJobDetail{RelPath: result.Path, ActualStartMs: result.Start.Milliseconds()})
	if err == nil && h.Database != nil {
		err = h.Database.Queries.UpdateJobDetail(settle, db.UpdateJobDetailParams{Detail: string(detail), ID: jobutil.JobID(ctx)})
	}
	if err != nil {
		slog.Error("trim: could not save the clip on its job", "path", result.Path, "serial", p.Serial, "err", err)
	}
	return nil
}
