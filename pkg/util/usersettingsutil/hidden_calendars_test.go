package usersettingsutil_test

import (
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_HiddenCalendars: a list of distinct positive calendar ids is
// kept; anything else is ErrInvalid (#4885).
func TestDecode_HiddenCalendars(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"hiddenCalendars":[3,7]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(s.HiddenCalendars, []int64{3, 7}) {
		t.Errorf("HiddenCalendars = %v, want [3 7]", s.HiddenCalendars)
	}

	for name, body := range map[string]string{
		"zero":     `{"hiddenCalendars":[0]}`,
		"negative": `{"hiddenCalendars":[-2]}`,
		"repeated": `{"hiddenCalendars":[4,4]}`,
		"not ids":  `{"hiddenCalendars":["school"]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}

	many := make([]int64, usersettingsutil.MaxHiddenCalendars+1)
	for i := range many {
		many[i] = int64(i + 1)
	}
	if err := (usersettingsutil.Settings{HiddenCalendars: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many: err = %v, want ErrInvalid", err)
	}
}
