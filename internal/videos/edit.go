// cspell:ignore tkhd isobmff

package videos

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net/http"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// EditKind is the jobutil kind video edit jobs are stored, registered, and
// listed under (#4210). Video edits stream bytes without decoding or
// re-encoding, so they share LaneCopy with trim and transcode.
const EditKind = "video-edit"

// EditMode chooses whether a video edit saves over the clip (keeping the
// original in .quark-originals for Revert) or writes a new edited copy beside
// it (#4163, #4210).
type EditMode string

const (
	// EditModeReplace applies the edit to the clip itself while preserving the
	// camera original in .quark-originals.
	EditModeReplace EditMode = "replace"
	// EditModeCopy writes a new "<name> (edited).<ext>" copy and leaves the
	// source clip untouched.
	EditModeCopy EditMode = "copy"
)

const (
	videoEditInstructionsVersion = 1
	videoEditInstructionsSuffix  = ".json"
	maxVideoEditJSONBytes        = 1 << 20
	minVideoCropExtent           = 0.05
	maxVideoEditCopyNames        = 100
)

var (
	// ErrInvalidEdit is returned for malformed or out-of-range edit parameters.
	ErrInvalidEdit error = serverutil.NewHttpError(http.StatusBadRequest, "invalid video edit parameters")
	// ErrNoVideoEdit is returned when reverting a clip that has neither a kept
	// original nor saved playback edit instructions.
	ErrNoVideoEdit error = serverutil.NewHttpError(http.StatusConflict, "video has no edits to revert")
)

// VideoCrop is a normalized crop rectangle inside [0, 1] x [0, 1] of the
// displayed video frame.
type VideoCrop struct {
	Left   float64 `json:"left"`
	Top    float64 `json:"top"`
	Right  float64 `json:"right"`
	Bottom float64 `json:"bottom"`
}

// IsIdentity reports whether c leaves the full frame uncropped.
func (c *VideoCrop) IsIdentity() bool {
	return c == nil || (c.Left == 0 && c.Top == 0 && c.Right == 1 && c.Bottom == 1)
}

// Validate checks that c lies within [0, 1] and meets the minimum crop size.
func (c *VideoCrop) Validate() error {
	if c == nil {
		return nil
	}
	for _, v := range []float64{c.Left, c.Top, c.Right, c.Bottom} {
		if math.IsNaN(v) || math.IsInf(v, 0) || v < 0 || v > 1 {
			return fmt.Errorf("%w: crop coordinates must be between 0 and 1", ErrInvalidEdit)
		}
	}
	if c.Right-c.Left < minVideoCropExtent || c.Bottom-c.Top < minVideoCropExtent {
		return fmt.Errorf("%w: crop region is too small", ErrInvalidEdit)
	}
	return nil
}

// VideoColorAdjustments holds basic per-clip color adjustments, each in
// [-1, 1] with 0 meaning unchanged (#3498, #4210).
type VideoColorAdjustments struct {
	Exposure   float64 `json:"exposure,omitempty"`
	Contrast   float64 `json:"contrast,omitempty"`
	Saturation float64 `json:"saturation,omitempty"`
	Warmth     float64 `json:"warmth,omitempty"`
}

// IsIdentity reports whether every color slider is at 0.
func (c *VideoColorAdjustments) IsIdentity() bool {
	return c == nil || (c.Exposure == 0 && c.Contrast == 0 && c.Saturation == 0 && c.Warmth == 0)
}

// Validate checks that every color slider is finite and within [-1, 1].
func (c *VideoColorAdjustments) Validate() error {
	if c == nil {
		return nil
	}
	for _, v := range []float64{c.Exposure, c.Contrast, c.Saturation, c.Warmth} {
		if math.IsNaN(v) || math.IsInf(v, 0) || v < -1 || v > 1 {
			return fmt.Errorf("%w: color adjustments must be between -1 and 1", ErrInvalidEdit)
		}
	}
	return nil
}

