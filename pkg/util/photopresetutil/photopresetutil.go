// Package photopresetutil keeps the photo edit presets each account saves
// (#4205) and applies one to many photos as a background job.
//
// A preset is a name and a set of the light and color adjustments
// photoadjustutil renders, the person's own slider values and nothing else:
// no crop, geometry, retouch or markup. An account's presets are one small
// JSON file, storageutil.PhotoPresetsFileName, in its home on the internal
// drive, rather than rows in a table. Every client reads the same file, and
// no other account's request ever names it, because the handlers address it
// by the caller's own username. The file is hidden from every listing.
//
// Applying a preset to a selection is one job of kind ApplyKind. It renders
// each photo through photoadjustutil.Save, so each finishes the way an edit
// in the editor does (#4163): over the photo with its original kept for
// Revert, or as a copy.
package photopresetutil

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MaxPresets caps how many presets one account keeps.
const MaxPresets = 200

// MaxNameRunes caps a preset's name.
const MaxNameRunes = 64

// MaxApplyPhotos caps how many photos one apply job edits.
const MaxApplyPhotos = 5000

// ApplyKind is the job kind that applies a preset to many photos.
const ApplyKind = "photo_apply_preset"

var (
	// ErrInvalidName is a preset name that is empty or longer than
	// MaxNameRunes once trimmed.
	ErrInvalidName error = serverutil.NewHttpError(http.StatusBadRequest, "a preset needs a name of 1 to 64 characters")
	// ErrNameTaken is a name another of the account's presets has, compared
	// without regard to case.
	ErrNameTaken error = serverutil.NewHttpError(http.StatusConflict, "another preset has this name")
	// ErrNotFound is a preset id the account does not have.
	ErrNotFound error = serverutil.NewHttpError(http.StatusNotFound, "preset not found")
	// ErrTooMany is a new preset past MaxPresets.
	ErrTooMany error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "too many presets")
	// ErrNoHome is an account whose home folder is missing, so there is
	// nowhere to keep its presets.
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
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
}

// Store reads and writes presets files, one change at a time, so two
// clients saving at once do not drop each other's preset.
type Store struct {
	mu sync.Mutex
}

// NewStore returns a Store.
func NewStore() *Store {
	return &Store{}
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
func (s *Store) List(params ListParams) (ListResult, error) {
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
	Adjustments photoadjustutil.Adjustments
}

// CreateResult is the preset as saved.
type CreateResult struct {
	Preset Preset
}

// Create saves a preset under a name the account has not used. Adjustments
// out of range, or that change nothing, are
// photoadjustutil.ErrInvalidAdjustments.
func (s *Store) Create(params CreateParams) (CreateResult, error) {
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
func (s *Store) Rename(params RenameParams) (RenameResult, error) {
	name, err := cleanName(params.Name)
	if err != nil {
		return RenameResult{}, err
	}
	var renamed Preset
	err = s.update(params.Ctx, params.Files, params.Username, func(presets []Preset) ([]Preset, error) {
		i := indexOf(presets, params.ID)
		if i < 0 {
			return nil, ErrNotFound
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
type DeleteResult struct{}

// Delete removes a preset. Photos it was applied to keep their edit, which
// is a rendered file and not a reference to the preset.
func (s *Store) Delete(params DeleteParams) (DeleteResult, error) {
	err := s.update(params.Ctx, params.Files, params.Username, func(presets []Preset) ([]Preset, error) {
		i := indexOf(presets, params.ID)
		if i < 0 {
			return nil, ErrNotFound
		}
		return append(presets[:i], presets[i+1:]...), nil
	})
	return DeleteResult{}, err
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
	PresetName  string                      `json:"presetName"`
	Photos      []ApplyPhoto                `json:"photos"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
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
type StartApplyResult struct {
	JobID int64
}

// StartApply queues one job that applies the adjustments to every photo.
func StartApply(params StartApplyParams) (StartApplyResult, error) {
	job := params.Job
	if len(job.Photos) == 0 || len(job.Photos) > MaxApplyPhotos {
		return StartApplyResult{}, ErrNoPhotos
	}
	if err := job.Adjustments.Validate(); err != nil {
		return StartApplyResult{}, err
	}
	if job.Adjustments.IsIdentity() {
		return StartApplyResult{}, errNothingToSave
	}
	queued, err := params.Queue.Enqueue(params.Ctx, jobutil.EnqueueParams{
		Kind: ApplyKind, Name: jobName(job), Params: job, UserID: params.UserID,
	})
	if err != nil {
		return StartApplyResult{}, err
	}
	return StartApplyResult{JobID: queued.Job.ID}, nil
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
	Edits    *photoeditutil.Store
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

// PartialError is an apply job that edited some photos and not others.
type PartialError struct {
	Failed, Total int
}

func (e *PartialError) Error() string {
	return fmt.Sprintf("%d of %d photos could not be edited", e.Failed, e.Total)
}

// Apply edits each photo in turn. A photo the account may no longer change,
// or one that fails to render, is recorded and the job goes on; the error is
// then a *PartialError. A canceled ctx stops it, leaving the photos already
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
		return result, &PartialError{Failed: len(result.Failures), Total: total}
	}
	return result, nil
}

// NewApplyHandlerParams is what an apply job needs from the server.
type NewApplyHandlerParams struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	Edits       *photoeditutil.Store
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
