package backup

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// offsiteJobName is what the Jobs page calls a copy to the off-site bucket.
const offsiteJobName = "Off-site backup"

// offsiteConnectTimeout bounds opening the bucket during setup. restic keeps
// retrying an unreachable provider for minutes; a person at a form does not.
const offsiteConnectTimeout = 45 * time.Second

// OffsiteCopyState says where the off-site copy stands, in the words the app
// picks its plain sentence by.
type OffsiteCopyState string

const (
	// OffsiteNotSetUp is a Quark with no off-site copy.
	OffsiteNotSetUp OffsiteCopyState = "not-set-up"
	// OffsiteWaiting is set up, with the first copy yet to start.
	OffsiteWaiting OffsiteCopyState = "waiting"
	// OffsiteCopying is a copy pending or running now.
	OffsiteCopying OffsiteCopyState = "copying"
	// OffsitePaused is a copy the overnight window closed on before it was
	// whole. It continues in the next window.
	OffsitePaused OffsiteCopyState = "paused"
	// OffsiteCurrent is a whole copy inside [offsiteStaleAfter].
	OffsiteCurrent OffsiteCopyState = "current"
	// OffsiteBehind is a newest whole copy older than [offsiteStaleAfter].
	OffsiteBehind OffsiteCopyState = "behind"
	// OffsiteRetrying is one failed copy the Quark will try again by itself.
	OffsiteRetrying OffsiteCopyState = "retrying"
	// OffsiteFailed is a copy that needs someone: [offsiteAlertFailures]
	// failures in a row, or one that trying again cannot fix.
	OffsiteFailed OffsiteCopyState = "failed"
)

// offsiteAlertFailures is how many copies in a row fail before the admins
// are told, unless the first is one trying again cannot fix.
const offsiteAlertFailures = 2

// offsiteStaleAfter is how old the newest whole copy gets before it is
// behind: 14 days on a nightly or daily schedule, 35 on a weekly one.
func offsiteStaleAfter(schedule string) time.Duration {
	if schedule == OffsiteScheduleWeekly {
		return 35 * 24 * time.Hour
	}
	return 14 * 24 * time.Hour
}

// OffsiteStatus is the off-site copy as the Storage page shows it. It never
// carries the bucket's access keys or the Backup Recovery Key.
type OffsiteStatus struct {
	// Configured is false on a Quark with no off-site copy; every other
	// field but State is then empty.
	Configured bool `json:"configured"`
	// Provider is backblaze-b2, cloudflare-r2 or s3.
	Provider string `json:"provider,omitempty"`
	// Endpoint is the provider's storage address, https://host.
	Endpoint string `json:"endpoint,omitempty"`
	Bucket   string `json:"bucket,omitempty"`
	Region   string `json:"region,omitempty"`
	// Schedule is overnight, daily or weekly.
	Schedule string `json:"schedule,omitempty"`
	// Speed is gentle, faster or unlimited.
	Speed string `json:"speed,omitempty"`
	// TimeZone is the IANA zone the overnight window is in.
	TimeZone string `json:"timeZone,omitempty"`
	// HasRecoveryKey is true once the household's Backup Recovery Key opens
	// the copy as well as this Quark does.
	HasRecoveryKey bool `json:"hasRecoveryKey"`
	// NeedsAccessKeys is true when the stored access keys cannot be opened on
	// this Quark, as after a restore onto new hardware: enter them again.
	NeedsAccessKeys bool `json:"needsAccessKeys,omitempty"`
	// State is not-set-up, waiting, copying, paused, current, behind,
	// retrying or failed.
	State OffsiteCopyState `json:"state"`
	// LastCopyAt is when the newest whole copy finished; null before any.
	LastCopyAt *time.Time `json:"lastCopyAt"`
	// Failure says why the last copy failed while State is retrying or
	// failed: sign-in, bucket, full, unreachable, key or other.
	Failure OffsiteFailure `json:"failure,omitempty"`
	// FailedAt is when that copy failed.
	FailedAt *time.Time `json:"failedAt,omitempty"`
	// NextCopyAt is when the schedule next starts a copy; absent while one
	// is running or the copy is not set up.
	NextCopyAt *time.Time `json:"nextCopyAt,omitempty"`
	// JobID is the pending or running copy's job, which
	// GET /storage/devices/snapshot-backup/status/{jobId} reports on.
	JobID string `json:"jobId,omitempty"`
}

