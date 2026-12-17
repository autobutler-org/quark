package frame_test

import (
	"os"
	"reflect"
	"strings"
	"testing"
)

// A reminder shows from its time until its event starts, or until an all-day event's day ends (#4855), by the app's
// rule: one not yet due and one whose event has started do not show, nor does a housemate's, nor one the person added
// for someone else; one a housemate added for them does (#4857). Touching a line hands back that one occurrence's key,
// and a dismissed occurrence stays away.
func TestRemindersShowWhatIsDue(t *testing.T) {
	var got struct {
		Due, AfterDismiss []string
		Dismissed         string
		Stopped           bool
	}
	runNode(t, fakeDocument+`
const agenda = require('./assets/agenda.js');
let n = 0;
const ev = (title, start, end, reminderMinutes, more) => Object.assign({ id: ++n, title, start, end, allDay: false,
  repeat: 'none', mine: true, forMe: true, reminderMinutes }, more);
const events = [
  ev('Dentist', '2026-12-14T18:15:00Z', '2026-12-14T19:00:00Z', 30),
  ev("Ada's recital", '2026-12-15T02:30:00Z', '2026-12-15T04:00:00Z', 600),
  ev('Haircut', '2026-12-14T21:00:00Z', '2026-12-14T22:00:00Z', 60),
  ev('Standup', '2026-12-14T17:30:00Z', '2026-12-14T17:45:00Z', 15),
  ev('Vet', '2026-12-15T17:00:00Z', '2026-12-15T18:00:00Z', 1440),
  ev('Bins', '2026-12-14T00:00:00Z', '2026-12-15T00:00:00Z', -540, { allDay: true }),
  ev('Lunch', '2026-12-14T20:00:00Z', '2026-12-14T21:00:00Z', null),
  ev('Party', '2026-12-14T19:00:00Z', '2026-12-14T23:00:00Z', 120, { mine: false, forMe: false }),
  ev('Practice', '2026-12-14T19:00:00Z', '2026-12-14T23:00:00Z', 120, { forMe: false }),
  ev('Checkup', '2026-12-14T19:00:00Z', '2026-12-14T20:00:00Z', 120, { mine: false }),
];
const now = new Date(2026, 11, 14, 10, 0);
let dismissed = null;
agenda.remind(document, events, now, [], (key) => { dismissed = key; });
const due = items('reminders');
let stopped = false;
els.reminders.children[4].onclick({ stopPropagation() { stopped = true; } });
agenda.remind(document, events, now, [dismissed], () => {});
process.stdout.write(JSON.stringify({ due, dismissed, stopped, afterDismiss: items('reminders') }));`, &got)

	want := []string{
		"Bins \u00b7 today",
		"Dentist \u00b7 in 15 minutes",
		"Checkup \u00b7 in 60 minutes",
		"Ada's recital \u00b7 today at 6:30 PM",
		"Vet \u00b7 tomorrow at 9:00 AM",
	}
	if !reflect.DeepEqual(got.Due, want) {
		t.Errorf("due =\n%q\nwant\n%q", got.Due, want)
	}
	if !got.Stopped || !strings.HasPrefix(got.Dismissed, "5@") {
		t.Errorf("touching Vet gave key %q, stopped %v; want Vet's occurrence and no menu", got.Dismissed, got.Stopped)
	}
	if want := want[:4]; !reflect.DeepEqual(got.AfterDismiss, want) {
		t.Errorf("after dismissing Vet =\n%q\nwant\n%q", got.AfterDismiss, want)
	}
}

// reminderScreen loads the page in the slideshow for the second person on a shared frame, at 10 AM, with the events
// the Quark sends, then runs then on it, and reports what the screen shows and asks for.
func reminderScreen(t *testing.T, events, then string) (got struct {
	Class    string
	Banner   []string
	Shown    bool
	Loaded   []string
	Asked    []string
	MenuText string
}) {
	t.Helper()
	script := fakeDocument + `
const RealDate = Date;
global.Date = class extends RealDate { constructor(...a) { if (a.length) { super(...a); } else { super(2026, 11, 14, 10, 0); } } };
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }, { id: 2, name: 'bob', token: 'b1' }], who: 2,
  album2: [5] });
const asked = [];
const loaded = [];
document.head = { appendChild(s) { loaded.push(s.src); global.window.QuarkAgenda = require('./assets/agenda.js'); setTimeout(s.onload, 0); } };
global.window = {
  document,
  location: { search: '?night=off' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url, init) => {
    asked.push(url.split('?')[0] + ' ' + init.headers.Authorization);
    const body = url === '/api/v0/albums' ? [{ id: 5, name: 'Home', itemCount: 1 }] :
      url.indexOf('/items') > 0 ? [{ relPath: 'a.jpg' }] : url.indexOf('/calendar/events') > 0 ? { events: EVENTS } : { sharedScreens: true };
    return Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.document = document;
require('./assets/frame.js');
setTimeout(() => {
  THEN;
  process.stdout.write(JSON.stringify({
    class: els.show.className, banner: items('reminders'), shown: !els.reminders.hidden, loaded,
    asked: asked.filter((a) => a.indexOf('/calendar/') >= 0), menuText: els['menu-remind'].textContent,
  }));
}, 50);`
	script = strings.ReplaceAll(script, "EVENTS", events)
	runNode(t, strings.ReplaceAll(script, "THEN", then), &got)
	return got
}

