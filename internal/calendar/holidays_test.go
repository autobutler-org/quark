// cspell:ignore Rosh Hashanah Fitr Adha Holi
package calendar

import (
	"bytes"
	"context"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar/holidaysdata"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestHolidaysCatalogAndValidation(t *testing.T) {
	store := NewHolidayStore()
	cat, err := store.Catalog()
	if err != nil {
		t.Fatalf("Catalog() error = %v", err)
	}
	if cat.FirstYear > 2024 || cat.LastYear < 2034 {
		t.Errorf("horizon = %d..%d, want at least 2024..2034", cat.FirstYear, cat.LastYear)
	}
	if len(cat.Countries) < 200 {
		t.Errorf("countries = %d, want full dataset (>=200)", len(cat.Countries))
	}

	normalized, err := holidaysdata.ValidateSelection(settingsutil.CalendarHolidays{
		Countries: []settingsutil.CalendarHolidayCountry{
			{Code: "us", Subdivision: "ca"},
			{Code: "GB", Subdivision: "SCT"},
		},
	})
	if err != nil {
		t.Fatalf("ValidateSelection valid input error = %v", err)
	}
	if normalized.Countries[0].Code != "US" || normalized.Countries[0].Subdivision != "CA" {
		t.Errorf("normalized[0] = %+v, want US/CA", normalized.Countries[0])
	}

	cases := []struct {
		name string
		sel  settingsutil.CalendarHolidays
	}{
		{
			name: "unknown country",
			sel: settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{{Code: "ZZ"}},
			},
		},
		{
			name: "unknown subdivision",
			sel: settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{{Code: "US", Subdivision: "NOPE"}},
			},
		},
		{
			name: "duplicate country and subdivision",
			sel: settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{
					{Code: "US", Subdivision: "CA"},
					{Code: "us", Subdivision: "CA"},
				},
			},
		},
		{
			name: "more than max countries",
			sel: settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{
					{Code: "US"}, {Code: "CA"}, {Code: "GB"}, {Code: "DE"}, {Code: "AU"}, {Code: "FR"},
				},
			},
		},
		{
			name: "unknown standalone calendar",
			sel: settingsutil.CalendarHolidays{
				Calendars: []string{"unknown_cal"},
			},
		},
	}
	for _, tc := range cases {
		if _, err := holidaysdata.ValidateSelection(tc.sel); err == nil {
			t.Errorf("%s: expected error, got nil", tc.name)
		}
	}
}

