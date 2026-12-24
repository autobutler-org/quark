package photos

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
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
	"strings"
	"sync"
	"unicode/utf8"
)

// presetsPath is the account's presets file: users/<username>/.quark-photo-presets.json.
func presetsPath(username string) string {
	return path.Join(authutil.HomeRelPath(username), storageutil.PhotoPresetsFileName)
}

// readPresets reads an account's presets. No file is no presets.
func readPresets(ctx context.Context, files vfs.VFS, username string) ([]Preset, error) {
	f, err := files.Open(ctx, presetsPath(username))
	if errors.Is(err, vfs.ErrNotFound) {
		return []Preset{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("open presets: %w", err)
	}
	defer func() { _ = f.Close() }()
	// The file is ours and small, but it sits in a folder its account can
	// write to, so it is read through a limit all the same.
	limited := io.LimitReader(f, maxFileBytes+1)
	var file presetsFile
	dec := json.NewDecoder(limited)
	if err := dec.Decode(&file); err != nil {
		return nil, fmt.Errorf("read presets: %w", err)
	}
	if file.Presets == nil {
		file.Presets = []Preset{}
	}
	return file.Presets, nil
}

// update reads an account's presets, lets change rewrite them, and writes
// them back, all under the store's lock. An error from change writes
// nothing.
func (s *PresetStore) update(ctx context.Context, files vfs.VFS, username string, change func([]Preset) ([]Preset, error)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := checkHome(ctx, files, username); err != nil {
		return err
	}
	presets, err := readPresets(ctx, files, username)
	if err != nil {
		return err
	}
	presets, err = change(presets)
	if err != nil {
		return err
	}
	body, err := json.Marshal(presetsFile{Version: fileVersion, Presets: presets})
	if err != nil {
		return err
	}
	if err := files.Write(ctx, presetsPath(username), bytes.NewReader(body), vfs.WriteOptions{
		ContentType: "application/json", ExpectedSize: int64(len(body)),
	}); err != nil {
		return fmt.Errorf("write presets: %w", err)
	}
	return nil
}

// checkHome is ErrNoHome when the account's home folder is missing, so there
// is nowhere to keep a file of its own.
func checkHome(ctx context.Context, files vfs.VFS, username string) error {
	home, err := files.Stat(ctx, authutil.HomeRelPath(username))
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && !home.IsDir) {
		return ErrNoHome
	}
	if err != nil {
		return fmt.Errorf("stat home: %w", err)
	}
	return nil
}

// cleanName trims a preset name and checks its length.
func cleanName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > MaxNameRunes {
		return "", ErrPresetInvalidName
	}
	return name, nil
}

// nameTaken reports whether a preset other than the one with id except is
// called name, without regard to case.
func nameTaken(presets []Preset, name, except string) bool {
	for _, p := range presets {
		if p.ID != except && strings.EqualFold(p.Name, name) {
			return true
		}
	}
	return false
}

// indexOf is the index of the preset with id, or -1.
func indexOf(presets []Preset, id string) int {
	for i, p := range presets {
		if p.ID == id {
			return i
		}
	}
	return -1
}