// VideoPlaybackEdits are the non-destructive edit instructions stored beside a
// video clip and applied by Quark clients at playback time.
type VideoPlaybackEdits struct {
	// Rotation is clockwise quarter-turn degrees (0, 90, 180, 270) applied at
	// playback only for containers that do not carry a patchable ISOBMFF tkhd
	// display matrix (such as MKV or WebM). Always 0 when rotation is baked
	// into the video file itself.
	Rotation       int                    `json:"rotation,omitempty"`
	FlipHorizontal bool                   `json:"flipHorizontal,omitempty"`
	FlipVertical   bool                   `json:"flipVertical,omitempty"`
	Crop           *VideoCrop             `json:"crop,omitempty"`
	Color          *VideoColorAdjustments `json:"color,omitempty"`
}

// Normalize strips identity crop and color structs to nil.
func (e VideoPlaybackEdits) Normalize() VideoPlaybackEdits {
	if e.Crop.IsIdentity() {
		e.Crop = nil
	}
	if e.Color.IsIdentity() {
		e.Color = nil
	}
	return e
}

// IsIdentity reports whether e leaves the clip completely unchanged.
func (e VideoPlaybackEdits) IsIdentity() bool {
	return e.Rotation == 0 && !e.FlipHorizontal && !e.FlipVertical && e.Crop.IsIdentity() && e.Color.IsIdentity()
}

// Validate checks every field of e.
func (e VideoPlaybackEdits) Validate() error {
	if !validQuarterTurn(e.Rotation) {
		return fmt.Errorf("%w: playback rotation must be 0, 90, 180, or 270", ErrInvalidEdit)
	}
	if err := e.Crop.Validate(); err != nil {
		return err
	}
	return e.Color.Validate()
}

// storedVideoEdits is the JSON schema written to .quark-originals/<name>.json.
type storedVideoEdits struct {
	Version int                `json:"version"`
	Video   storedVideoStamp   `json:"video"`
	Edits   VideoPlaybackEdits `json:"edits"`
}

type storedVideoStamp struct {
	Size    int64     `json:"size"`
	ModTime time.Time `json:"modTime"`
}

// VideoEditStateJSON is returned by GET /videos/edit.
type VideoEditStateJSON struct {
	// HasOriginal is true when the untouched source file is kept in
	// .quark-originals/<name> after a rotation save.
	HasOriginal bool `json:"hasOriginal"`
	// HasEdits is true when either HasOriginal is true or non-identity
	// playback instructions are saved beside the clip.
	HasEdits bool `json:"hasEdits"`
	// CanBakeRotation is true for ISOBMFF containers (MP4/MOV/M4V/3GP/3G2)
	// whose video track tkhd display matrix can be updated losslessly without
	// re-encoding.
	CanBakeRotation bool `json:"canBakeRotation"`
	// Rotation is the video file's current baked display rotation in
	// counterclockwise degrees (matching GET /videos/metadata).
	Rotation int `json:"rotation"`
	// Edits are the saved playback instructions (crop, flip, color, and
	// playback-only rotation for non-ISOBMFF containers).
	Edits VideoPlaybackEdits `json:"edits"`
}

// EditStore serializes video edit mutations (kept originals and playback
// instruction sidecars) per file path. It stores files in the shared
// .quark-originals hidden directory so backup, hide rules, move-follow, and
// trash-sweep work identically to photo edits.
type EditStore struct {
	sidecar *sidecarutil.Manager
}

// NewEditStore returns a new video EditStore.
func NewEditStore() *EditStore {
	return &EditStore{
		sidecar: sidecarutil.NewManager(sidecarutil.ManagerConfig{
			DirName:       storageutil.OriginalsDirName,
			Subscriber:    "video-edits",
			LogPrefix:     "video edits",
			SidecarIsFile: true,
			Companions:    []string{videoEditInstructionsSuffix},
		}),
	}
}

// OriginalPath returns where a rotated video's untouched original is stored.
func OriginalPath(p string) string {
	return sidecarutil.SidecarPath(storageutil.OriginalsDirName, p)
}