func TestHolidaysInRange_YearBoundarySubdivisionsAndMultiCountry(t *testing.T) {
	store := NewHolidayStore()

	// Empty selection yields nothing.
	if got := store.HolidaysInRange(
		settingsutil.CalendarHolidays{},
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2026, 12, 31, 0, 0, 0, 0, time.UTC),
	); len(got) != 0 {
		t.Fatalf("empty selection returned %d holidays, want 0", len(got))
	}

	// Year boundary: Dec 24, 2025 through Jan 3, 2026 for US.
	us := settingsutil.CalendarHolidays{
		Countries: []settingsutil.CalendarHolidayCountry{{Code: "US"}},
	}
	boundary := store.Provider(us).Occurrences(
		time.Date(2025, 12, 24, 0, 0, 0, 0, time.UTC),
		time.Date(2026, 1, 3, 0, 0, 0, 0, time.UTC),
	)
	hasXmas := false
	hasNYD := false
	for _, h := range boundary {
		if h.Date == "2025-12-25" && h.Title == "Christmas Day" {
			hasXmas = true
		}
		if h.Date == "2026-01-01" && h.Title == "New Year's Day" {
			hasNYD = true
		}
	}
	if !hasXmas || !hasNYD {
		t.Errorf("year boundary holidays = %+v, want Christmas 2025 and New Year's Day 2026", boundary)
	}

	// Leap year range (Feb 2024 / Feb 2028) does not error and returns expected holidays.
	leap := store.HolidaysInRange(
		us,
		time.Date(2024, 2, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2024, 3, 1, 0, 0, 0, 0, time.UTC),
	)
	if len(leap) == 0 {
		t.Error("expected US holidays in Feb 2024 (leap year)")
	}

	// Subdivision exclusion and addition: US-CA replaces Washington's Birthday
	// with Presidents' Day and adds Cesar Chavez Day.
	usCA := settingsutil.CalendarHolidays{
		Countries: []settingsutil.CalendarHolidayCountry{{Code: "US", Subdivision: "CA"}},
	}
	caHolidays := store.HolidaysInRange(
		usCA,
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC),
	)
	var sawPresidents, sawWashington, sawCesar bool
	for _, h := range caHolidays {
		switch h.Title {
		case "Presidents' Day":
			sawPresidents = true
			if !strings.Contains(h.Source, "California") {
				t.Errorf("Presidents' Day source = %q, want California", h.Source)
			}
		case "Washington's Birthday":
			sawWashington = true
		case "Cesar Chavez Day":
			sawCesar = true
		}
	}
	if !sawPresidents || !sawCesar || sawWashington {
		t.Errorf("US-CA flags: presidents=%v cesar=%v washington=%v; want true, true, false",
			sawPresidents, sawCesar, sawWashington)
	}

	// GB-SCT vs GB-ENG regional differences.
	gbSCT := store.HolidaysInRange(
		settingsutil.CalendarHolidays{
			Countries: []settingsutil.CalendarHolidayCountry{{Code: "GB", Subdivision: "SCT"}},
		},
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2026, 5, 1, 0, 0, 0, 0, time.UTC),
	)
	var sawJan2, sawEasterMon bool
	for _, h := range gbSCT {
		if h.Date == "2026-01-02" {
			sawJan2 = true
		}
		if h.Title == "Easter Monday" {
			sawEasterMon = true
		}
	}
	if !sawJan2 || sawEasterMon {
		t.Errorf("GB-SCT jan2=%v easterMonday=%v; want true, false", sawJan2, sawEasterMon)
	}

	// Multi-country merging: US + CA merges New Year's Day (Jan 1) and keeps
	// both Thanksgiving Days with distinct country sources.
	usAndCA := settingsutil.CalendarHolidays{
		Countries: []settingsutil.CalendarHolidayCountry{
			{Code: "US"},
			{Code: "CA", Subdivision: "ON"},
		},
	}
	multi := store.HolidaysInRange(
		usAndCA,
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC),
	)
	nydCount := 0
	thanksgivingCount := 0
	for _, h := range multi {
		if h.Date == "2026-01-01" && h.Title == "New Year's Day" {
			nydCount++
			if !strings.Contains(h.Source, "United States") || !strings.Contains(h.Source, "Canada") {
				t.Errorf("merged New Year's Day source = %q, want both countries", h.Source)
			}
		}
		if h.Title == "Thanksgiving Day" {
			thanksgivingCount++
		}
	}
	if nydCount != 1 {
		t.Errorf("New Year's Day occurrences = %d, want 1 merged entry", nydCount)
	}
	if thanksgivingCount != 2 {
		t.Errorf("Thanksgiving Day occurrences = %d, want 2 (CA Oct + US Nov)", thanksgivingCount)
	}

	// Out-of-horizon dates return empty without error.
	if got := store.HolidaysInRange(
		us,
		time.Date(2036, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2036, 12, 31, 0, 0, 0, 0, time.UTC),
	); len(got) != 0 {
		t.Errorf("2036 holidays = %d, want 0 (out of horizon)", len(got))
	}
}

