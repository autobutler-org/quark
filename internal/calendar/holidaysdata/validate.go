package holidaysdata

import (
	"errors"
	"fmt"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// ErrInvalidSelection reports a household holiday selection that violates the
// embedded catalog's rules (unknown country, unknown subdivision, duplicates,
// unknown standalone calendar, or more than MaxCalendarHolidayCountries).
var ErrInvalidSelection = errors.New("invalid holiday selection")

// ValidateSelection checks and normalizes sel against the embedded catalog.
// Returns the normalized copy on success, or an error wrapping
// ErrInvalidSelection.
func ValidateSelection(sel settingsutil.CalendarHolidays) (settingsutil.CalendarHolidays, error) {
	cat, err := LoadCatalog()
	if err != nil {
		return settingsutil.CalendarHolidays{}, err
	}
	if len(sel.Countries) > settingsutil.MaxCalendarHolidayCountries {
		return settingsutil.CalendarHolidays{}, fmt.Errorf(
			"%w: choose at most %d countries",
			ErrInvalidSelection,
			settingsutil.MaxCalendarHolidayCountries,
		)
	}

	countryMap := make(map[string]Country, len(cat.Countries))
	for _, c := range cat.Countries {
		countryMap[c.Code] = c
	}
	calMap := make(map[string]CalendarOption, len(cat.Calendars))
	for _, cal := range cat.Calendars {
		calMap[cal.ID] = cal
	}

	type countryPair struct {
		code string
		sub  string
	}
	seenCountries := make(map[countryPair]struct{}, len(sel.Countries))
	normalizedCountries := make([]settingsutil.CalendarHolidayCountry, 0, len(sel.Countries))
	for _, item := range sel.Countries {
		code := strings.ToUpper(strings.TrimSpace(item.Code))
		country, ok := countryMap[code]
		if !ok {
			return settingsutil.CalendarHolidays{}, fmt.Errorf("%w: unknown country %q", ErrInvalidSelection, item.Code)
		}
		sub := strings.TrimSpace(item.Subdivision)
		if sub != "" {
			matched := ""
			for _, candidate := range country.Subdivisions {
				if candidate.Code == sub || strings.EqualFold(candidate.Code, sub) {
					matched = candidate.Code
					break
				}
			}
			if matched == "" {
				return settingsutil.CalendarHolidays{}, fmt.Errorf(
					"%w: unknown region %q for %s",
					ErrInvalidSelection,
					item.Subdivision,
					code,
				)
			}
			sub = matched
		}
		pair := countryPair{code: code, sub: sub}
		if _, dup := seenCountries[pair]; dup {
			return settingsutil.CalendarHolidays{}, fmt.Errorf("%w: duplicate country selection %s", ErrInvalidSelection, code)
		}
		seenCountries[pair] = struct{}{}
		normalizedCountries = append(normalizedCountries, settingsutil.CalendarHolidayCountry{
			Code:        code,
			Subdivision: sub,
			Observances: item.Observances,
		})
	}

	seenCalendars := make(map[string]struct{}, len(sel.Calendars))
	normalizedCalendars := make([]string, 0, len(sel.Calendars))
	for _, rawID := range sel.Calendars {
		id := strings.TrimSpace(rawID)
		if _, ok := calMap[id]; !ok {
			return settingsutil.CalendarHolidays{}, fmt.Errorf("%w: unknown calendar %q", ErrInvalidSelection, rawID)
		}
		if _, dup := seenCalendars[id]; dup {
			return settingsutil.CalendarHolidays{}, fmt.Errorf("%w: duplicate calendar %q", ErrInvalidSelection, id)
		}
		seenCalendars[id] = struct{}{}
		normalizedCalendars = append(normalizedCalendars, id)
	}

	return settingsutil.CalendarHolidays{
		Countries: normalizedCountries,
		Calendars: normalizedCalendars,
	}, nil
}
