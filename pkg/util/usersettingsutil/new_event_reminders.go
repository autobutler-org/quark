package usersettingsutil

import (
	"fmt"
	"slices"
)

// NewEventReminders is the reminder a new calendar event starts with
// (#4850), one for a timed event and one for an all-day event. Each counts
// back from the event's start, as an event's own reminder does; nil is no
// reminder. The app fills a new event's form with it, and the person can
// still change it there. Saved events, imported ones included, never read
// it.
type NewEventReminders struct {
	// Timed is the reminder of a new timed event: one of
	// NewTimedEventReminderChoices, or nil for none.
	Timed *int `json:"timed"`
	// AllDay is the reminder of a new all-day event: one of
	// NewAllDayEventReminderChoices, or nil for none.
	AllDay *int `json:"allDay"`
}

// NewTimedEventReminderChoices is every reminder NewEventReminders.Timed
// accepts, in minutes before the start: at the start, 15 minutes, an hour,
// a day.
var NewTimedEventReminderChoices = []int{0, 15, 60, 24 * 60}

// NewAllDayEventReminderChoices is every reminder NewEventReminders.AllDay
// accepts. An all-day reminder counts back from the event's midnight, so
// -540 is 9 AM on the day itself.
var NewAllDayEventReminderChoices = []int{-9 * 60}

// validate refuses a reminder that is not one of its kind's choices. Nil
// reminders are valid.
func (r *NewEventReminders) validate() error {
	if r == nil {
		return nil
	}
	if r.Timed != nil && !slices.Contains(NewTimedEventReminderChoices, *r.Timed) {
		return fmt.Errorf("new timed event reminder %d is not one of %v", *r.Timed, NewTimedEventReminderChoices)
	}
	if r.AllDay != nil && !slices.Contains(NewAllDayEventReminderChoices, *r.AllDay) {
		return fmt.Errorf("new all-day event reminder %d is not one of %v", *r.AllDay, NewAllDayEventReminderChoices)
	}
	return nil
}