// EditInstructionsPath returns where a video's playback instructions JSON is stored.
func EditInstructionsPath(p string) string {
	return OriginalPath(p) + videoEditInstructionsSuffix
}

func cleanVideoEditPath(p string) (string, error) {
	return sidecarutil.CleanPath(p, ErrInvalidPath)
}

func readVideoEdits(ctx context.Context, fsys vfs.VFS, cleanRel string) (VideoPlaybackEdits, bool, error) {
	info, err := fsys.Stat(ctx, cleanRel)
	if err != nil {
		return VideoPlaybackEdits{}, false, err
	}
	f, err := fsys.Open(ctx, EditInstructionsPath(cleanRel))
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return VideoPlaybackEdits{}, false, nil
	}
	if err != nil {
		return VideoPlaybackEdits{}, false, err
	}
	var kept storedVideoEdits
	err = json.NewDecoder(io.LimitReader(f, maxVideoEditJSONBytes)).Decode(&kept)
	_ = f.Close()
	if err != nil {
		slog.Warn("video edits: unreadable playback instructions", "path", EditInstructionsPath(cleanRel), "err", err)
		return VideoPlaybackEdits{}, false, nil
	}
	if kept.Version != videoEditInstructionsVersion {
		return VideoPlaybackEdits{}, false, nil
	}
	if info.Size != kept.Video.Size || !info.ModTime.Equal(kept.Video.ModTime) {
		return VideoPlaybackEdits{}, false, nil
	}
	edits := kept.Edits.Normalize()
	if edits.Validate() != nil || edits.IsIdentity() {
		return VideoPlaybackEdits{}, false, nil
	}
	return edits, true, nil
}

func writeVideoEdits(ctx context.Context, fsys vfs.VFS, cleanRel string, edits VideoPlaybackEdits) error {
	edits = edits.Normalize()
	instPath := EditInstructionsPath(cleanRel)
	if edits.IsIdentity() {
		if err := fsys.Delete(ctx, instPath, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return err
		}
		sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(instPath))
		return nil
	}
	info, err := fsys.Stat(ctx, cleanRel)
	if err != nil {
		return err
	}
	if err := fsys.MkdirAll(ctx, path.Dir(instPath)); err != nil {
		return err
	}
	body, err := json.Marshal(storedVideoEdits{
		Version: videoEditInstructionsVersion,
		Video:   storedVideoStamp{Size: info.Size, ModTime: info.ModTime},
		Edits:   edits,
	})
	if err != nil {
		return err
	}
	return fsys.Write(ctx, instPath, bytes.NewReader(body), vfs.WriteOptions{})
}

func hasKeptOriginal(ctx context.Context, fsys vfs.VFS, cleanRel string) (bool, error) {
	info, err := fsys.Stat(ctx, OriginalPath(cleanRel))
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return !info.IsDir, nil
}

// State reads the current edit state of the video at relPath on fsys.
func (s *EditStore) State(ctx context.Context, fsys vfs.VFS, relPath string) (VideoEditStateJSON, error) {
	cleanRel, err := cleanVideoEditPath(relPath)
	if err != nil {
		return VideoEditStateJSON{}, err
	}
	src, err := OpenSource(ctx, OpenSourceParams{FS: fsys, Path: cleanRel})
	if err != nil {
		return VideoEditStateJSON{}, err
	}
	defer src.Close()
	info, err := ProbeSource(ctx, src)
	if err != nil {
		return VideoEditStateJSON{}, err
	}
	canBake := CanBakeRotation(src)

	unlock := s.sidecar.Lock(cleanRel)
	defer unlock()

	hasOrig, err := hasKeptOriginal(ctx, fsys, cleanRel)
	if err != nil {
		return VideoEditStateJSON{}, err
	}
	edits, hasInst, err := readVideoEdits(ctx, fsys, cleanRel)
	if err != nil {
		return VideoEditStateJSON{}, err
	}
	return VideoEditStateJSON{
		HasOriginal:     hasOrig,
		HasEdits:        hasOrig || hasInst,
		CanBakeRotation: canBake,
		Rotation:        info.Rotation,
		Edits:           edits,
	}, nil
}

