package calendar

import (
	"net/http"
	"reflect"
	"strings"
	"testing"
)

const smallICal = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:a@example.com\r\n" +
	"DTSTART:20261012T150000Z\r\nDTEND:20261012T160000Z\r\nSUMMARY:Dentist\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"

func TestICalExport(t *testing.T) {
	engine, _ := newCalendarEngine(t)
	if w := do(engine, http.MethodPost, "/api/v1/calendar/events", vet); w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	w := do(engine, http.MethodGet, "/api/v1/calendar/ical", "")
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "text/calendar; charset=utf-8" {
		t.Fatalf("export = %d %q, want 200 text/calendar", w.Code, w.Header().Get("Content-Type"))
	}
	if !strings.Contains(w.Body.String(), "\r\nSUMMARY:Vet\r\n") {
		t.Errorf("export lacks the event's SUMMARY:\n%s", w.Body.String())
	}
}

func TestICalImport(t *testing.T) {
	engine, events := newCalendarEngine(t)
	w := do(engine, http.MethodPost, "/api/v1/calendar/ical", smallICal)
	if got := decode[ImportICalJSON](t, w); w.Code != http.StatusOK || got.Imported != 1 || got.Skipped != 0 ||
		!strings.Contains(w.Body.String(), `"leftOut":[]`) {
		t.Fatalf("import = %d %s, want 200 with one imported and an empty leftOut", w.Code, w.Body.String())
	}
	if !heard(events, 0) {
		t.Error("import published no calendar change")
	}
	w = do(engine, http.MethodGet, "/api/v1/calendar/events?from=2026-10-12T00:00:00Z&to=2026-10-13T00:00:00Z", "")
	if list := decode[EventListJSON](t, w); len(list.Events) != 1 || list.Events[0].Title != "Dentist" || !list.Events[0].Mine {
		t.Errorf("listed %+v, want the caller's imported event", list.Events)
	}

	for _, tc := range []struct {
		name string
		body string
		want int
	}{
		{"not iCalendar", "hello", http.StatusBadRequest},
		{"too large", "BEGIN:VCALENDAR\n" + strings.Repeat("x", maxICalBytes), http.StatusRequestEntityTooLarge},
	} {
		if w := do(engine, http.MethodPost, "/api/v1/calendar/ical", tc.body); w.Code != tc.want {
			t.Errorf("%s: import = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}
}

func TestICalImportSaysWhatItLeftOut(t *testing.T) {
	engine, _ := newCalendarEngine(t)
	body := "BEGIN:VCALENDAR\r\n" +
		"BEGIN:VEVENT\r\nUID:b@example.com\r\nDTSTART;VALUE=DATE:20261015\r\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=3TH\r\nSUMMARY:Autumn dinner\r\nEND:VEVENT\r\n" +
		"BEGIN:VEVENT\r\nUID:c@example.com\r\nSUMMARY:No start\r\nEND:VEVENT\r\n" +
		"BEGIN:VEVENT\r\nUID:d@example.com\r\nDTSTART:20261017T150000Z\r\nSTATUS:CANCELLED\r\nSUMMARY:Off\r\nEND:VEVENT\r\n" +
		"END:VCALENDAR\r\n"
	w := do(engine, http.MethodPost, "/api/v1/calendar/ical", body)
	got := decode[ImportICalJSON](t, w)
	dinner := "2026-10-15T00:00:00Z"
	want := ImportICalJSON{
		Skipped: 3, SkippedBy: ICalSkippedJSON{Repeat: 1, Cancelled: 1, Unreadable: 1},
		LeftOut: []LeftOutJSON{
			{Reason: "repeat", Title: "Autumn dinner", Start: &dinner, AllDay: true},
			{Reason: "unreadable", Title: "No start"},
		},
	}
	if w.Code != http.StatusOK || !reflect.DeepEqual(got, want) {
		t.Errorf("import = %d %+v, want %+v", w.Code, got, want)
	}
}
