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