func TestHolidaysHTTP_EndpointsSearchAndInvariants(t *testing.T) {
	database := dbtest.NewDB(t)
	store := settingsutil.NewStore(database.Queries)
	member := testkit.CreateUser(t, database, "member")
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: member.ID}),
		testkit.WithSession("", "tok"),
		testkit.WithRouter(NewRouter(Deps{Database: database, Settings: store})),
	)

	// Catalog endpoint returns countries and horizon.
	w := do(engine, http.MethodGet, "/api/v0/calendar/holidays/catalog", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET catalog = %d %s, want 200", w.Code, w.Body.String())
	}
	cat := decode[HolidayCatalogJSON](t, w)
	if len(cat.Countries) < 200 || cat.LastYear < 2034 {
		t.Fatalf("unexpected catalog: %d countries, horizon %d..%d", len(cat.Countries), cat.FirstYear, cat.LastYear)
	}

	// Range endpoint returns empty when disabled.
	w = do(engine, http.MethodGet, "/api/v0/calendar/holidays?from=2026-11-01T00:00:00Z&to=2026-12-01T00:00:00Z", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET holidays disabled = %d %s, want 200", w.Code, w.Body.String())
	}
	if list := decode[HolidayListJSON](t, w); len(list.Holidays) != 0 {
		t.Errorf("holidays while disabled = %+v, want empty", list.Holidays)
	}

	// Range validation: inverted and >400 days return 400.
	if w := do(engine, http.MethodGet, "/api/v0/calendar/holidays?from=2026-12-01&to=2026-11-01", ""); w.Code != http.StatusBadRequest {
		t.Errorf("inverted range = %d, want 400", w.Code)
	}
	if w := do(engine, http.MethodGet, "/api/v0/calendar/holidays?from=2026-01-01&to=2027-06-01", ""); w.Code != http.StatusBadRequest {
		t.Errorf(">400-day range = %d, want 400", w.Code)
	}

	// Enable US holidays in household settings.
	if err := store.SetCalendarHolidays(settingsutil.CalendarHolidays{
		Countries: []settingsutil.CalendarHolidayCountry{{Code: "US"}},
	}); err != nil {
		t.Fatalf("SetCalendarHolidays: %v", err)
	}

	// Range endpoint returns Thanksgiving Day in Nov 2026.
	w = do(engine, http.MethodGet, "/api/v0/calendar/holidays?from=2026-11-01&to=2026-12-01", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET holidays enabled = %d %s, want 200", w.Code, w.Body.String())
	}
	list := decode[HolidayListJSON](t, w)
	foundThanksgiving := false
	for _, h := range list.Holidays {
		if h.Date == "2026-11-26" && h.Title == "Thanksgiving Day" && h.Source == "United States" && h.Category == "public" {
			foundThanksgiving = true
		}
	}
	if !foundThanksgiving {
		t.Errorf("Nov 2026 holidays = %+v, want Thanksgiving Day on 2026-11-26", list.Holidays)
	}

	// Search returns matching holiday in additive `holidays` field.
	w = do(engine, http.MethodGet, "/api/v0/calendar/events/search?q=thanksgiving", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET search = %d %s, want 200", w.Code, w.Body.String())
	}
	searchRes := decode[SearchResultsJSON](t, w)
	if len(searchRes.Results) != 0 {
		t.Errorf("event results = %+v, want 0", searchRes.Results)
	}
	if len(searchRes.Holidays) != 1 || searchRes.Holidays[0].Title != "Thanksgiving Day" {
		t.Errorf("holiday search results = %+v, want Thanksgiving Day", searchRes.Holidays)
	}

	// Setting hideHolidays for the caller suppresses holiday search results.
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries:  database.Queries,
		UserID:   member.ID,
		Settings: usersettingsutil.Settings{HideHolidays: true},
	}); err != nil {
		t.Fatalf("save hideHolidays: %v", err)
	}
	w = do(engine, http.MethodGet, "/api/v0/calendar/events/search?q=thanksgiving", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET search hidden = %d %s, want 200", w.Code, w.Body.String())
	}
	if hiddenRes := decode[SearchResultsJSON](t, w); len(hiddenRes.Holidays) != 0 {
		t.Errorf("holiday search results while hidden = %+v, want empty", hiddenRes.Holidays)
	}

	// Core read-only invariants: holidays never appear in events, deleted events,
	// iCalendar export, or reminders.
	w = do(engine, http.MethodGet, "/api/v0/calendar/events?from=2026-11-01T00:00:00Z&to=2026-12-01T00:00:00Z", "")
	if evs := decode[EventListJSON](t, w); len(evs.Events) != 0 {
		t.Errorf("GET /calendar/events returned %d events, want 0", len(evs.Events))
	}
	w = do(engine, http.MethodGet, "/api/v0/calendar/events/deleted", "")
	if del := decode[DeletedEventListJSON](t, w); len(del.Events) != 0 {
		t.Errorf("GET /calendar/events/deleted returned %d events, want 0", len(del.Events))
	}
	var ics bytes.Buffer
	if _, err := ExportICal(context.Background(), ExportICalParams{
		Queries:  database.Queries,
		Writer:   &ics,
		ViewerID: member.ID,
	}); err != nil {
		t.Fatalf("ExportICal: %v", err)
	}
	if strings.Contains(ics.String(), "Thanksgiving") {
		t.Error("ExportICal included a public holiday")
	}
	rem, err := ListReminders(context.Background(), ListRemindersParams{
		Queries:  database.Queries,
		From:     time.Date(2026, 11, 25, 0, 0, 0, 0, time.UTC),
		To:       time.Date(2026, 11, 28, 0, 0, 0, 0, time.UTC),
		ViewerID: member.ID,
	})
	if err != nil {
		t.Fatalf("ListReminders: %v", err)
	}
	if len(rem) != 0 {
		t.Errorf("ListReminders returned %+v, want 0", rem)
	}
}

