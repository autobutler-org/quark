package backup

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

// The retention policy (#5152): after each successful backup, every set of
// drives backed up together keeps the newest run of each of its 7 most recent
// days, 4 most recent ISO weeks and 6 most recent months that have a run.
const (
	keepDaily   = 7
	keepWeekly  = 4
	keepMonthly = 6
)

// clockTolerance is how far past now a run may be stamped before the clock
// is taken to have gone back since it was made.
const clockTolerance = 5 * time.Minute

// errRetentionSkipped reports that no run was judged because the clock looks
// wrong: every age comparison would be meaningless.
var errRetentionSkipped = errors.New("old backups are kept: the clock looks wrong")

// stampedAhead reports a run stamped more than [clockTolerance] after now.
// Nothing on its drive expires until it is deleted or its date has passed.
func stampedAhead(run Run, now time.Time) bool {
	return run.CompletedAt.After(now.Add(clockTolerance))
}

// expiredRuns returns the runs of one backup drive the retention policy no
// longer keeps. newID is the snapshot the backup just made (a full or short
// id), now the current time.
//
// Runs are grouped by [driveSetKey] alone, so the host name, mount paths and
// dump folder a run was taken with do not split a group. Within a group,
// newest first, the newest run of each of the [keepDaily] most recent days,
// [keepWeekly] ISO weeks and [keepMonthly] months that have runs is kept;
// periods are counted over the runs, not back from now. Days, weeks and months
// are UTC, so the buckets do not move when the device's time zone is changed
// and the result does not depend on where it runs. The newest run of a group
// and the run just made are never returned, nor is a run whose metadata did not
// decode: the drives it holds are unknown.
//
// Nothing is returned, with [errRetentionSkipped], when the run just made is
// not listed, is stamped before another run on the drive, or any run is
// stamped more than [clockTolerance] after now: a board without a hardware
// clock that boots with a wrong time would otherwise stamp its newest backup
// as its oldest and remove it.
func expiredRuns(runs []Run, newID string, now time.Time) ([]Run, error) {
	isNew := func(r Run) bool { return newID != "" && strings.HasPrefix(r.SnapshotID, newID) }
	i := slices.IndexFunc(runs, isNew)
	if i < 0 {
		return nil, fmt.Errorf("%w: the new backup %q is not listed", errRetentionSkipped, newID)
	}
	made := runs[i].CompletedAt
	for _, r := range runs {
		if r.CompletedAt.After(made) {
			return nil, fmt.Errorf("%w: the new backup is stamped %s, before backup %s at %s",
				errRetentionSkipped, made.UTC().Format(time.RFC3339), r.Folder, r.CompletedAt.UTC().Format(time.RFC3339))
		}
		if stampedAhead(r, now) {
			return nil, fmt.Errorf("%w: backup %s is stamped %s, after now (%s)",
				errRetentionSkipped, r.Folder, r.CompletedAt.UTC().Format(time.RFC3339), now.UTC().Format(time.RFC3339))
		}
	}

	sorted := slices.Clone(runs)
	sortRunsNewestFirst(sorted)
	type bucket struct {
		left int
		last string
		key  func(time.Time) string
	}
	groups := map[string][]bucket{}
	var expired []Run
	for _, r := range sorted {
		if r.undecoded {
			continue
		}
		key := driveSetKey(r)
		buckets, seen := groups[key]
		if !seen {
			buckets = []bucket{
				{left: keepDaily, key: func(t time.Time) string { return t.Format(time.DateOnly) }},
				{left: keepWeekly, key: func(t time.Time) string { y, w := t.ISOWeek(); return fmt.Sprint(y, "-W", w) }},
				{left: keepMonthly, key: func(t time.Time) string { return t.Format("2006-01") }},
			}
			groups[key] = buckets
		}
		keep := !seen || isNew(r)
		at := r.CompletedAt.UTC()
		for j := range buckets {
			b := &buckets[j]
			if k := b.key(at); b.left > 0 && k != b.last {
				keep = true
				b.left--
				b.last = k
			}
		}
		if !keep {
			expired = append(expired, r)
		}
	}
	return expired, nil
}

// driveSetKey names the drives a run backed up, by serial ("" for built-in
// storage), which stays the same when the host is renamed or a drive is
// mounted somewhere else. It starts with the number of drives, so a run of
// built-in storage alone and a run of no drive at all (the database only)
// are different sets.
func driveSetKey(run Run) string {
	serials := slices.Clone(run.serials)
	if run.serials == nil {
		for _, d := range run.Drives {
			serials = append(serials, d.Serial)
		}
	}
	slices.Sort(serials)
	return fmt.Sprint(len(serials), "\x00", strings.Join(serials, "\x00"))
}