// newID is a random preset id.
func newID() (string, error) {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

// jobName is how an apply job reads in the jobs list.
func jobName(job ApplyJobParams) string {
	photos := fmt.Sprintf("%d photos", len(job.Photos))
	if len(job.Photos) == 1 {
		photos = "1 photo"
	}
	if job.PresetName == "" {
		return "Edit " + photos
	}
	return fmt.Sprintf("Apply %q to %s", job.PresetName, photos)
}

// decodeJob reads an apply job's params.
func decodeJob(raw json.RawMessage) (ApplyJobParams, error) {
	var job ApplyJobParams
	if err := json.Unmarshal(raw, &job); err != nil {
		return job, fmt.Errorf("decode apply params: %w", err)
	}
	return job, nil
}

// publicApplyJobParams is the client-facing view of ApplyJobParams. It omits
// photo paths so private or later-revoked paths never appear on GET /jobs or
// job_* events.
type publicApplyJobParams struct {
	PresetName  string      `json:"presetName"`
	PhotoCount  int         `json:"photoCount"`
	Adjustments Adjustments `json:"adjustments"`
	AsCopies    bool        `json:"asCopies"`
}

// redactJobParams strips photo paths from stored ApplyJobParams before a job
// is returned by the queue or published as an event.
func redactJobParams(raw json.RawMessage) json.RawMessage {
	job, err := decodeJob(raw)
	if err != nil {
		return json.RawMessage("{}")
	}
	redacted, err := json.Marshal(publicApplyJobParams{
		PresetName:  job.PresetName,
		PhotoCount:  len(job.Photos),
		Adjustments: job.Adjustments,
		AsCopies:    job.AsCopies,
	})
	if err != nil {
		return json.RawMessage("{}")
	}
	return redacted
}

// loadView reads the account's marks, with the private collection open: the
// job only reads them to carry them to copies.
func loadView(ctx context.Context, database *db.DatabaseSqlc, userID int64) (visibilityutil.View, error) {
	if database == nil {
		return visibilityutil.View{}, nil
	}
	loaded, err := visibilityutil.Load(visibilityutil.LoadParams{
		Ctx: ctx, Queries: database.Queries, UserID: userID, Unlocked: true,
	})
	return loaded.View, err
}

// applyOne edits one photo and reports whether the edit went to a copy. A
// save over a photo in a format the Quark cannot write falls back to a copy,
// which is the only way the editor offers to keep an edit of one.
func applyOne(params ApplyParams, photo ApplyPhoto) (asCopy bool, err error) {
	ctx := params.Ctx
	relPath := accessutil.Canonical(photo.RelPath)
	check := params.Access.Check(photo.Serial, relPath, accessutil.Read)
	if !check.Readable {
		return false, ErrPresetNotFound
	}
	canWrite := func(p string) bool { return params.Access.Check(photo.Serial, p, accessutil.Write).Allowed }
	asCopy = params.Job.AsCopies
	if !asCopy && !canWrite(relPath) {
		return false, ErrReadOnly
	}
	if asCopy && !canWrite(path.Dir(relPath)) {
		return true, ErrReadOnly
	}
	fsys, err := vfs.FilesFS(params.Registry, photo.Serial)
	if err != nil {
		return asCopy, err
	}
	if sem := params.IOSemaphore; sem != nil {
		if !sem.AcquireDefault(ctx) {
			return asCopy, fmt.Errorf("no decode slot for %s", relPath)
		}
		defer sem.Release()
	}
	var queries db.Querier
	if params.Database != nil {
		queries = params.Database.Queries
	}
	save := func(toCopy bool) (SaveAdjustResult, error) {
		return SaveAdjust(SaveAdjustParams{
			Ctx: ctx, FS: fsys, Bus: params.EventBus, Queries: queries, Serial: photo.Serial, Store: params.Edits,
			Path: relPath, AsCopy: toCopy, Adjustments: params.Job.Adjustments,
		})
	}
	saved, err := save(asCopy)
	if !asCopy && errors.Is(err, ErrFormatMismatch) && canWrite(path.Dir(relPath)) {
		asCopy = true
		saved, err = save(true)
	}
	if err != nil || !asCopy {
		return asCopy, err
	}
	recordCopy(params, photo.Serial, relPath, accessutil.Canonical(saved.Path))
	return true, nil
}

// recordCopy makes the account the owner of a copy and gives it the
// account's marks on the photo it came from. A failure is logged: the copy
// is made, and the account can still mark it.
func recordCopy(params ApplyParams, serial, from, to string) {
	if params.Database == nil {
		return
	}
	accessutil.RecordOwner(params.Ctx, params.Database, params.Access, serial, to)
	if _, err := visibilityutil.CarryMarks(visibilityutil.CarryMarksParams{
		Ctx: params.Ctx, Queries: params.Database.Queries, UserID: params.UserID,
		View: params.View, Serial: serial, From: from, To: to,
	}); err != nil {
		slog.Error("photo presets: could not carry a mark to a copy", "path", to, "err", err)
	}
}

// MaxPresets caps how many presets one account keeps.
const MaxPresets = 200

// MaxNameRunes caps a preset's name.
const MaxNameRunes = 64

// MaxApplyPhotos caps how many photos one apply job edits.
const MaxApplyPhotos = 5000

// ApplyKind is the job kind that applies a preset to many photos.
const ApplyKind = "photo_apply_preset"

var (
	// ErrPresetInvalidName is a preset name that is empty or longer than
	// MaxNameRunes once trimmed.
	ErrPresetInvalidName error = serverutil.NewHttpError(http.StatusBadRequest, "a preset needs a name of 1 to 64 characters")
	// ErrNameTaken is a name another of the account's presets has, compared
	// without regard to case.
	ErrNameTaken error = serverutil.NewHttpError(http.StatusConflict, "another preset has this name")
	// ErrPresetNotFound is a preset id the account does not have.
	ErrPresetNotFound error = serverutil.NewHttpError(http.StatusNotFound, "preset not found")
	// ErrTooMany is a new preset past MaxPresets.
	ErrTooMany error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "too many presets")
	// ErrNoHome is an account whose home folder is missing, so there is
	// nowhere to keep its presets or its signature.
	ErrNoHome = errors.New("the account has no home folder")
	// ErrReadOnly is a photo the account may see but no longer change, or
	// whose folder it may not write a copy into.
	ErrReadOnly = errors.New("you do not have permission to change this photo")
	// ErrNoPhotos is an apply with no photos or more than MaxApplyPhotos.
	ErrNoPhotos error = serverutil.NewHttpError(http.StatusBadRequest, "choose from 1 to 5000 photos")
	// ErrRetryNotSupported is returned when retrying an apply job, which edits
	// photos in place or writes copies and cannot safely re-run over photos
	// that were already edited or locked in Private since it was queued.
	ErrRetryNotSupported = errors.New("apply preset jobs cannot be retried")
)