// OffsiteParams is what every off-site call shares.
type OffsiteParams struct {
	Ctx context.Context
	// Queries holds the target and state rows and the job holding the lock.
	Queries db.Querier
	// Queue runs the copies. Nil starts none.
	Queue *jobutil.Queue
	// EventBus carries backup_schedule_changed with [OffsiteSerial]. Nil
	// publishes nothing.
	EventBus *eventbus.Bus
	// DataDir is the Quark's data directory; empty is storageutil.GetDataDir().
	DataDir string
	// Open reaches the bucket; nil is [OpenOffsiteRepository].
	Open OffsiteOpener
	// Now is the clock ages and windows are judged from and every recorded
	// time is read from; nil is time.Now. Tests set a fixed one, so the
	// overnight window never depends on when they run.
	Now func() time.Time
	// UserID is the admin asking, recorded on a job they start. 0 is none.
	UserID int64
}

func (p OffsiteParams) now() time.Time {
	if p.Now == nil {
		return time.Now()
	}
	return p.Now()
}

func (p OffsiteParams) dataDir() string {
	if p.DataDir != "" {
		return p.DataDir
	}
	return storageutil.GetDataDir()
}

func (p OffsiteParams) open(target offsiteTarget, creds offsiteCredentials) (OffsiteRunner, vfs.VFS) {
	open := p.Open
	if open == nil {
		open = OpenOffsiteRepository
	}
	return open(OffsiteRepository{
		Endpoint: target.Endpoint, Bucket: target.Bucket, Region: target.Region,
		AccessKeyID: creds.AccessKeyID, SecretAccessKey: creds.SecretAccessKey,
		UploadLimitKiB: offsiteSpeedsKiB[target.Speed], DataDir: p.DataDir,
	})
}

// GetOffsite reads the off-site copy's status.
func GetOffsite(params OffsiteParams) (OffsiteStatus, error) {
	ctx := params.Ctx
	target, err := readOffsiteTarget(ctx, params.Queries)
	if err != nil {
		return OffsiteStatus{}, err
	}
	if !target.configured() {
		return OffsiteStatus{State: OffsiteNotSetUp}, nil
	}
	state, err := readOffsiteState(ctx, params.Queries)
	if err != nil {
		return OffsiteStatus{}, err
	}
	jobID := ""
	if active := activeBackup(ctx, params.Queries, OffsiteSerial); active != nil {
		jobID = active.JobID
	}
	status := offsiteStatus(target, state, jobID, params.now())
	if _, err := openOffsiteCredentials(params.dataDir(), target.Credentials); errors.Is(err, ErrOffsiteCredentialsUnreadable) {
		status.NeedsAccessKeys = true
	}
	return status, nil
}

// offsiteStatus derives the status from the stored target and state, the
// active job if any, and the time.
func offsiteStatus(target offsiteTarget, state offsiteState, jobID string, now time.Time) OffsiteStatus {
	status := OffsiteStatus{
		Configured: true,
		Provider:   target.Provider, Endpoint: target.Endpoint, Bucket: target.Bucket, Region: target.Region,
		Schedule: target.Schedule, Speed: target.Speed, TimeZone: target.TimeZone,
		HasRecoveryKey: !target.RecoveryKeyAddedAt.IsZero(),
		JobID:          jobID,
	}
	if !state.LastSuccessAt.IsZero() {
		status.LastCopyAt = &state.LastSuccessAt
	}
	switch {
	case jobID != "":
		status.State = OffsiteCopying
	case state.Failures > 0:
		status.State = OffsiteRetrying
		if state.Failures >= offsiteAlertFailures || state.Failure.permanent() {
			status.State = OffsiteFailed
		}
		status.Failure = state.Failure
		status.FailedAt = &state.LastFailureAt
	case state.PausedAt.After(state.LastSuccessAt):
		status.State = OffsitePaused
	case state.LastSuccessAt.IsZero():
		status.State = OffsiteWaiting
	case now.Sub(state.LastSuccessAt) >= offsiteStaleAfter(target.Schedule):
		status.State = OffsiteBehind
	default:
		status.State = OffsiteCurrent
	}
	if jobID == "" {
		next := offsiteNextCopy(target, state, now)
		status.NextCopyAt = &next
	}
	return status
}