// RevertParams configures EditStore.Revert.
type RevertParams struct {
	Ctx    context.Context
	FS     vfs.VFS
	Bus    *eventbus.Bus
	Serial string
	Path   string
}

// RevertResult reports what Revert restored.
type RevertResult struct {
	// RevertedFile is true when the kept original video bytes were written
	// back over the clip (so players should reload the media stream).
	RevertedFile bool `json:"revertedFile"`
}

// Revert restores a video's kept original (if rotated) byte-for-byte and clears
// any saved playback instructions. Returns ErrNoVideoEdit if the video has
// neither.
func (s *EditStore) Revert(params RevertParams) (RevertResult, error) {
	cleanRel, err := cleanVideoEditPath(params.Path)
	if err != nil {
		return RevertResult{}, err
	}
	ctx, fsys := params.Ctx, params.FS
	info, err := fsys.Stat(ctx, cleanRel)
	if err != nil {
		return RevertResult{}, err
	}
	if info.IsDir {
		return RevertResult{}, vfs.ErrIsDirectory
	}

	unlock := s.sidecar.Lock(cleanRel)
	defer unlock()

	origPath := OriginalPath(cleanRel)
	instPath := EditInstructionsPath(cleanRel)
	hasOrig, err := hasKeptOriginal(ctx, fsys, cleanRel)
	if err != nil {
		return RevertResult{}, err
	}
	hasInst := sidecarutil.Exists(ctx, fsys, instPath)
	if !hasOrig && !hasInst {
		return RevertResult{}, ErrNoVideoEdit
	}

	var revertedFile bool
	if hasOrig {
		src, err := fsys.Open(ctx, origPath)
		if err != nil {
			return RevertResult{}, err
		}
		writeErr := fsys.Write(ctx, cleanRel, src, vfs.WriteOptions{})
		_ = src.Close()
		if writeErr != nil {
			return RevertResult{}, writeErr
		}
		revertedFile = true
		if err := fsys.Delete(ctx, origPath, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			slog.Warn("video edits: could not remove reverted original", "path", origPath, "err", err)
		}
	}
	if err := fsys.Delete(ctx, instPath, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
		slog.Warn("video edits: could not remove reverted instructions", "path", instPath, "err", err)
	}
	sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(origPath))

	if params.Bus != nil {
		params.Bus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         cleanRel,
			DeviceSerial: params.Serial,
		})
	}
	return RevertResult{RevertedFile: revertedFile}, nil
}

// EditJobParams is what a video-edit job stores on the job queue.
type EditJobParams struct {
	RelPath     string             `json:"relPath"`
	Serial      string             `json:"serial,omitempty"`
	Mode        EditMode           `json:"mode"`
	DestDir     string             `json:"destDir,omitempty"`
	RotateDelta int                `json:"rotateDelta,omitempty"`
	Edits       VideoPlaybackEdits `json:"edits,omitempty"`
}

// EditJobDetail is saved on the completed video-edit job so clients know where
// the output landed and whether the underlying video file bytes changed.
type EditJobDetail struct {
	RelPath       string   `json:"relPath"`
	Mode          EditMode `json:"mode"`
	BakedRotation bool     `json:"bakedRotation,omitempty"`
}