// Preset is one saved set of adjustments.
type Preset struct {
	// ID names the preset in the API. It never changes.
	ID string `json:"id"`
	// Name is what the person called it.
	Name string `json:"name"`
	// Adjustments are the slider values it applies.
	Adjustments Adjustments `json:"adjustments"`
}

// PresetStore reads and writes presets files, one change at a time, so two
// clients saving at once do not drop each other's preset.
type PresetStore struct {
	mu sync.Mutex
}

// NewPresetStore returns a PresetStore.
func NewPresetStore() *PresetStore {
	return &PresetStore{}
}

// ListParams names the account whose presets to read.
type ListParams struct {
	Ctx context.Context
	// Files is the internal drive, where homes are.
	Files    vfs.VFS
	Username string
}

// ListResult is an account's presets, oldest first.
type ListResult struct {
	Presets []Preset
}

// List reads an account's presets. An account that never saved one has
// none.
func (s *PresetStore) List(params ListParams) (ListResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	presets, err := readPresets(params.Ctx, params.Files, params.Username)
	return ListResult{Presets: presets}, err
}

// CreateParams saves a new preset.
type CreateParams struct {
	Ctx         context.Context
	Files       vfs.VFS
	Username    string
	Name        string
	Adjustments Adjustments
}

// CreateResult is the preset as saved.
type CreateResult struct {
	Preset Preset
}

// Create saves a preset under a name the account has not used. Adjustments
// out of range, or that change nothing, are
// photoadjustutil.ErrInvalidAdjustments.
func (s *PresetStore) Create(params CreateParams) (CreateResult, error) {
	name, err := cleanName(params.Name)
	if err != nil {
		return CreateResult{}, err
	}
	if err := params.Adjustments.Validate(); err != nil {
		return CreateResult{}, err
	}
	if params.Adjustments.IsIdentity() {
		return CreateResult{}, errNothingToSave
	}
	var created Preset
	err = s.update(params.Ctx, params.Files, params.Username, func(presets []Preset) ([]Preset, error) {
		if len(presets) >= MaxPresets {
			return nil, ErrTooMany
		}
		if nameTaken(presets, name, "") {
			return nil, ErrNameTaken
		}
		id, err := newID()
		if err != nil {
			return nil, err
		}
		created = Preset{ID: id, Name: name, Adjustments: params.Adjustments}
		return append(presets, created), nil
	})
	return CreateResult{Preset: created}, err
}

