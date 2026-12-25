package backup

import (
	"context"
	"errors"
	"fmt"
	"log"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// offsiteTargetName is what a job's detail calls the off-site copy where a
// backup drive's name goes.
const offsiteTargetName = "your off-site copy"

// offsiteRun is what a snapshot-backup job whose target is [OffsiteSerial]
// runs with, in place of a backup drive's files namespace.
type offsiteRun struct {
	// ctx ends when the job's does, and when the overnight window closes.
	ctx    context.Context
	runner ResticRunner
	// target is what the runner's calls take: nil for the bucket.
	target vfs.VFS
	// finish records how the copy went and returns what the job ends with.
	finish func(err error) error
}

// beginOffsiteRun opens the bucket for a copy starting now: it reads the
// target, opens its sealed access keys, and bounds the run by the overnight
// window. A copy the window closes on is recorded as paused and ends its job
// without an error: what it uploaded stays in the bucket, restic skips it the
// next night, and the admins are told nothing went wrong, because nothing
// did. Any other failure is counted and classified for the status and the
// bell; a job canceled by hand or by a shutdown is neither.
func beginOffsiteRun(ctx context.Context, params OffsiteParams) (offsiteRun, error) {
	now := params.now()
	target, err := readOffsiteTarget(ctx, params.Queries)
	if err != nil {
		return offsiteRun{}, err
	}
	if !target.configured() {
		return offsiteRun{}, ErrOffsiteNotSetUp
	}
	record := func(change func(*offsiteState)) {
		// A canceled job still records how it ended.
		saveCtx := context.WithoutCancel(ctx)
		state, err := readOffsiteState(saveCtx, params.Queries)
		if err == nil {
			change(&state)
			err = writeOffsiteRow(saveCtx, params.Queries, offsiteStateKey, state)
		}
		if err != nil {
			log.Printf("off-site backup: %v", err)
		}
	}
	failed := func(err error, creds offsiteCredentials) error {
		failure := classifyOffsiteFailure(err)
		record(func(state *offsiteState) {
			state.Failures++
			state.Failure = failure
			state.LastFailureAt = params.now()
		})
		// The job's error is shown in Jobs: restic's words, without the keys.
		return fmt.Errorf("off-site backup failed (%s): %s", failure, scrubOffsiteSecrets(err.Error(), creds))
	}

	creds, err := openOffsiteCredentials(params.dataDir(), target.Credentials)
	if err != nil {
		return offsiteRun{}, failed(err, offsiteCredentials{})
	}
	state, err := readOffsiteState(ctx, params.Queries)
	if err != nil {
		return offsiteRun{}, err
	}
	opened, fsys := params.open(target, creds)
	runner := &weeklyPruneRunner{OffsiteRunner: opened, due: now.Sub(state.LastPrunedAt) >= offsitePruneEvery}

	runCtx, cancel := ctx, context.CancelFunc(func() {})
	if end, ok := offsiteWindowEnd(target, now); ok {
		runCtx, cancel = context.WithDeadline(ctx, end)
	}
	finish := func(err error) error {
		defer cancel()
		switch {
		case err == nil:
			record(func(state *offsiteState) {
				state.LastSuccessAt = params.now()
				state.Failures, state.Failure, state.LastFailureAt = 0, "", time.Time{}
				if runner.pruned {
					state.LastPrunedAt = state.LastSuccessAt
				}
			})
			return nil
		case ctx.Err() != nil:
			return err
		case errors.Is(runCtx.Err(), context.DeadlineExceeded):
			record(func(state *offsiteState) {
				state.PausedAt = params.now()
				state.Failures, state.Failure, state.LastFailureAt = 0, "", time.Time{}
			})
			log.Printf("off-site backup: the overnight window closed; the copy continues in the next one")
			return nil
		default:
			return failed(err, creds)
		}
	}
	return offsiteRun{ctx: runCtx, runner: runner, target: fsys, finish: finish}, nil
}