func TestHolidaysDataset_EveryCountryRegionAndCalendarLoadsWithoutDuplicates(t *testing.T) {
	store := NewHolidayStore()
	cat, err := store.Catalog()
	if err != nil {
		t.Fatalf("Catalog() error = %v", err)
	}
	if len(cat.Calendars) != 6 {
		t.Fatalf("calendars = %d, want 6", len(cat.Calendars))
	}

	from := time.Date(cat.FirstYear, 1, 1, 0, 0, 0, 0, time.UTC)
	to := time.Date(cat.LastYear+1, 1, 1, 0, 0, 0, 0, time.UTC)

	checkNoDuplicates := func(label string, items []Holiday) {
		t.Helper()
		type dateTitle struct {
			date  string
			title string
		}
		seen := make(map[dateTitle]struct{}, len(items))
		for _, h := range items {
			parsed, err := time.Parse("2006-01-02", h.Date)
			if err != nil {
				t.Errorf("%s: invalid date %q for %q: %v", label, h.Date, h.Title, err)
				continue
			}
			if parsed.Year() < cat.FirstYear || parsed.Year() > cat.LastYear {
				t.Errorf("%s: date %q outside %d..%d", label, h.Date, cat.FirstYear, cat.LastYear)
			}
			if strings.TrimSpace(h.Title) == "" {
				t.Errorf("%s: empty title on %s", label, h.Date)
			}
			key := dateTitle{date: h.Date, title: h.Title}
			if _, dup := seen[key]; dup {
				t.Errorf("%s: duplicate holiday on %s: %q", label, h.Date, h.Title)
			}
			seen[key] = struct{}{}
		}
	}

	countriesWithObservances := 0
	for _, country := range cat.Countries {
		if country.HasObservances {
			countriesWithObservances++
		}
		// Verify national file opens and decompresses cleanly.
		if _, err := store.loadCountry(country.Code); err != nil {
			t.Errorf("loadCountry(%s) error = %v", country.Code, err)
			continue
		}
		pub := store.HolidaysInRange(settingsutil.CalendarHolidays{
			Countries: []settingsutil.CalendarHolidayCountry{{Code: country.Code}},
		}, from, to)
		checkNoDuplicates(country.Code+"/public", pub)

		grewObservances := false
		if country.HasObservances {
			withObs := store.HolidaysInRange(settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{{Code: country.Code, Observances: true}},
			}, from, to)
			checkNoDuplicates(country.Code+"/observances", withObs)
			if len(withObs) > len(pub) {
				grewObservances = true
			}
		}

		for _, sub := range country.Subdivisions {
			subPub := store.HolidaysInRange(settingsutil.CalendarHolidays{
				Countries: []settingsutil.CalendarHolidayCountry{
					{Code: country.Code, Subdivision: sub.Code},
				},
			}, from, to)
			checkNoDuplicates(country.Code+"-"+sub.Code+"/public", subPub)

			if country.HasObservances {
				subObs := store.HolidaysInRange(settingsutil.CalendarHolidays{
					Countries: []settingsutil.CalendarHolidayCountry{
						{Code: country.Code, Subdivision: sub.Code, Observances: true},
					},
				}, from, to)
				checkNoDuplicates(country.Code+"-"+sub.Code+"/observances", subObs)
				if len(subObs) > len(subPub) {
					grewObservances = true
				}
			}
		}
		if country.HasObservances && !grewObservances {
			t.Errorf("%s marked hasObservances=true, but neither national nor any subdivision added observances", country.Code)
		}
	}
	if countriesWithObservances < 20 {
		t.Errorf("countriesWithObservances = %d, want >=20", countriesWithObservances)
	}

	for _, cal := range cat.Calendars {
		if _, err := store.loadCalendar(cal.ID); err != nil {
			t.Errorf("loadCalendar(%s) error = %v", cal.ID, err)
			continue
		}
		items := store.HolidaysInRange(settingsutil.CalendarHolidays{
			Calendars: []string{cal.ID},
		}, from, to)
		if len(items) == 0 {
			t.Errorf("calendar %s returned 0 items", cal.ID)
			continue
		}
		checkNoDuplicates("calendar/"+cal.ID, items)

		yearsSeen := make(map[int]bool)
		for _, h := range items {
			parsed, _ := time.Parse("2006-01-02", h.Date)
			yearsSeen[parsed.Year()] = true
			if h.Category != HolidayCategoryObservance {
				t.Errorf("calendar %s item %q has category %q, want observance", cal.ID, h.Title, h.Category)
			}
			if h.Source != cal.Name {
				t.Errorf("calendar %s item %q has source %q, want %q", cal.ID, h.Title, h.Source, cal.Name)
			}
			if cal.ID == "islamic" && h.LunarNote == "" {
				t.Errorf("islamic calendar item %q missing LunarNote", h.Title)
			}
		}
		for year := cat.FirstYear; year <= cat.LastYear; year++ {
			if !yearsSeen[year] {
				t.Errorf("calendar %s has no entries in year %d", cal.ID, year)
			}
		}
	}
}

