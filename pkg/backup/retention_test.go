package backup

import (
	"errors"
	"fmt"
	"slices"
	"testing"
	"time"
)

// retRun is a run of the drives with these serials, completed at at. Its host
// paths and dump folder carry the host name and mount point, which grouping
// must ignore.
func retRun(id string, at time.Time, serials ...string) Run {
	run := Run{Folder: id, SnapshotID: id, CompletedAt: at, DBHostDir: "/tmp/quark-db-dump-" + id}
	for _, s := range serials {
		run.Drives = append(run.Drives, ManifestDrive{Serial: s, HostPath: "/media/" + id + "/" + s})
	}
	return run
}

func utc(month time.Month, day, hour, minute int) time.Time {
	return time.Date(2026, month, day, hour, minute, 0, 0, time.UTC)
}

func TestExpiredRuns(t *testing.T) {
	t.Parallel()
	// fourteen daily runs of drive A in December, plus one in November and
	// one in October.
	daily := []Run{retRun("A-10-10", utc(10, 10, 10, 0), "A"), retRun("A-11-20", utc(11, 20, 10, 0), "A")}
	for day := 1; day <= 14; day++ {
		daily = append(daily, retRun(fmt.Sprintf("A-12-%02d", day), utc(12, day, 10, 0), "A"))
	}

	// The reviewer's scenario: A+B monthly on the 1st from May to September,
	// A alone on the 28th of every month from May to December.
	monthly := []Run{}
	for m := time.May; m <= time.September; m++ {
		monthly = append(monthly, retRun(fmt.Sprintf("AB-%02d", m), utc(m, 1, 10, 0), "A", "B"))
	}
	for m := time.May; m <= time.December; m++ {
		monthly = append(monthly, retRun(fmt.Sprintf("A-%02d", m), utc(m, 28, 10, 0), "A"))
	}

	// One run of built-in storage in June, then eighteen daily runs of the
	// database alone in December.
	builtIn := []Run{retRun("builtin-06", utc(6, 1, 10, 0), "")}
	var dbOnlyExpired []string
	for day := 1; day <= 18; day++ {
		id := fmt.Sprintf("db-12-%02d", day)
		builtIn = append(builtIn, retRun(id, utc(12, day, 10, 0)))
		// Kept: the last 7 days, and the Sundays ending the 3 weeks before.
		if day <= 11 && day != 6 {
			dbOnlyExpired = append(dbOnlyExpired, id)
		}
	}
	undecoded := Run{Folder: "raw", SnapshotID: "raw", CompletedAt: utc(1, 5, 10, 0), Drives: []ManifestDrive{}, undecoded: true}
	hidden := retRun("AX-12-01", utc(12, 1, 10, 0), "A")
	hidden.serials = []string{"A", "X"}

	est := time.FixedZone("EST", -5*3600)
	tests := []struct {
		name  string
		runs  []Run
		newID string
		want  []string
	}{
		{
			name:  "a single run is never removed",
			runs:  []Run{retRun("only", utc(12, 10, 10, 0), "A")},
			newID: "only",
		},
		{
			name: "several runs in one day keep the newest of that day",
			runs: []Run{
				retRun("d09", utc(12, 9, 10, 0), "A"),
				retRun("d10-08", utc(12, 10, 8, 0), "A"),
				retRun("d10-12", utc(12, 10, 12, 0), "A"),
				retRun("d10-18", utc(12, 10, 18, 0), "A"),
			},
			newID: "d10-18",
			want:  []string{"d10-08", "d10-12"},
		},
		{
			name:  "past 7 days the oldest dailies go, weekly and monthly representatives stay",
			runs:  daily,
			newID: "A-12-14",
			// Daily keeps 12-08..12-14. Weekly keeps 12-14 (W51), 12-13 (W50),
			// 12-06 (W49), 11-20 (W47). Monthly keeps 12-14, 11-20, 10-10.
			want: []string{"A-12-01", "A-12-02", "A-12-03", "A-12-04", "A-12-05", "A-12-07"},
		},
		{
			name:  "another drive set's runs do not push a set's runs out",
			runs:  monthly,
			newID: "A-12",
			// Every A+B run stays. A alone keeps its 7 newest days: May goes.
			want: []string{"A-05"},
		},
		{
			name: "a renamed host or moved mount does not split a group",
			runs: []Run{
				retRun("old-host", utc(12, 10, 8, 0), "A", "B"),
				retRun("old-mount", utc(12, 10, 9, 0), "B", "A"),
				retRun("now", utc(12, 10, 10, 0), "A", "B"),
			},
			newID: "now",
			want:  []string{"old-host", "old-mount"},
		},
		{
			name: "partial drive sets each keep their newest",
			runs: []Run{
				retRun("AB", utc(12, 1, 10, 0), "A", "B"),
				retRun("A-early", utc(12, 2, 9, 0), "A"),
				retRun("A", utc(12, 2, 10, 0), "A"),
				retRun("B", utc(12, 3, 10, 0), "B"),
				retRun("builtin", utc(12, 4, 10, 0), ""),
				retRun("new", utc(12, 5, 10, 0), "A", "B", ""),
			},
			newID: "new",
			want:  []string{"A-early"},
		},
		{
			// 18:30 and 19:30 EST are one local day but 23:30 and 00:30 UTC:
			// days are counted in UTC, whatever zone a time carries.
			name: "days are UTC days",
			runs: []Run{
				retRun("late", time.Date(2026, 12, 10, 18, 30, 0, 0, est), "A"),
				retRun("next", time.Date(2026, 12, 10, 19, 30, 0, 0, est), "A"),
			},
			newID: "next",
		},
		{
			name: "a short id from restic's backup summary names the new run",
			runs: []Run{
				retRun("0123456789abcdef-old", utc(12, 10, 8, 0), "A"),
				retRun("abcdef0123456789-new", utc(12, 10, 9, 0), "A"),
			},
			newID: "abcdef01",
			want:  []string{"0123456789abcdef-old"},
		},
		{
			// Built-in storage has the serial "": its only run must not be
			// pushed out by later runs that backed up the database alone.
			name:  "database-only runs do not push out a run of built-in storage",
			runs:  builtIn,
			newID: "db-12-18",
			want:  dbOnlyExpired,
		},
		{
			name:  "a run whose metadata did not decode is never removed",
			runs:  append([]Run{undecoded}, daily...),
			newID: "A-12-14",
			want:  []string{"A-12-01", "A-12-02", "A-12-03", "A-12-04", "A-12-05", "A-12-07"},
		},
		{
			// Drives leaves out a drive whose folder starts with a dot, but
			// the run still holds it: it groups by every serial recorded.
			name: "a drive left out of Drives still counts toward the set",
			runs: []Run{
				hidden,
				retRun("A-12-08", utc(12, 8, 10, 0), "A"),
				retRun("A-12-09", utc(12, 9, 10, 0), "A"),
				retRun("A-12-10", utc(12, 10, 10, 0), "A"),
			},
			newID: "A-12-10",
		},
	}
	now := utc(12, 31, 0, 0)
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			removed, err := expiredRuns(tc.runs, tc.newID, now)
			if err != nil {
				t.Fatalf("expiredRuns: %v", err)
			}
			var got []string
			for _, r := range removed {
				got = append(got, r.SnapshotID)
			}
			slices.Sort(got)
			if !slices.Equal(got, tc.want) {
				t.Errorf("removed %v, want %v", got, tc.want)
			}
		})
	}
}

