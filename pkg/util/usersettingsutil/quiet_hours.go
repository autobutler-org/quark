package usersettingsutil

import (
	"fmt"
	"time"
)

const (
	minutesPerDay       = 24 * 60
	minUTCOffsetMinutes = -12 * 60
	maxUTCOffsetMinutes = 14 * 60
)

// QuietHours suppresses feed entry notifications during a daily local time
// window (#3717). StartMinute and EndMinute count minutes past midnight
// (0..1439) in the account's UTCOffsetMinutes (-720..840).
type QuietHours struct {
	Enabled          bool `json:"enabled"`
	StartMinute      int  `json:"startMinute"`
	EndMinute        int  `json:"endMinute"`
	UTCOffsetMinutes int  `json:"utcOffsetMinutes"`
}

func (q *QuietHours) validate() error {
	if q == nil {
		return nil
	}
	if q.StartMinute < 0 || q.StartMinute >= minutesPerDay {
		return fmt.Errorf("quiet hours startMinute %d is outside 0 through %d", q.StartMinute, minutesPerDay-1)
	}
	if q.EndMinute < 0 || q.EndMinute >= minutesPerDay {
		return fmt.Errorf("quiet hours endMinute %d is outside 0 through %d", q.EndMinute, minutesPerDay-1)
	}
	if q.UTCOffsetMinutes < minUTCOffsetMinutes || q.UTCOffsetMinutes > maxUTCOffsetMinutes {
		return fmt.Errorf("quiet hours utcOffsetMinutes %d is outside %d through %d", q.UTCOffsetMinutes, minUTCOffsetMinutes, maxUTCOffsetMinutes)
	}
	if q.Enabled && q.StartMinute == q.EndMinute {
		return fmt.Errorf("quiet hours startMinute and endMinute must differ when enabled")
	}
	return nil
}

// IsQuiet reports whether now falls inside this quiet hours window.
// A nil or disabled QuietHours is never quiet.
func (q *QuietHours) IsQuiet(now time.Time) bool {
	if q == nil || !q.Enabled || q.StartMinute == q.EndMinute {
		return false
	}
	local := now.UTC().Add(time.Duration(q.UTCOffsetMinutes) * time.Minute)
	minute := local.Hour()*60 + local.Minute()
	if q.StartMinute < q.EndMinute {
		return minute >= q.StartMinute && minute < q.EndMinute
	}
	return minute >= q.StartMinute || minute < q.EndMinute
}