func TestHolidaysDataset_KnownMovingDatesLeapYearsAndObservances(t *testing.T) {
	store := NewHolidayStore()

	hasDate := func(items []Holiday, date, title string) bool {
		for _, h := range items {
			if h.Date == date && h.Title == title {
				return true
			}
		}
		return false
	}

	from := time.Date(2024, 1, 1, 0, 0, 0, 0, time.UTC)
	to := time.Date(2029, 1, 1, 0, 0, 0, 0, time.UTC)

	// Table of known moving dates across 2024-2028 (including 2024 and 2028 leap years).
	movingCases := []struct {
		name  string
		sel   settingsutil.CalendarHolidays
		title string
		dates []string
	}{
		{
			name:  "Western Easter Sunday",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"christian_western"}},
			title: "Easter Sunday",
			dates: []string{"2024-03-31", "2025-04-20", "2026-04-05", "2027-03-28", "2028-04-16"},
		},
		{
			name:  "Western Good Friday",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"christian_western"}},
			title: "Good Friday",
			dates: []string{"2024-03-29", "2025-04-18", "2026-04-03", "2027-03-26", "2028-04-14"},
		},
		{
			name:  "Orthodox Easter Sunday",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"christian_orthodox"}},
			title: "Orthodox Easter Sunday",
			dates: []string{"2024-05-05", "2025-04-20", "2026-04-12", "2027-05-02", "2028-04-16"},
		},
		{
			name:  "Jewish Rosh Hashanah",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"jewish"}},
			title: "Rosh Hashanah",
			dates: []string{"2024-10-03", "2025-09-23", "2026-09-12"},
		},
		{
			name:  "Jewish Yom Kippur",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"jewish"}},
			title: "Yom Kippur",
			dates: []string{"2024-10-12", "2025-10-02", "2026-09-21"},
		},
		{
			name:  "Jewish Passover",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"jewish"}},
			title: "Passover",
			dates: []string{"2024-04-23", "2025-04-13", "2026-04-02"},
		},
		{
			name:  "Islamic Ramadan Start",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"islamic"}},
			title: "Ramadan Start",
			dates: []string{"2024-03-11", "2025-03-01", "2026-02-18"},
		},
		{
			name:  "Islamic Eid al-Fitr",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"islamic"}},
			title: "Eid al-Fitr",
			dates: []string{"2024-04-10", "2025-03-30", "2026-03-20"},
		},
		{
			name:  "Islamic Eid al-Adha",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"islamic"}},
			title: "Eid al-Adha",
			dates: []string{"2024-06-16", "2025-06-06", "2026-05-27"},
		},
		{
			name:  "Hindu Diwali",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"hindu"}},
			title: "Diwali",
			dates: []string{"2024-10-31", "2025-10-20", "2026-11-08", "2027-10-29", "2028-10-17"},
		},
		{
			name:  "Hindu Holi",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"hindu"}},
			title: "Holi",
			dates: []string{"2024-03-25", "2025-03-14", "2026-03-04"},
		},
		{
			name:  "Lunar New Year",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"lunar_chinese"}},
			title: "Lunar New Year",
			dates: []string{"2024-02-10", "2025-01-29", "2026-02-17", "2027-02-06", "2028-01-26"},
		},
		{
			name:  "Mid-Autumn Festival",
			sel:   settingsutil.CalendarHolidays{Calendars: []string{"lunar_chinese"}},
			title: "Mid-Autumn Festival",
			dates: []string{"2024-09-17", "2025-10-06", "2026-09-25"},
		},
		{
			name:  "US Thanksgiving Day (4th Thursday of Nov)",
			sel:   settingsutil.CalendarHolidays{Countries: []settingsutil.CalendarHolidayCountry{{Code: "US"}}},
			title: "Thanksgiving Day",
			dates: []string{"2024-11-28", "2025-11-27", "2026-11-26", "2027-11-25", "2028-11-23"},
		},
		{
			name:  "Canada (Ontario) Thanksgiving Day (2nd Monday of Oct)",
			sel:   settingsutil.CalendarHolidays{Countries: []settingsutil.CalendarHolidayCountry{{Code: "CA", Subdivision: "ON"}}},
			title: "Thanksgiving Day",
			dates: []string{"2024-10-14", "2025-10-13", "2026-10-12"},
		},
	}

	for _, tc := range movingCases {
		items := store.HolidaysInRange(tc.sel, from, to)
		for _, wantDate := range tc.dates {
			if !hasDate(items, wantDate, tc.title) {
				t.Errorf("%s: missing %q on %s", tc.name, tc.title, wantDate)
			}
		}
	}

	// Leap-year Feb 29 date boundary: requesting Feb 29, 2024 through Mar 1, 2024 works cleanly.
	leapDay := store.HolidaysInRange(
		settingsutil.CalendarHolidays{Calendars: []string{"islamic"}},
		time.Date(2024, 2, 29, 0, 0, 0, 0, time.UTC),
		time.Date(2024, 3, 12, 0, 0, 0, 0, time.UTC),
	)
	if !hasDate(leapDay, "2024-03-11", "Ramadan Start") {
		t.Errorf("leap-year window missing Ramadan Start 2024-03-11: %+v", leapDay)
	}

	// Country observances toggle: US off excludes Valentine's Day & Halloween; on includes them as observance.
	usPubOnly := store.HolidaysInRange(
		settingsutil.CalendarHolidays{
			Countries: []settingsutil.CalendarHolidayCountry{{Code: "US", Observances: false}},
		},
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC),
	)
	if hasDate(usPubOnly, "2026-02-14", "Valentine's Day") || hasDate(usPubOnly, "2026-10-31", "Halloween") {
		t.Error("US with observances=false should omit Valentine's Day and Halloween")
	}

	usWithObs := store.HolidaysInRange(
		settingsutil.CalendarHolidays{
			Countries: []settingsutil.CalendarHolidayCountry{{Code: "US", Observances: true}},
		},
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC),
	)
	if !hasDate(usWithObs, "2026-02-14", "Valentine's Day") || !hasDate(usWithObs, "2026-10-31", "Halloween") {
		t.Error("US with observances=true should include Valentine's Day and Halloween")
	}

	// Merging US + Christian (Western) on Dec 25 deduplicates Christmas Day and keeps category=public.
	merged := store.HolidaysInRange(
		settingsutil.CalendarHolidays{
			Countries: []settingsutil.CalendarHolidayCountry{{Code: "US"}},
			Calendars: []string{"christian_western"},
		},
		time.Date(2026, 12, 24, 0, 0, 0, 0, time.UTC),
		time.Date(2026, 12, 26, 0, 0, 0, 0, time.UTC),
	)
	xmasCount := 0
	for _, h := range merged {
		if h.Date == "2026-12-25" && h.Title == "Christmas Day" {
			xmasCount++
			if h.Category != HolidayCategoryPublic {
				t.Errorf("merged Christmas Day category = %q, want public", h.Category)
			}
			if !strings.Contains(h.Source, "United States") || !strings.Contains(h.Source, "Christian (Western)") {
				t.Errorf("merged Christmas Day source = %q, want both sources", h.Source)
			}
		}
	}
	if xmasCount != 1 {
		t.Errorf("Christmas Day count = %d, want 1 merged entry", xmasCount)
	}

	// Search finds religious calendar holidays by name and preserves LunarNote.
	now := time.Date(2026, 1, 15, 0, 0, 0, 0, time.UTC)
	hits := store.SearchHolidays(
		settingsutil.CalendarHolidays{Calendars: []string{"islamic", "hindu", "jewish"}},
		"ramadan",
		now,
		MaxHolidaySearchResults,
	)
	if len(hits) != 1 || hits[0].Title != "Ramadan Start" || hits[0].NextOccurrence == nil || *hits[0].NextOccurrence != "2026-02-18" || hits[0].LunarNote == "" {
		t.Errorf("SearchHolidays('ramadan') = %+v, want Ramadan Start on 2026-02-18 with LunarNote", hits)
	}
	diwaliHits := store.SearchHolidays(
		settingsutil.CalendarHolidays{Calendars: []string{"islamic", "hindu", "jewish"}},
		"diwali",
		now,
		MaxHolidaySearchResults,
	)
	if len(diwaliHits) != 1 || diwaliHits[0].Title != "Diwali" || diwaliHits[0].NextOccurrence == nil || *diwaliHits[0].NextOccurrence != "2026-11-08" {
		t.Errorf("SearchHolidays('diwali') = %+v, want Diwali on 2026-11-08", diwaliHits)
	}
}