// SetOffsiteParams sets up the off-site copy, or changes it.
type SetOffsiteParams struct {
	OffsiteParams
	// Provider is backblaze-b2, cloudflare-r2 or s3.
	Provider string
	// Endpoint is the provider's storage address; https:// is added to a
	// bare host, and anything but https is refused.
	Endpoint string
	Bucket   string
	// Region is optional: empty lets restic ask the provider.
	Region string
	// AccessKeyID and SecretAccessKey sign in to the bucket. Both empty keeps
	// the stored pair, when the bucket is the one already set up.
	AccessKeyID     string
	SecretAccessKey string
	// Schedule is overnight, daily or weekly.
	Schedule string
	// Speed is gentle, faster or unlimited; empty is the schedule's own.
	Speed string
	// TimeZone is the admin's IANA zone, which the overnight window is in.
	TimeZone string
	// RecoveryKey is the household's 16-word Backup Recovery Key, made on the
	// admin's device. It is required the first time a bucket is set up, added
	// to the repository, and never stored.
	RecoveryKey string
}

// SetOffsite checks the request, opens the bucket with the access keys
// (making the encrypted repository when the bucket is empty), adds the Backup
// Recovery Key when the repository has none from this Quark, seals the access
// keys under the machine key, and saves the target. Nothing is saved unless
// every step before it worked. It publishes backup_schedule_changed and, when
// a copy is due at once, starts it.
//
// A request this refuses is an HttpError whose message is written for the
// person at the form: restic's own output goes to the log only, with the
// access keys scrubbed.
func SetOffsite(params SetOffsiteParams) (OffsiteStatus, error) {
	ctx := params.Ctx
	target, err := validateOffsiteTarget(params.Provider, params.Endpoint, params.Bucket, params.Region,
		params.Schedule, params.Speed, params.TimeZone)
	if err != nil {
		return OffsiteStatus{}, err
	}
	stored, err := readOffsiteTarget(ctx, params.Queries)
	if err != nil {
		return OffsiteStatus{}, err
	}
	sameRepo := stored.configured() && stored.sameRepository(target)

	creds := offsiteCredentials{AccessKeyID: params.AccessKeyID, SecretAccessKey: params.SecretAccessKey}
	if creds == (offsiteCredentials{}) && sameRepo {
		creds, err = openOffsiteCredentials(params.dataDir(), stored.Credentials)
		if errors.Is(err, ErrOffsiteCredentialsUnreadable) {
			return OffsiteStatus{}, ErrOffsiteAccessKey
		}
		if err != nil {
			return OffsiteStatus{}, err
		}
	}
	if !validOffsiteSecret(creds.AccessKeyID) || !validOffsiteSecret(creds.SecretAccessKey) {
		return OffsiteStatus{}, ErrOffsiteAccessKey
	}

	if sameRepo {
		target.RecoveryKeyAddedAt = stored.RecoveryKeyAddedAt
	}
	phrase := ""
	if target.RecoveryKeyAddedAt.IsZero() || params.RecoveryKey != "" {
		if phrase, err = normalizeOffsiteRecoveryKey(params.RecoveryKey); err != nil {
			return OffsiteStatus{}, err
		}
	}

	runner, fsys := params.open(target, creds)
	connectCtx, cancel := context.WithTimeout(ctx, offsiteConnectTimeout)
	defer cancel()
	if err := runner.Init(connectCtx, fsys); err != nil {
		// restic killed at the timeout reports the signal, not the deadline.
		return OffsiteStatus{}, offsiteSetupError("open the bucket", errors.Join(err, connectCtx.Err()), creds)
	}
	if phrase != "" {
		if err := runner.AddKey(connectCtx, fsys, phrase); err != nil {
			return OffsiteStatus{}, offsiteSetupError("add the Backup Recovery Key", errors.Join(err, connectCtx.Err()), creds)
		}
		target.RecoveryKeyAddedAt = params.now()
	}

	if target.Credentials, err = sealOffsiteCredentials(params.dataDir(), creds); err != nil {
		return OffsiteStatus{}, err
	}
	if err := writeOffsiteRow(ctx, params.Queries, offsiteTargetKey, target); err != nil {
		return OffsiteStatus{}, err
	}
	state, err := readOffsiteState(ctx, params.Queries)
	if err != nil {
		return OffsiteStatus{}, err
	}
	if !sameRepo {
		state = offsiteState{}
	}
	// Whatever failed before, an admin just fixed something: try again at
	// once rather than after the retry wait.
	state.Failures, state.Failure, state.LastFailureAt, state.LastStartedAt = 0, "", time.Time{}, time.Time{}
	if err := writeOffsiteRow(ctx, params.Queries, offsiteStateKey, state); err != nil {
		return OffsiteStatus{}, err
	}
	publishOffsiteChanged(params.EventBus)

	if _, err := startOffsiteIfDue(params.OffsiteParams); err != nil {
		// The target is saved either way; the schedule tries again later.
		log.Printf("off-site backup: %v", err)
	}
	return GetOffsite(params.OffsiteParams)
}

