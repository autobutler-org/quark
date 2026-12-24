package settingsutil

// CalendarHolidaysKey is the settings table key holding the household's public
// holiday selection (#4887).
const CalendarHolidaysKey = "calendar.holidays"

// MaxCalendarHolidayCountries is the maximum number of countries a household
// may turn on at once (#4887).
const MaxCalendarHolidayCountries = 5

// CalendarHolidayCountry is one country (with an optional state, province, or
// region) enabled for the household's calendar holiday layer.
type CalendarHolidayCountry struct {
	// Code is the ISO 3166-1 alpha-2 country code (e.g. "US", "GB", "CA").
	Code string `json:"code"`
	// Subdivision is an optional ISO 3166-2 subdivision suffix (e.g. "CA",
	// "SCT", "ON"), or empty for national holidays only.
	Subdivision string `json:"subdivision,omitempty"`
	// Observances includes non-public cultural observances when supported.
	Observances bool `json:"observances,omitempty"`
}

// CalendarHolidays holds the household's enabled public holiday countries and
// optional standalone calendars (#4887). Unset or empty means holidays are off.
type CalendarHolidays struct {
	Countries []CalendarHolidayCountry `json:"countries"`
	Calendars []string                 `json:"calendars,omitempty"`
}

// Enabled reports whether at least one country or standalone calendar is turned
// on for the household.
func (c CalendarHolidays) Enabled() bool {
	return len(c.Countries) > 0 || len(c.Calendars) > 0
}

// GetCalendarHolidays returns the household's holiday selection. Unset or
// unreadable settings return an empty selection (holidays off).
func (s *Store) GetCalendarHolidays() CalendarHolidays {
	if s == nil {
		return CalendarHolidays{Countries: []CalendarHolidayCountry{}, Calendars: []string{}}
	}
	loaded, err := s.Load()
	if err != nil || loaded.CalendarHolidays == nil {
		return CalendarHolidays{Countries: []CalendarHolidayCountry{}, Calendars: []string{}}
	}
	out := CalendarHolidays{
		Countries: make([]CalendarHolidayCountry, len(loaded.CalendarHolidays.Countries)),
		Calendars: make([]string, len(loaded.CalendarHolidays.Calendars)),
	}
	copy(out.Countries, loaded.CalendarHolidays.Countries)
	copy(out.Calendars, loaded.CalendarHolidays.Calendars)
	return out
}

// SetCalendarHolidays persists the household's holiday selection in one
// settings row. Callers validate country, subdivision, and calendar codes
// against the embedded catalog before saving.
func (s *Store) SetCalendarHolidays(cfg CalendarHolidays) error {
	if cfg.Countries == nil {
		cfg.Countries = []CalendarHolidayCountry{}
	}
	return s.set(CalendarHolidaysKey, cfg)
}
