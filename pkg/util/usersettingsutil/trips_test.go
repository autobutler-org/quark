package usersettingsutil_test

import (
	"errors"
	"fmt"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_TripHomeAndOverrides: a home on the globe with a sane radius and
// overrides keyed by day are kept; anything else is ErrInvalid (#4187).
func TestDecode_TripHomeAndOverrides(t *testing.T) {
	ok := `{"tripHome":{"lat":55.95,"lon":-3.19,"radiusKm":50},"tripOverrides":{"2025-06-12":{"name":"Lisbon","hidden":true}}}`
	s, err := usersettingsutil.Decode(strings.NewReader(ok))
	if err != nil {
		t.Fatal(err)
	}
	if s.TripHome == nil || s.TripHome.RadiusKm != 50 || s.TripOverrides["2025-06-12"].Name != "Lisbon" {
		t.Errorf("decoded = %+v", s)
	}

	many := map[string]usersettingsutil.TripOverride{}
	for i := range usersettingsutil.MaxTripOverrides + 1 {
		many[fmt.Sprintf("%04d-01-01", 1000+i)] = usersettingsutil.TripOverride{Hidden: true}
	}
	for name, body := range map[string]string{
		"latitude off the globe": `{"tripHome":{"lat":91,"lon":0,"radiusKm":50}}`,
		"zero radius":            `{"tripHome":{"lat":1,"lon":1,"radiusKm":0}}`,
		"radius too wide":        `{"tripHome":{"lat":1,"lon":1,"radiusKm":2001}}`,
		"id not a day":           `{"tripOverrides":{"lisbon":{"hidden":true}}}`,
		"name too long":          `{"tripOverrides":{"2025-06-12":{"name":"` + strings.Repeat("a", usersettingsutil.MaxTripNameBytes+1) + `"}}}`,
		"control character":      `{"tripOverrides":{"2025-06-12":{"name":"a\nb"}}}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
	if err := (usersettingsutil.Settings{TripOverrides: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many overrides: err = %v, want ErrInvalid", err)
	}
}