// RenameParams renames one preset.
type RenameParams struct {
	Ctx      context.Context
	Files    vfs.VFS
	Username string
	ID       string
	Name     string
}

// RenameResult is the preset as renamed.
type RenameResult struct {
	Preset Preset
}

// Rename gives a preset a new name the account's other presets do not have.
func (s *PresetStore) Rename(params RenameParams) (RenameResult, error) {
	name, err := cleanName(params.Name)
	if err != nil {
		return RenameResult{}, err
	}
	var renamed Preset
	err = s.update(params.Ctx, params.Files, params.Username, func(presets []Preset) ([]Preset, error) {
		i := indexOf(presets, params.ID)
		if i < 0 {
			return nil, ErrPresetNotFound
		}
		if nameTaken(presets, name, params.ID) {
			return nil, ErrNameTaken
		}
		presets[i].Name = name
		renamed = presets[i]
		return presets, nil
	})
	return RenameResult{Preset: renamed}, err
}

// DeleteParams deletes one preset.
type DeleteParams struct {
	Ctx      context.Context
	Files    vfs.VFS
	Username string
	ID       string
}

// DeleteResult is empty; a deleted preset has nothing to report.

// Delete removes a preset. Photos it was applied to keep their edit, which
// is a rendered file and not a reference to the preset.
func (s *PresetStore) Delete(params DeleteParams) error {
	err := s.update(params.Ctx, params.Files, params.Username, func(presets []Preset) ([]Preset, error) {
		i := indexOf(presets, params.ID)
		if i < 0 {
			return nil, ErrPresetNotFound
		}
		return append(presets[:i], presets[i+1:]...), nil
	})
	return err
}

// ApplyPhoto is one photo an apply job edits.
type ApplyPhoto struct {
	// Serial is the photo's drive, empty for the internal one.
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// ApplyJobParams is what an apply job stores. It holds the adjustments
// themselves rather than the preset's id, so renaming or deleting the
// preset while the job runs changes nothing.
type ApplyJobParams struct {
	// PresetName names the job in the jobs list.
	PresetName  string       `json:"presetName"`
	Photos      []ApplyPhoto `json:"photos"`
	Adjustments Adjustments  `json:"adjustments"`
	// AsCopies writes each edit as a new photo instead of over the photo.
	AsCopies bool `json:"asCopies"`
}

// StartApplyParams queues an apply job. The caller has already checked that
// the account may edit each photo.
type StartApplyParams struct {
	Ctx    context.Context
	Queue  *jobutil.Queue
	UserID int64
	Job    ApplyJobParams
}

// StartApplyResult is the job queued.

// StartApply queues one job that applies the adjustments to every photo.
func StartApply(params StartApplyParams) (int64,

	error) {
	job := params.Job
	if len(job.Photos) == 0 || len(job.Photos) > MaxApplyPhotos {
		return 0, ErrNoPhotos
	}
	if err := job.Adjustments.Validate(); err != nil {
		return 0, err
	}
	if job.Adjustments.IsIdentity() {
		return 0, errNothingToSave
	}
	queued, err := params.Queue.Enqueue(params.Ctx, jobutil.EnqueueParams{
		Kind: ApplyKind, Name: jobName(job), Params: job, UserID: params.UserID,
	})
	if err != nil {
		return 0, err
	}
	return queued.Job.ID, nil
}

// ApplyParams applies one job's adjustments to its photos.
type ApplyParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Database records the owner of, and carries marks to, each copy. Nil
	// records nothing.
	Database *db.DatabaseSqlc
	// Access is the account the job runs as.
	Access accessutil.Access
	// View is that account's marks, which a copy takes from its photo.
	View   visibilityutil.View
	UserID int64
	// EventBus hears about every file written. Nil publishes nothing.
	EventBus *eventbus.Bus
	Edits    *EditStore
	// IOSemaphore is the decode slots, one taken per photo so interactive
	// previews are not starved. Nil does not throttle.
	IOSemaphore *iosemutil.Semaphore
	Job         ApplyJobParams
	// Report receives the fraction of photos done. Nil reports nothing.
	Report func(float64)
}

