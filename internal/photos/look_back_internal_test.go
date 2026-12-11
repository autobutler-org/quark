package photos

import (
	"testing"
	"time"
)

// TestLookBackGap: a photo is in an earlier year's look-back when it was
// taken within LookBackDays of that year's copy of today, across a year's
// end, and on the 28th when today is a leap day (#3497).
func TestLookBackGap(t *testing.T) {
	day := func(y int, m time.Month, d int) time.Time { return time.Date(y, m, d, 12, 0, 0, 0, time.UTC) }
	for _, tc := range []struct {
		name         string
		today, taken time.Time
		yearsAgo     int
		gap          int
		ok           bool
	}{
		{"same day last year", day(2026, 6, 15), day(2025, 6, 15), 1, 0, true},
		{"same day five years ago", day(2026, 6, 15), day(2021, 6, 15), 5, 0, true},
		{"three days later", day(2026, 6, 15), day(2024, 6, 18), 2, 3, true},
		{"three days earlier", day(2026, 6, 15), day(2024, 6, 12), 2, -3, true},
		{"four days off", day(2026, 6, 15), day(2024, 6, 19), 0, 0, false},
		{"this year", day(2026, 6, 15), day(2026, 6, 14), 0, 0, false},
		{"into next year", day(2026, 12, 30), day(2025, 1, 1), 2, 2, true},
		{"back into last year", day(2026, 1, 1), day(2024, 12, 30), 1, -2, true},
		{"a few days ago over new year", day(2027, 1, 2), day(2026, 12, 31), 0, 0, false},
		{"leap day to the 28th", day(2028, 2, 29), day(2027, 2, 28), 1, 0, true},
		{"leap day to a leap day", day(2028, 2, 29), day(2024, 2, 29), 4, 0, true},
		{"the 28th from a leap year's 1st of March", day(2028, 3, 1), day(2027, 2, 28), 1, -1, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			yearsAgo, gap, ok := lookBackGap(tc.today, tc.taken)
			if ok != tc.ok || (ok && (yearsAgo != tc.yearsAgo || gap != tc.gap)) {
				t.Errorf("lookBackGap = %d years, %d days, %v; want %d, %d, %v", yearsAgo, gap, ok, tc.yearsAgo, tc.gap, tc.ok)
			}
		})
	}
}

// TestLookBack_RefusesAnOffsetNoZoneUses mirrors PhotoTimeline's bound.
func TestLookBack_RefusesAnOffsetNoZoneUses(t *testing.T) {
	if _, err := LookBack(LookBackParams{UTCOffsetMinutes: MaxUTCOffsetMinutes + 1}); err != ErrInvalidUTCOffset {
		t.Errorf("err = %v, want ErrInvalidUTCOffset", err)
	}
}