// offsiteSetupMessages is what setup tells the person for each failure.
var offsiteSetupMessages = map[OffsiteFailure]string{
	OffsiteFailureSignIn:      "Your storage provider didn't accept those keys. Check the key ID and the key, and that the key is allowed to use this bucket.",
	OffsiteFailureBucket:      "Quark couldn't find that bucket. Check the bucket name and the storage address.",
	OffsiteFailureFull:        "Your storage provider says the bucket is full or over its limit.",
	OffsiteFailureUnreachable: "Quark couldn't reach your storage provider. Check the storage address and this Quark's internet connection, then try again.",
	OffsiteFailureKey:         "This bucket already holds a backup from another Quark. Use an empty bucket.",
	OffsiteFailureOther:       "Quark couldn't set up the off-site copy. Try again in a few minutes.",
}

// offsiteSetupError logs why a setup step failed, scrubbed of the access
// keys, and returns the plain sentence for it.
func offsiteSetupError(step string, err error, creds offsiteCredentials) error {
	log.Printf("off-site backup: %s: %s", step, scrubOffsiteSecrets(err.Error(), creds))
	status := http.StatusUnprocessableEntity
	if errors.Is(err, ErrResticNotFound) {
		status = http.StatusInternalServerError
	}
	return serverutil.NewHttpError(status, offsiteSetupMessages[classifyOffsiteFailure(err)])
}

// RemoveOffsite turns the off-site copy off: the target, its sealed access
// keys and its state are forgotten, and no copy runs again. What is in the
// bucket stays there, encrypted, for the household to keep or delete at their
// provider. While a copy is pending or running it is [ErrOffsiteBusy].
func RemoveOffsite(params OffsiteParams) error {
	ctx := params.Ctx
	target, err := readOffsiteTarget(ctx, params.Queries)
	if err != nil {
		return err
	}
	if !target.configured() {
		return ErrOffsiteNotSetUp
	}
	if activeBackup(ctx, params.Queries, OffsiteSerial) != nil {
		return ErrOffsiteBusy
	}
	// The settings table has no delete: an empty row reads as not set up.
	for _, row := range []struct {
		key   string
		value any
	}{{offsiteTargetKey, offsiteTarget{}}, {offsiteStateKey, offsiteState{}}, {runCacheKeyPrefix + OffsiteSerial, []RunCopy{}}} {
		if err := writeOffsiteRow(ctx, params.Queries, row.key, row.value); err != nil {
			return err
		}
	}
	publishOffsiteChanged(params.EventBus)
	return nil
}