func (p EditJobParams) validate() (EditJobParams, error) {
	if p.Mode == "" {
		p.Mode = EditModeReplace
	}
	if p.Mode != EditModeReplace && p.Mode != EditModeCopy {
		return EditJobParams{}, fmt.Errorf("%w: mode must be replace or copy", ErrInvalidEdit)
	}
	if !validQuarterTurn(p.RotateDelta) {
		return EditJobParams{}, fmt.Errorf("%w: rotateDelta must be 0, 90, 180, or 270", ErrInvalidEdit)
	}
	p.Edits = p.Edits.Normalize()
	if err := p.Edits.Validate(); err != nil {
		return EditJobParams{}, err
	}
	cleanRel, err := cleanVideoEditPath(p.RelPath)
	if err != nil {
		return EditJobParams{}, err
	}
	p.RelPath = cleanRel
	if p.DestDir != "" {
		dir := sidecarutil.CleanDir(p.DestDir)
		if dir != "" {
			cleanDir, err := cleanVideoEditPath(dir)
			if err != nil {
				return EditJobParams{}, err
			}
			dir = cleanDir
		}
		p.DestDir = dir
	}
	return p, nil
}

// EnqueueEditParams configures EnqueueEdit.
type EnqueueEditParams struct {
	Queue    *jobutil.Queue
	Registry vfs.Registry
	Params   EditJobParams
	UserID   int64
}

// EnqueueEdit validates params, checks the source exists, and queues a
// video-edit job on Queue.
func EnqueueEdit(ctx context.Context, params EnqueueEditParams) (jobutil.Job, error) {
	p, err := params.Params.validate()
	if err != nil {
		return jobutil.Job{}, err
	}
	src, err := findSource(ctx, params.Registry, p.Serial, p.RelPath)
	if err != nil {
		return jobutil.Job{}, err
	}
	p.RelPath = src.relPath
	name := "Edit " + path.Base(src.relPath)
	if p.Mode == EditModeCopy {
		name = "Save edited copy of " + path.Base(src.relPath)
	}
	result, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   EditKind,
		Name:   name,
		Params: p,
		UserID: params.UserID,
	})
	if err != nil {
		return jobutil.Job{}, err
	}
	return result.Job, nil
}

// NewEditHandlerParams configures NewEditHandler.
type NewEditHandlerParams struct {
	Storage  *storageutil.StorageService
	Registry vfs.Registry
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Edits    *EditStore
}

// NewEditHandler returns the jobutil Handler for EditKind.
func NewEditHandler(params NewEditHandlerParams) jobutil.Handler {
	if params.Edits == nil {
		params.Edits = NewEditStore()
	}
	h := editHandler(params)
	return jobutil.Handler{
		Run:      h.run,
		Validate: h.validate,
		Lane:     h.lane,
		Lanes:    map[string]int{LaneCopy: copyLaneLimit},
	}
}

type editHandler NewEditHandlerParams

func decodeEditParams(raw json.RawMessage) (EditJobParams, error) {
	var p EditJobParams
	if err := json.Unmarshal(raw, &p); err != nil {
		return EditJobParams{}, fmt.Errorf("decode video edit params: %w", err)
	}
	return p.validate()
}

func (h editHandler) validate(raw json.RawMessage) error {
	p, err := decodeEditParams(raw)
	if err != nil {
		return err
	}
	_, err = findSource(context.Background(), h.Registry, p.Serial, p.RelPath)
	return err
}

func (h editHandler) lane(ctx context.Context, raw json.RawMessage) (string, error) {
	p, err := decodeEditParams(raw)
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
	if _, err := ProbeSource(ctx, video); err != nil {
		return "", err
	}
	// Reject a no-op edit before queuing a job.
	if p.RotateDelta == 0 && p.Edits.IsIdentity() {
		if p.Mode == EditModeCopy {
			return "", fmt.Errorf("%w: no edits specified", ErrInvalidEdit)
		}
		_, hasInst, err := readVideoEdits(ctx, src.fsys, src.relPath)
		if err != nil {
			return "", err
		}
		if !hasInst {
			return "", fmt.Errorf("%w: no edits specified", ErrInvalidEdit)
		}
	}
	return LaneCopy, nil
}

