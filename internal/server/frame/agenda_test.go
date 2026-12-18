package frame_test

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"
)

// runNode runs script with node in America/Los_Angeles, so dates and wall-clock times do not depend on the machine,
// and decodes what it writes into got.
func runNode(t *testing.T, script string, got any) {
	t.Helper()
	runNodeInZone(t, "America/Los_Angeles", script, got)
}

// runNodeInZone runs script with node in the given IANA time zone and decodes what it writes into got.
func runNodeInZone(t *testing.T, tz, script string, got any) {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	cmd := exec.Command(node, "-e", script)
	cmd.Env = append(os.Environ(), "TZ="+tz)
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	if err := json.Unmarshal(out, got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
}

// fakeDocument is a stand-in for the browser's document, enough for frame.js and agenda.js: elements are made on
// first use, and an element's text is its textContent or its children's.
const fakeDocument = `
const els = {};
const node = () => ({ style: {}, children: [], hidden: true, focus() {}, removeAttribute() {},
  appendChild(c) { this.children.push(c); }, set innerHTML(_) { this.children = []; } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ textContent: text }),
  documentElement: {},
};
const text = (n) => (n.textContent || n.children.map(text).join(' | ')).replace(/\s/g, ' ');
const items = (id) => els[id].children.map(text);
`

// Today's and tomorrow's events are the person's own, expanded the way the app expands them (#4719): a weekly series
// keeps its wall-clock time across a daylight saving change, a skipped start and the days after a last date are left
// out, an all-day event falls on its own date, an event that began yesterday says when it ends, and what already
// ended today is gone. A housemate's event never shows.
func TestAgendaShowsTodayAndTomorrow(t *testing.T) {
	var got struct{ Today, Tomorrow, Leap []string }
	runNode(t, fakeDocument+`
const agenda = require('./assets/agenda.js');
const ev = (title, start, end, more) => Object.assign({ id: title.length, title, start, end, allDay: false, repeat: 'none', mine: true }, more);
const events = [
  ev('Dentist', '2026-12-14T17:00:00Z', '2026-12-14T17:30:00Z'),
  ev('Overnight shift', '2026-12-14T04:00:00Z', '2026-12-14T19:00:00Z'),
  ev('Rent', '2026-01-14T00:00:00Z', '2026-01-15T00:00:00Z', { allDay: true, repeat: 'monthly' }),
  ev('Lunch walk', '2026-12-01T20:00:00Z', '2026-12-01T20:30:00Z', { repeat: 'daily', excludedStarts: ['2026-12-15T20:00:00Z'] }),
  ev('Book club', '2026-10-27T01:00:00Z', '2026-10-27T02:00:00Z', { repeat: 'weekly', location: 'Library' }),
  ev('Physio', '2026-12-10T23:00:00Z', '2026-12-11T00:00:00Z', { repeat: 'daily', repeatUntil: '2026-12-14T00:00:00Z' }),
  ev('Party', '2026-12-15T03:00:00Z', '2026-12-15T05:00:00Z', { mine: false }),
  ev('Trip', '2026-12-15T00:00:00Z', '2026-12-16T00:00:00Z', { allDay: true, location: 'Tahoe' }),
];
agenda.show(document, events, new Date(2026, 11, 14, 10, 0));
const leap = agenda.occurrences([ev('Rent', '2026-01-30T18:00:00Z', '2026-01-30T19:00:00Z', { repeat: 'monthly' })],
  new Date(2026, 1, 1), new Date(2026, 3, 1)).map((o) => o.start.toDateString());
process.stdout.write(JSON.stringify({ today: items('today'), tomorrow: items('tomorrow'), leap }));`, &got)

	want := struct{ Today, Tomorrow, Leap []string }{
		Today: []string{
			"Until 11:00 AM | Overnight shift",
			"All day | Rent",
			"12:00 PM | Lunch walk",
			"3:00 PM | Physio",
			"6:00 PM | Book club | Library",
		},
		// Book club is on Mondays, so not tomorrow; nor is the walk it skips, or Physio after its last date.
		Tomorrow: []string{"All day | Trip | Tahoe"},
		Leap:     []string{"Mon Mar 30 2026"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("agenda =\n%#v\nwant\n%#v", got, want)
	}
}

// A day with nothing on it says so rather than leaving an empty column.
func TestAgendaSaysWhenNothingIsPlanned(t *testing.T) {
	var got []string
	runNode(t, fakeDocument+`
require('./assets/agenda.js').show(document, [], new Date(2026, 11, 14, 10, 0));
process.stdout.write(JSON.stringify(items('today').concat(items('tomorrow'))));`, &got)
	if want := []string{"Nothing planned", "Nothing planned"}; !reflect.DeepEqual(got, want) {
		t.Errorf("empty agenda = %q, want %q", got, want)
	}
}

// An event with a repeat rule this build does not understand still shows on its first date alone (#4815).
func TestAgendaShowsUnknownRepeatOnFirstDate(t *testing.T) {
	var got []string
	runNodeInZone(t, "UTC", `
const agenda = require('./assets/agenda.js');
const events = [
  { id: 1, title: 'Hourly check', start: '2026-09-10T09:00:00Z', end: '2026-09-10T10:00:00Z', allDay: false, repeat: 'hourly' },
  { id: 2, title: 'Future monthly', start: '2026-09-11T09:00:00Z', end: '2026-09-11T10:00:00Z', allDay: false, repeat: 'monthly', repeatMonthlyBy: 'business_day' },
];
const out = agenda.occurrences(events, new Date('2026-09-01T00:00:00Z'), new Date('2026-10-01T00:00:00Z'));
process.stdout.write(JSON.stringify(out.map((o) => o.title + '@' + o.start.toISOString().replace(/\.000Z$/, 'Z'))));`, &got)
	want := []string{"Hourly check@2026-09-10T09:00:00Z", "Future monthly@2026-09-11T09:00:00Z"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("unknown repeats = %v, want %v", got, want)
	}
}

// Birthdays and anniversaries show age or years count when a starting year was
// given, and keep the plain title when omitted (1604) or on the first year (#4820).
func TestAgendaFormatsBirthdayAndAnniversaryAge(t *testing.T) {
	var got []string
	runNodeInZone(t, "UTC", `
const agenda = require('./assets/agenda.js');
const ev = (id, title, start, end, kind) => ({ id, title, start, end, allDay: true, repeat: 'yearly', kind, mine: true });
const events = [
  ev(1, "Ada's birthday", '2018-02-28T00:00:00Z', '2018-03-01T00:00:00Z', 'birthday'),
  ev(2, "Robin's birthday", '1604-02-29T00:00:00Z', '1604-03-01T00:00:00Z', 'birthday'),
  ev(3, "Leap's birthday", '2020-02-29T00:00:00Z', '2020-03-01T00:00:00Z', 'birthday'),
  ev(4, "Sam and Lee's anniversary", '1986-02-28T00:00:00Z', '1986-03-01T00:00:00Z', 'anniversary'),
  ev(5, "Jo and Pat's anniversary", '2025-02-28T00:00:00Z', '2025-03-01T00:00:00Z', 'anniversary'),
  ev(6, "Baby's birthday", '2026-02-28T00:00:00Z', '2026-03-01T00:00:00Z', 'birthday'),
  ev(7, "Ada's birthday", '2018-02-28T00:00:00Z', '2018-03-01T00:00:00Z', ''),
];
const out = agenda.occurrences(events, new Date('2026-02-28T00:00:00Z'), new Date('2026-03-01T00:00:00Z'));
process.stdout.write(JSON.stringify(out.map((o) => o.title)));`, &got)
	want := []string{
		"Ada turns 8",
		"Robin's birthday",
		"Leap turns 6",
		"Sam and Lee, 40 years",
		"Jo and Pat, 1 year",
		"Baby's birthday",
		"Ada's birthday",
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("titles = %v, want %v", got, want)
	}
}

// calendarScreen loads the page at the given hour for a person who picked Calendar, with agenda.js already loaded,
// and reports what the screen shows and which addresses it asked for.
func calendarScreen(t *testing.T, hour int) (got struct {
	Class                       string
	Agenda, Clock, MenuCalendar bool
	Today                       []string
	Asked                       []string
}) {
	t.Helper()
	script := fakeDocument + `
const RealDate = Date;
global.Date = class extends RealDate { constructor(...a) { if (a.length) { super(...a); } else { super(2026, 11, 14, HOUR, 30); } } };
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }], who: 1, album1: { id: 5, name: 'Home' }, mode1: 'calendar' });
const asked = [];
global.window = {
  document,
  location: { search: '' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url, init) => {
    asked.push(url.split('?')[0] + ' ' + init.headers.Authorization);
    const body = url.indexOf('/calendar/events') > 0 ?
      { events: [{ id: 1, title: 'Book club', start: '2026-12-15T02:00:00Z', end: '2026-12-15T03:00:00Z', repeat: 'none', mine: true }] } : {};
    return Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.window.QuarkAgenda = require('./assets/agenda.js');
global.document = document;
require('./assets/frame.js');
setTimeout(() => {
  process.stdout.write(JSON.stringify({
    class: els.show.className, agenda: !els.agenda.hidden, clock: !els.clock.hidden,
    menuCalendar: !els['menu-calendar'].hidden, today: els.today ? items('today') : [], asked,
  }));
}, 20);`
	runNode(t, strings.ReplaceAll(script, "HOUR", strconv.Itoa(hour)), &got)
	return got
}

// A person who picked Calendar gets the clock and their events instead of the photos, asked for with their own
// sign-in, and no album is loaded. At night the events go dark behind the dim clock like the photos do.
func TestCalendarModeReplacesThePhotos(t *testing.T) {
	day := calendarScreen(t, 12)
	if day.Class != "agenda" || !day.Agenda || !day.Clock || day.MenuCalendar {
		t.Errorf("by day: class %q, agenda %v, clock %v, Calendar in the menu %v; want the agenda and the clock",
			day.Class, day.Agenda, day.Clock, day.MenuCalendar)
	}
	if want := []string{"6:00 PM | Book club"}; !reflect.DeepEqual(day.Today, want) {
		t.Errorf("today = %q, want %q", day.Today, want)
	}
	for _, url := range day.Asked {
		if strings.Contains(url, "/albums") || !strings.HasSuffix(url, "Bearer a1") {
			t.Errorf("asked for %q; want only the person's calendar, with their own sign-in", url)
		}
	}
	if night := calendarScreen(t, 23); night.Class != "night agenda" || night.Agenda || !night.Clock {
		t.Errorf("at night: class %q, agenda %v, clock %v; want dark with only the clock", night.Class, night.Agenda, night.Clock)
	}
}

type sharedRecurrenceFixture struct {
	Cases []sharedRecurrenceCase `json:"cases"`
}

type sharedRecurrenceCase struct {
	Name           string              `json:"name"`
	Suites         []string            `json:"suites"`
	Event          sharedRecurrenceEvt `json:"event"`
	Range          sharedRecurrenceRng `json:"range"`
	ExpectedStarts []string            `json:"expectedStarts"`
}

type sharedRecurrenceEvt struct {
	Start           string   `json:"start"`
	End             string   `json:"end"`
	AllDay          bool     `json:"allDay"`
	Repeat          string   `json:"repeat"`
	RepeatInterval  int      `json:"repeatInterval,omitempty"`
	RepeatWeekdays  []string `json:"repeatWeekdays,omitempty"`
	RepeatMonthlyBy string   `json:"repeatMonthlyBy,omitempty"`
	RepeatUntil     *string  `json:"repeatUntil"`
	ExcludedStarts  []string `json:"excludedStarts"`
	TimeZone        string   `json:"timeZone"`
}

type sharedRecurrenceRng struct {
	From string `json:"from"`
	To   string `json:"to"`
}

// TestAgendaSharedRecurrenceCases verifies agenda.js against the shared recurrence fixture read by Go and Dart.
func TestAgendaSharedRecurrenceCases(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "calendar", "testdata", "recurrence_cases.json"))
	if err != nil {
		t.Fatalf("read recurrence fixture: %v", err)
	}
	var fixture sharedRecurrenceFixture
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf("parse recurrence fixture: %v", err)
	}

	seen := map[string]bool{}
	byZone := map[string][]sharedRecurrenceCase{}
	var zones []string
	for _, tc := range fixture.Cases {
		if tc.Name == "" || seen[tc.Name] {
			t.Fatalf("duplicate or empty case name %q", tc.Name)
		}
		seen[tc.Name] = true
		for _, suite := range tc.Suites {
			if suite != "go" && suite != "dart" && suite != "frame" {
				t.Fatalf("case %q names unknown suite %q", tc.Name, suite)
			}
		}
		if !slices.Contains(tc.Suites, "frame") {
			continue
		}
		tz := tc.Event.TimeZone
		if tz == "" {
			tz = "UTC"
		}
		if _, ok := byZone[tz]; !ok {
			zones = append(zones, tz)
		}
		byZone[tz] = append(byZone[tz], tc)
	}
	if len(zones) == 0 {
		t.Fatal("no shared recurrence cases ran for frame")
	}

	for _, tz := range zones {
		cases := byZone[tz]
		encoded, err := json.Marshal(cases)
		if err != nil {
			t.Fatalf("marshal cases for %s: %v", tz, err)
		}
		var got map[string][]string
		script := `
const agenda = require('./assets/agenda.js');
const cases = ` + string(encoded) + `;
const results = {};
for (const c of cases) {
  const ev = Object.assign({ id: 1, title: c.name }, c.event);
  const out = agenda.occurrences([ev], new Date(c.range.from), new Date(c.range.to));
  results[c.name] = out.map((o) => o.start.toISOString().replace(/\.000Z$/, 'Z'));
}
process.stdout.write(JSON.stringify(results));`
		runNodeInZone(t, tz, script, &got)

		for _, tc := range cases {
			t.Run(tc.Name, func(t *testing.T) {
				want := tc.ExpectedStarts
				if want == nil {
					want = []string{}
				}
				if !reflect.DeepEqual(got[tc.Name], want) {
					t.Errorf("starts = %v, want %v", got[tc.Name], want)
				}
			})
		}
	}
}
