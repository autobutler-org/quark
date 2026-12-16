package usersettingsutil_test

import (
	"errors"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_NewEventReminders: each kind of event takes its own listed
// reminders or none; anything else is ErrInvalid (#4850).
func TestDecode_NewEventReminders(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"newEventReminders":{"timed":15,"allDay":-540}}`))
	if err != nil {
		t.Fatal(err)
	}
	if r := s.NewEventReminders; r == nil || r.Timed == nil || *r.Timed != 15 || r.AllDay == nil || *r.AllDay != -540 {
		t.Errorf("NewEventReminders = %+v, want timed 15 and all-day -540", r)
	}

	none, err := usersettingsutil.Decode(strings.NewReader(`{"newEventReminders":{"timed":null,"allDay":null}}`))
	if err != nil {
		t.Fatal(err)
	}
	if r := none.NewEventReminders; r == nil || r.Timed != nil || r.AllDay != nil {
		t.Errorf("NewEventReminders = %+v, want chosen with no reminders", r)
	}

	unset, err := usersettingsutil.Decode(strings.NewReader(`{}`))
	if err != nil {
		t.Fatal(err)
	}
	if unset.NewEventReminders != nil {
		t.Errorf("NewEventReminders = %+v, want never chosen", unset.NewEventReminders)
	}

	for name, body := range map[string]string{
		"timed off the list":           `{"newEventReminders":{"timed":30,"allDay":null}}`,
		"timed negative":               `{"newEventReminders":{"timed":-540,"allDay":null}}`,
		"all-day off the list":         `{"newEventReminders":{"timed":60,"allDay":900}}`,
		"all-day given a timed choice": `{"newEventReminders":{"timed":60,"allDay":60}}`,
		"unknown field":                `{"newEventReminders":{"timed":60,"later":true}}`,
		"not minutes":                  `{"newEventReminders":{"timed":"1h"}}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
}
