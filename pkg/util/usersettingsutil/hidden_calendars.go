package usersettingsutil

import (
	"fmt"
	"slices"
)

// MaxHiddenCalendars caps HiddenCalendars (#4885). The household follows at
// most a few dozen calendars; the cap leaves room for ids of calendars since
// removed, which the app drops the next time it saves.
const MaxHiddenCalendars = 200

// validateHiddenCalendars reports more than MaxHiddenCalendars ids, an id
// that is not positive, or one listed twice.
func validateHiddenCalendars(ids []int64) error {
	if len(ids) > MaxHiddenCalendars {
		return fmt.Errorf("%d hidden calendars, at most %d", len(ids), MaxHiddenCalendars)
	}
	for i, id := range ids {
		if id <= 0 {
			return fmt.Errorf("hidden calendar id %d is not a calendar", id)
		}
		if slices.Contains(ids[:i], id) {
			return fmt.Errorf("hidden calendar %d is listed twice", id)
		}
	}
	return nil
}
