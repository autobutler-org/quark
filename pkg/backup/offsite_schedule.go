package backup

import (
	"errors"
	"time"
)

// The overnight window, in the household's own time zone: a copy on the
// overnight or weekly schedule starts at or after the first hour and is
// stopped at the second, so nobody's daytime internet pays for it.
const (
	offsiteWindowStartHour = 1
	offsiteWindowEndHour   = 6
)

// offsiteWindowRetryAfter is how long the schedule waits after queuing a
// copy before queuing another inside one overnight window: a copy that fails
// is tried again a few times that night, not every pass of the loop. A daily
// copy waits [scheduleRetryAfter], as a backup drive's does.
const offsiteWindowRetryAfter = time.Hour

// offsitePruneEvery is how often old copies are removed from the bucket.
const offsitePruneEvery = 7 * 24 * time.Hour

// offsiteWindow returns the overnight window now falls in, or the next one
// when now is outside one, in loc.
func offsiteWindow(now time.Time, loc *time.Location) (start, end time.Time) {
	local := now.In(loc)
	day := func(offset int) (time.Time, time.Time) {
		return time.Date(local.Year(), local.Month(), local.Day()+offset, offsiteWindowStartHour, 0, 0, 0, loc),
			time.Date(local.Year(), local.Month(), local.Day()+offset, offsiteWindowEndHour, 0, 0, 0, loc)
	}
	start, end = day(0)
	if !local.Before(end) {
		start, end = day(1)
	}
	return start, end
}

// windowed reports whether the schedule copies only inside the overnight
// window.
func (t offsiteTarget) windowed() bool {
	return t.Schedule == OffsiteScheduleOvernight || t.Schedule == OffsiteScheduleWeekly
}

// offsiteDue reports whether the schedule wants a copy started at now.
//
// Overnight wants one in every window that has no whole copy yet, so a first
// upload that takes many nights continues each night. Weekly wants one in the
// first window six days or more after the last whole copy. Daily wants one 24
// hours after the last. Each also waits out its retry time since the last
// copy was queued.
func offsiteDue(target offsiteTarget, state offsiteState, now time.Time) bool {
	if !target.windowed() {
		return now.Sub(state.LastSuccessAt) >= 24*time.Hour && now.Sub(state.LastStartedAt) >= scheduleRetryAfter
	}
	start, _ := offsiteWindow(now, target.location())
	if now.Before(start) || now.Sub(state.LastStartedAt) < offsiteWindowRetryAfter {
		return false
	}
	if target.Schedule == OffsiteScheduleWeekly {
		start = start.AddDate(0, 0, -6)
	}
	return state.LastSuccessAt.Before(start)
}

// offsiteNextCopy is when the schedule next starts a copy, leaving the retry
// wait out: now when one is due, the next window's start on a windowed
// schedule, and 24 hours after the last whole copy on a daily one.
func offsiteNextCopy(target offsiteTarget, state offsiteState, now time.Time) time.Time {
	if !target.windowed() {
		if next := state.LastSuccessAt.Add(24 * time.Hour); next.After(now) {
			return next
		}
		return now
	}
	loc := target.location()
	earliest := now
	if target.Schedule == OffsiteScheduleWeekly && !state.LastSuccessAt.IsZero() {
		// The first window that starts six days or more after the last copy.
		lastStart, _ := offsiteWindow(state.LastSuccessAt, loc)
		if after := lastStart.AddDate(0, 0, 6); after.After(earliest) {
			earliest = after
		}
	}
	start, end := offsiteWindow(earliest, loc)
	if !state.LastSuccessAt.Before(start) {
		// This window already has its copy.
		start, _ = offsiteWindow(end, loc)
	}
	if start.Before(now) {
		return now
	}
	return start
}

// offsiteWindowEnd is when a copy starting at now has to stop: the end of the
// overnight window now is in, on a windowed schedule. A copy on the daily
// schedule, or one started by hand outside the window, runs until it is done.
func offsiteWindowEnd(target offsiteTarget, now time.Time) (time.Time, bool) {
	if !target.windowed() {
		return time.Time{}, false
	}
	start, end := offsiteWindow(now, target.location())
	if now.Before(start) {
		return time.Time{}, false
	}
	return end, true
}

// startOffsiteIfDue queues the off-site copy when it is set up, due, and not
// already pending or running, and returns the job's id, or "".
func startOffsiteIfDue(params OffsiteParams) (string, error) {
	ctx := params.Ctx
	if params.Queue == nil {
		return "", nil
	}
	target, err := readOffsiteTarget(ctx, params.Queries)
	if err != nil || !target.configured() {
		return "", err
	}
	state, err := readOffsiteState(ctx, params.Queries)
	if err != nil || !offsiteDue(target, state, params.now()) {
		return "", err
	}
	jobID, err := enqueueOffsite(params)
	var inProgress *BackupInProgressError
	if errors.As(err, &inProgress) {
		return "", nil
	}
	return jobID, err
}