// A clock that is wrong makes every age meaningless, so nothing is judged.
func TestExpiredRuns_ClockGuard(t *testing.T) {
	t.Parallel()
	now := utc(12, 10, 12, 0)
	tests := []struct {
		name  string
		runs  []Run
		newID string
	}{
		{
			name: "the new run is stamped before an existing run",
			runs: []Run{
				retRun("A-12-09", utc(12, 9, 10, 0), "A"),
				retRun("A-12-10", utc(12, 10, 10, 0), "A"),
				retRun("new", utc(12, 1, 10, 0), "A"),
			},
			newID: "new",
		},
		{
			name: "same-day rollback: 11:30 exists, the new run is stamped 10:20",
			runs: []Run{
				retRun("existing", utc(12, 10, 11, 30), "A"),
				retRun("new", utc(12, 10, 10, 20), "A"),
			},
			newID: "new",
		},
		{
			name: "an existing run of another drive set is newer",
			runs: []Run{
				retRun("B", utc(12, 10, 11, 30), "B"),
				retRun("A-old", utc(12, 9, 10, 0), "A"),
				retRun("new", utc(12, 10, 10, 20), "A"),
			},
			newID: "new",
		},
		{
			name: "a run is stamped in the future",
			runs: []Run{
				retRun("future", now.Add(time.Hour), "B"),
				retRun("A-old", utc(12, 9, 10, 0), "A"),
				retRun("new", now, "A"),
			},
			newID: "new",
		},
		{
			name: "the new run is not in the list",
			runs: []Run{
				retRun("A-old", utc(12, 9, 10, 0), "A"),
				retRun("A", utc(12, 10, 10, 0), "A"),
			},
			newID: "gone",
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			removed, err := expiredRuns(tc.runs, tc.newID, now)
			if !errors.Is(err, errRetentionSkipped) {
				t.Errorf("err = %v, want errRetentionSkipped", err)
			}
			if len(removed) != 0 {
				t.Errorf("removed %v, want nothing", removed)
			}
		})
	}

	// Within the tolerance, a run slightly ahead of now is still judged.
	runs := []Run{retRun("old", utc(12, 10, 8, 0), "A"), retRun("new", now.Add(clockTolerance/2), "A")}
	if removed, err := expiredRuns(runs, "new", now); err != nil || len(removed) != 1 {
		t.Errorf("expiredRuns within the tolerance = %v, %v; want old removed", removed, err)
	}
}