// ApplyFailure is a photo the job could not edit.
type ApplyFailure struct {
	Photo ApplyPhoto
	Err   error
}

// ApplyResult is what an apply job did.
type ApplyResult struct {
	// Saved counts the photos the edit was saved over.
	Saved int
	// Copied counts the edits written as new photos: every one with
	// AsCopies, and otherwise each photo in a format the Quark cannot save
	// over, as the editor offers only Save as copy for those.
	Copied   int
	Failures []ApplyFailure
}

// PresetPartialError is an apply job that edited some photos and not others.
type PresetPartialError struct {
	Failed, Total int
}

func (e *PresetPartialError) Error() string {
	return fmt.Sprintf("%d of %d photos could not be edited", e.Failed, e.Total)
}

// Apply edits each photo in turn. A photo the account may no longer change,
// or one that fails to render, is recorded and the job goes on; the error is
// then a *PresetPartialError. A canceled ctx stops it, leaving the photos already
// done edited.
func Apply(params ApplyParams) (ApplyResult, error) {
	var result ApplyResult
	total := len(params.Job.Photos)
	for i, photo := range params.Job.Photos {
		if err := params.Ctx.Err(); err != nil {
			return result, err
		}
		asCopy, err := applyOne(params, photo)
		switch {
		case err != nil:
			result.Failures = append(result.Failures, ApplyFailure{Photo: photo, Err: err})
		case asCopy:
			result.Copied++
		default:
			result.Saved++
		}
		if params.Report != nil {
			params.Report(float64(i+1) / float64(total))
		}
	}
	if len(result.Failures) > 0 {
		return result, &PresetPartialError{Failed: len(result.Failures), Total: total}
	}
	return result, nil
}

// NewApplyHandlerParams is what an apply job needs from the server.
type NewApplyHandlerParams struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	Edits       *EditStore
	IOSemaphore *iosemutil.Semaphore
}

// NewApplyHandler returns the ApplyKind handler. It runs as the account that
// queued the job, with that account's access as it stands when the job runs.
func NewApplyHandler(params NewApplyHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			job, err := decodeJob(raw)
			if err != nil {
				return err
			}
			userID := jobutil.UserID(ctx)
			creator, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
				Ctx: ctx, Database: params.Database, Storage: params.Storage, UserID: userID,
			})
			if err != nil {
				return err
			}
			view, err := loadView(ctx, params.Database, userID)
			if err != nil {
				return err
			}
			_, err = Apply(ApplyParams{
				Ctx: ctx, Registry: params.Registry, Database: params.Database, Access: creator.Access,
				View: view, UserID: userID, EventBus: params.EventBus, Edits: params.Edits,
				IOSemaphore: params.IOSemaphore, Job: job, Report: report,
			})
			return err
		},
		Validate: func(json.RawMessage) error {
			return fmt.Errorf("%w: %w", jobutil.ErrJobNotRetryable, ErrRetryNotSupported)
		},
		RedactParams: redactJobParams,
	}
}

// errNothingToSave is a preset, or an apply, whose adjustments change
// nothing.
var errNothingToSave = fmt.Errorf("%w: nothing to apply", ErrInvalidAdjustments)

// maxFileBytes bounds a presets file read back: MaxPresets presets of seven
// numbers and a short name come to well under this.
const maxFileBytes = 1 << 20

// fileVersion is the presets file's format.
const fileVersion = 1

// presetsFile is the JSON of an account's presets file.
type presetsFile struct {
	Version int      `json:"version"`
	Presets []Preset `json:"presets"`
}