func (h editHandler) checkEditCreator(ctx context.Context, src source, mode EditMode, destDir string) (accessutil.Access, error) {
	result, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
		Ctx:      ctx,
		Database: h.Database,
		Storage:  h.Storage,
		UserID:   jobutil.UserID(ctx),
	})
	if err != nil {
		return accessutil.Access{}, err
	}
	creator := result.Access
	if !creator.Check(src.serial, src.relPath, accessutil.Read).Readable {
		return accessutil.Access{}, ErrCreatorForbidden
	}
	writeTarget := src.relPath
	if mode == EditModeCopy {
		if destDir != "" {
			writeTarget = destDir
		} else {
			writeTarget = path.Dir(accessutil.Canonical(src.relPath))
		}
	}
	if !creator.Check(src.serial, writeTarget, accessutil.Write).Allowed {
		return accessutil.Access{}, ErrCreatorForbidden
	}
	return creator, nil
}

func (h editHandler) run(ctx context.Context, raw json.RawMessage, report func(float64)) error {
	p, err := decodeEditParams(raw)
	if err != nil {
		return err
	}
	src, err := findSource(ctx, h.Registry, p.Serial, p.RelPath)
	if err != nil {
		return err
	}
	creator, err := h.checkEditCreator(ctx, src, p.Mode, p.DestDir)
	if err != nil {
		return err
	}

	var detail EditJobDetail
	if p.Mode == EditModeCopy {
		detail, err = h.applyCopy(ctx, src, p, creator, report)
	} else {
		detail, err = h.applyReplace(ctx, src, p, report)
	}
	if err != nil {
		return err
	}

	settle := context.WithoutCancel(ctx)
	if h.EventBus != nil {
		h.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         detail.RelPath,
			DeviceSerial: p.Serial,
		})
	}
	encoded, err := json.Marshal(detail)
	if err == nil && h.Database != nil {
		err = h.Database.Queries.UpdateJobDetail(settle, db.UpdateJobDetailParams{
			Detail: string(encoded),
			ID:     jobutil.JobID(ctx),
		})
	}
	if err != nil {
		slog.Error("video edit: could not save detail on job", "path", detail.RelPath, "serial", p.Serial, "err", err)
	}
	return nil
}

func (h editHandler) applyReplace(ctx context.Context, src source, p EditJobParams, report func(float64)) (EditJobDetail, error) {
	unlock := h.Edits.sidecar.Lock(src.relPath)
	defer unlock()

	video, err := src.open(ctx)
	if err != nil {
		return EditJobDetail{}, err
	}
	canBake := CanBakeRotation(video)
	existing, _, err := readVideoEdits(ctx, src.fsys, src.relPath)
	if err != nil {
		_ = video.Close()
		return EditJobDetail{}, err
	}

	nextEdits := p.Edits
	bakedRotation := false
	if p.RotateDelta != 0 && canBake {
		// Preserve the untouched camera original before first modification.
		origPath := OriginalPath(src.relPath)
		if err := src.fsys.MkdirAll(ctx, path.Dir(origPath)); err != nil {
			_ = video.Close()
			return EditJobDetail{}, err
		}
		copyErr := src.fsys.Copy(ctx, src.relPath, origPath, vfs.CopyOptions{IfNoneMatch: "*"})
		keptThisSave := copyErr == nil
		if copyErr != nil && !errors.Is(copyErr, vfs.ErrConflict) {
			_ = video.Close()
			sidecarutil.RemoveIfEmpty(ctx, src.fsys, path.Dir(origPath))
			return EditJobDetail{}, copyErr
		}
		// Stream-copy with the 36-byte tkhd matrix patched atomically over the clip.
		writeErr := streamVideoToVFS(ctx, src.fsys, src.relPath, vfs.WriteOptions{}, func(w io.Writer) error {
			return RotateStream(ctx, video, w, p.RotateDelta, report)
		})
		_ = video.Close()
		if writeErr != nil {
			if keptThisSave {
				_ = src.fsys.Delete(context.WithoutCancel(ctx), origPath, vfs.DeleteOptions{})
				sidecarutil.RemoveIfEmpty(context.WithoutCancel(ctx), src.fsys, path.Dir(origPath))
			}
			return EditJobDetail{}, writeErr
		}
		bakedRotation = true
		nextEdits.Rotation = 0
	} else {
		_ = video.Close()
		if p.RotateDelta != 0 {
			nextEdits.Rotation = (existing.Rotation + p.RotateDelta) % 360
		} else if canBake {
			nextEdits.Rotation = 0
		}
		if report != nil {
			report(1)
		}
	}

	if err := writeVideoEdits(ctx, src.fsys, src.relPath, nextEdits); err != nil {
		return EditJobDetail{}, err
	}
	return EditJobDetail{
		RelPath:       src.relPath,
		Mode:          EditModeReplace,
		BakedRotation: bakedRotation,
	}, nil
}