// StartOffsiteBackup queues a copy to the off-site bucket now, whatever the
// schedule says, and returns its job's id. One already pending or running is
// a [BackupInProgressError]; a Quark with no off-site copy is
// [ErrOffsiteNotSetUp].
func StartOffsiteBackup(params OffsiteParams) (string, error) {
	target, err := readOffsiteTarget(params.Ctx, params.Queries)
	if err != nil {
		return "", err
	}
	if !target.configured() {
		return "", ErrOffsiteNotSetUp
	}
	return enqueueOffsite(params)
}

// enqueueOffsite queues the snapshot-backup job whose target is
// [OffsiteSerial] and records when. The jobs table's per-target index is the
// lock, as it is for a backup drive.
func enqueueOffsite(params OffsiteParams) (string, error) {
	ctx := params.Ctx
	if params.Queue == nil {
		return "", errors.New("off-site backup: no job queue")
	}
	if inProgress := activeBackup(ctx, params.Queries, OffsiteSerial); inProgress != nil {
		return "", inProgress
	}
	queued, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   Kind,
		Name:   offsiteJobName,
		Params: JobParams{TargetDeviceSerial: OffsiteSerial},
		UserID: params.UserID,
	})
	if err != nil {
		if sqlutil.IsUniqueConstraintErr(err) {
			if inProgress := activeBackup(ctx, params.Queries, OffsiteSerial); inProgress != nil {
				return "", inProgress
			}
		}
		return "", fmt.Errorf("queue the off-site backup: %w", err)
	}
	state, err := readOffsiteState(ctx, params.Queries)
	if err == nil {
		state.LastStartedAt = params.now()
		err = writeOffsiteRow(ctx, params.Queries, offsiteStateKey, state)
	}
	if err != nil {
		log.Printf("off-site backup: %v", err)
	}
	return strconv.FormatInt(queued.Job.ID, 10), nil
}

// publishOffsiteChanged tells open admin pages the off-site copy's settings
// changed, as a backup drive's schedule change does.
func publishOffsiteChanged(bus *eventbus.Bus) {
	if bus != nil {
		bus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupScheduleChanged,
			Data: eventbus.BackupScheduleChanged{DeviceSerial: OffsiteSerial},
		})
	}
}

// OffsiteAlert is what the admins are told about the off-site copy.
type OffsiteAlert struct {
	// State is [OffsiteFailed] or [OffsiteBehind].
	State OffsiteCopyState
	// Failure is why the copy failed, for [OffsiteFailed].
	Failure OffsiteFailure
	// At is when the copy failed, or when the newest whole copy finished.
	At time.Time
}

// OffsiteAlertFor reports what the admins should be told about the off-site
// copy at now, or nil: a copy that failed [offsiteAlertFailures] times in a
// row or in a way trying again cannot fix, or a newest whole copy older than
// [offsiteStaleAfter]. It reads two settings rows and nothing else, so the
// bell can ask on every refresh.
func OffsiteAlertFor(ctx context.Context, queries db.Querier, now time.Time) (*OffsiteAlert, error) {
	target, err := readOffsiteTarget(ctx, queries)
	if err != nil || !target.configured() {
		return nil, err
	}
	state, err := readOffsiteState(ctx, queries)
	if err != nil {
		return nil, err
	}
	switch status := offsiteStatus(target, state, "", now); status.State {
	case OffsiteFailed:
		return &OffsiteAlert{State: OffsiteFailed, Failure: status.Failure, At: state.LastFailureAt}, nil
	case OffsiteBehind:
		return &OffsiteAlert{State: OffsiteBehind, At: state.LastSuccessAt}, nil
	}
	return nil, nil
}