const dueDentist = `[{ id: 1, title: 'Dentist', start: '2026-12-14T18:15:00Z', end: '2026-12-14T19:00:00Z', repeat: 'none',
  mine: true, forMe: true, reminderMinutes: 30 }]`

// Over the photos, a due reminder of the person showing runs across the bottom, asked for with their own sign-in.
// agenda.js loads only because one of their events has a reminder.
func TestReminderBannerShowsOverThePhotos(t *testing.T) {
	got := reminderScreen(t, dueDentist, "")
	if got.Class != "remind" || !got.Shown || !reflect.DeepEqual(got.Banner, []string{"Dentist \u00b7 in 15 minutes"}) {
		t.Errorf("class %q, shown %v, banner %q; want the Dentist reminder", got.Class, got.Shown, got.Banner)
	}
	if !reflect.DeepEqual(got.Loaded, []string{"/frame/agenda.js"}) {
		t.Errorf("loaded %q, want agenda.js once", got.Loaded)
	}
	for _, a := range got.Asked {
		if a != "/api/v0/calendar/events Bearer b1" {
			t.Errorf("asked %q; want only bob's events, as bob", a)
		}
	}
	if len(got.Asked) == 0 {
		t.Error("never asked for the events")
	}
	if got.MenuText != "Turn off reminders" {
		t.Errorf("menu reads %q, want Turn off reminders", got.MenuText)
	}
}

// A person with no events that have a reminder costs the screen no agenda.js, and nothing shows.
func TestReminderBannerSkipsAgendaWithoutReminders(t *testing.T) {
	got := reminderScreen(t, `[{ id: 1, title: 'Lunch', start: '2026-12-14T20:00:00Z', end: '2026-12-14T21:00:00Z',
  repeat: 'none', mine: true, forMe: true, reminderMinutes: null }]`, "")
	if len(got.Loaded) != 0 || got.Shown || got.Class != "" {
		t.Errorf("loaded %q, shown %v, class %q; want nothing", got.Loaded, got.Shown, got.Class)
	}
}

// Touching the banner dismisses that reminder, and the menu's switch turns reminders off for the frame, which then
// stops asking for events.
func TestReminderBannerDismissesAndTurnsOff(t *testing.T) {
	dismissed := reminderScreen(t, dueDentist, "els.reminders.children[0].onclick({ stopPropagation() {} })")
	if dismissed.Shown || dismissed.Class != "" {
		t.Errorf("after a touch: shown %v, class %q; want it gone", dismissed.Shown, dismissed.Class)
	}
	off := reminderScreen(t, dueDentist, "asked.length = 0; els['menu-remind'].onclick({ stopPropagation() {} })")
	if off.Shown || off.Class != "" || off.MenuText != "Turn on reminders" || len(off.Asked) != 0 {
		t.Errorf("after turning off: shown %v, class %q, menu %q, asked %q; want no banner, Turn on reminders, no question",
			off.Shown, off.Class, off.MenuText, off.Asked)
	}
}

// The banner slides up only where motion is welcome, so under reduced motion it simply appears (#4855).
func TestReminderBannerHonorsReducedMotion(t *testing.T) {
	css, err := os.ReadFile("assets/frame.css")
	if err != nil {
		t.Fatal(err)
	}
	allowed := strings.Index(string(css), "@media (prefers-reduced-motion: no-preference)")
	animation := strings.Index(string(css), "animation:")
	if allowed < 0 || animation < allowed {
		t.Error("frame.css animates outside a prefers-reduced-motion: no-preference block")
	}
}