func (h editHandler) applyCopy(ctx context.Context, src source, p EditJobParams, creator accessutil.Access, report func(float64)) (EditJobDetail, error) {
	video, err := src.open(ctx)
	if err != nil {
		return EditJobDetail{}, err
	}
	defer video.Close()

	canBake := CanBakeRotation(video)
	existing, _, err := readVideoEdits(ctx, src.fsys, src.relPath)
	if err != nil {
		return EditJobDetail{}, err
	}

	dir := path.Dir(src.relPath)
	if dir == "." {
		dir = ""
	}
	if p.DestDir != "" {
		dir = p.DestDir
	}

	base := path.Base(src.relPath)
	ext := path.Ext(base)
	stem := strings.TrimSuffix(base, ext) + " (edited)"

	bake := p.RotateDelta != 0 && canBake
	var dest string
	for i := range maxVideoEditCopyNames {
		name := stem + ext
		if i > 0 {
			name = fmt.Sprintf("%s (%d)%s", stem, i, ext)
		}
		candidate := path.Join(dir, name)
		err := streamVideoToVFS(ctx, src.fsys, candidate, vfs.WriteOptions{IfNoneMatch: "*"}, func(w io.Writer) error {
			if bake {
				return RotateStream(ctx, video, w, p.RotateDelta, report)
			}
			return CopyStream(ctx, video, w, report)
		})
		if errors.Is(err, vfs.ErrConflict) {
			continue
		}
		if err != nil {
			return EditJobDetail{}, err
		}
		dest = candidate
		break
	}
	if dest == "" {
		return EditJobDetail{}, ErrNoFreeName
	}

	nextEdits := p.Edits
	if bake {
		nextEdits.Rotation = 0
	} else if p.RotateDelta != 0 {
		nextEdits.Rotation = (existing.Rotation + p.RotateDelta) % 360
	} else if canBake {
		nextEdits.Rotation = 0
	}

	settle := context.WithoutCancel(ctx)
	accessutil.RecordOwner(settle, h.Database, creator, p.Serial, dest)
	if !nextEdits.IsIdentity() {
		if err := writeVideoEdits(settle, src.fsys, dest, nextEdits); err != nil {
			slog.Warn("video edit: could not write playback instructions for copy", "path", dest, "err", err)
		}
	}
	return EditJobDetail{
		RelPath:       dest,
		Mode:          EditModeCopy,
		BakedRotation: bake,
	}, nil
}

// streamVideoToVFS pipes produce into fsys.Write so no video bytes are ever
// buffered in memory and a failed or canceled stream never lands under dst.
func streamVideoToVFS(ctx context.Context, fsys vfs.VFS, dst string, opts vfs.WriteOptions, produce func(io.Writer) error) error {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	go func() {
		err := produce(pw)
		_ = pw.CloseWithError(err)
		done <- err
	}()
	writeErr := fsys.Write(ctx, dst, pr, opts)
	_ = pr.CloseWithError(cmp.Or(writeErr, io.ErrClosedPipe))
	prodErr := <-done
	switch {
	case errors.Is(writeErr, vfs.ErrConflict):
		return writeErr
	case prodErr != nil:
		return prodErr
	default:
		return writeErr
	}
}
