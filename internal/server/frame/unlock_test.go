package frame_test

import (
	"encoding/json"
	"net/url"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"
)

// unlockRun is what the page did when someone tapped a menu button on a playing slideshow (#4722).
type unlockRun struct {
	// Calls lists each request as "METHOD path body", in order.
	Calls []string
	// Title is the sign-in panel's heading, and Showing the panel on screen, after the tap.
	Title, Showing string
	// QR is the address the code on screen carries.
	QR string
	// After is the panel on screen once the phone's answer arrived, and Status the line at the bottom.
	After, Status string
	// Fullscreen is the menu's full screen button label while the page is in full screen.
	Fullscreen string
}

// tapOnSlideshow loads the page against a stand-in document, signed in and playing an album, opens the menu, taps
// button, and then lets the phone's claim answer claimStatus.
func tapOnSlideshow(t *testing.T, button string, claimStatus int) unlockRun {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	script := `
const els = {};
const node = () => ({ style: {}, children: [], hidden: true, focus() {}, removeAttribute() {}, setAttribute(k, v) { this[k] = v; }, appendChild(c) { this.children.push(c); } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ text }),
  documentElement: {},
  fullscreenElement: {},
};
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }], who: 1, album1: { id: 5, name: 'Home' } });
const calls = [];
const timers = [];
global.window = {
  document,
  location: { search: '?night=off', protocol: 'http:', host: 'quark.local' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: (fn, ms) => timers.push({ fn, ms }),
  clearTimeout() {},
  QuarkQr: { svg: (text) => text },
  fetch: (url, init) => {
    calls.push(init.method + ' ' + url.replace('/api/v0', '') + (init.body ? ' ' + init.body : ''));
    let status = 200, body = {};
    if (url === '/api/v0/albums') body = [{ id: 5, name: 'Home', itemCount: 1 }];
    else if (url.indexOf('/items') > 0) body = [{ relPath: 'a.jpg' }];
    else if (url.endsWith('/auth/display-sign-in')) { status = 201; body = { code: 'c0de', pollToken: 'p0ll' }; }
    else if (url.endsWith('/claim')) { status = CLAIM; body = status === 200 ? { unlocked: true } : {}; }
    return Promise.resolve({ status, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.document = document;
require('./assets/frame.js');
const later = (fn) => setImmediate(() => setImmediate(() => setImmediate(fn)));
const visible = () => ['signin', 'chooser', 'show', 'help', 'picker'].filter((id) => els[id] && !els[id].hidden).join(',');
later(() => {
  els.show.onclick();
  const fullscreen = els['menu-fullscreen'].textContent;
  els['BUTTON'].onclick({ stopPropagation() {} });
  later(() => {
    const title = (els['signin-title'] || {}).textContent, showing = visible(), qr = (els.qr || {}).innerHTML;
    const poll = timers.filter((x) => x.ms === 3000).pop();
    if (poll) poll.fn();
    later(() => {
      process.stdout.write(JSON.stringify({
        calls, title, showing, qr, after: visible(), status: els.status.textContent, fullscreen,
      }));
    });
  });
});`
	script = strings.NewReplacer("BUTTON", button, "CLAIM", strconv.Itoa(claimStatus)).Replace(script)
	out, err := exec.Command(node, "-e", script).Output()
	if exitErr, ok := err.(*exec.ExitError); ok {
		t.Fatalf("node failed: %v\n%s", err, exitErr.Stderr)
	}
	if err != nil {
		t.Fatal(err)
	}
	var got unlockRun
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	return got
}

// agendaAsked reports whether the page asked for the calendar's two days. Every mode also asks for the next week to
// find due reminders (#4855), which is not the calendar loading.
func agendaAsked(t *testing.T, calls []string) bool {
	t.Helper()
	for _, c := range calls {
		query, ok := strings.CutPrefix(c, "GET /calendar/events?")
		if !ok {
			continue
		}
		values, err := url.ParseQuery(query)
		if err != nil {
			t.Fatal(err)
		}
		from, errFrom := time.Parse(time.RFC3339, values.Get("from"))
		to, errTo := time.Parse(time.RFC3339, values.Get("to"))
		if errFrom != nil || errTo != nil {
			t.Fatalf("calendar asked with from %q, to %q", values.Get("from"), values.Get("to"))
		}
		if to.Sub(from) <= 50*time.Hour {
			return true
		}
	}
	return false
}

func called(calls []string, prefix string) bool {
	for _, c := range calls {
		if strings.HasPrefix(c, prefix) {
			return true
		}
	}
	return false
}

// Sign out on a playing slideshow asks a phone first: the screen shows an unlock code, and signs out only once a
// phone allowed to has approved it.
func TestSignOutWaitsForAPhone(t *testing.T) {
	got := tapOnSlideshow(t, "menu-signout", 200)
	if got.Showing != "signin" || got.Title != "Ask a phone first" {
		t.Errorf("after Sign out the screen shows %q titled %q, want the phone code titled Ask a phone first", got.Showing, got.Title)
	}
	if !called(got.Calls, `POST /auth/display-sign-in {"unlock":true}`) {
		t.Errorf("the screen did not ask for an unlock code: %v", got.Calls)
	}
	if !strings.HasSuffix(got.QR, "displayCode=c0de&unlock=1") {
		t.Errorf("the code on screen carries %q, want the unlock page", got.QR)
	}
	if !called(got.Calls, "POST /auth/logout") {
		t.Errorf("approved, the screen did not sign out: %v", got.Calls)
	}
}

// A phone of the wrong account changes nothing: the screen stays signed in, says why, and puts up a new code.
func TestAWrongPhoneCannotSignTheScreenOut(t *testing.T) {
	got := tapOnSlideshow(t, "menu-signout", 403)
	if called(got.Calls, "POST /auth/logout") {
		t.Fatalf("the screen signed out on a refused unlock: %v", got.Calls)
	}
	if got.After != "signin" || !strings.Contains(got.Status, "can't unlock this screen") {
		t.Errorf("after a refusal the screen shows %q saying %q", got.After, got.Status)
	}
	starts := 0
	for _, c := range got.Calls {
		if strings.HasPrefix(c, "POST /auth/display-sign-in {") {
			starts++
		}
	}
	if starts != 2 {
		t.Errorf("asked for %d unlock codes, want a fresh one after the refusal: %v", starts, got.Calls)
	}
}

// Albums asks a phone too, and once one agrees the screen lists the albums to pick from.
func TestAlbumsWaitsForAPhone(t *testing.T) {
	got := tapOnSlideshow(t, "menu-albums", 200)
	if got.Showing != "signin" {
		t.Errorf("after Albums the screen shows %q, want the phone code", got.Showing)
	}
	if got.After != "chooser" {
		t.Errorf("approved, the screen shows %q, want the album list", got.After)
	}
}

// Full screen can always be left, and the help screen needs no phone.
func TestLeavingFullScreenAndHelpNeedNoPhone(t *testing.T) {
	got := tapOnSlideshow(t, "menu-help", 200)
	if got.Fullscreen != "Leave full screen" {
		t.Errorf("in full screen the menu offers %q, want Leave full screen", got.Fullscreen)
	}
	if got.Showing != "help" || called(got.Calls, "POST /auth/display-sign-in") {
		t.Errorf("How to leave shows %q and calls %v, want the help screen and no code", got.Showing, got.Calls)
	}
}

// Calendar takes the screen off its album too, and the way back is through Albums, so it asks a phone first (#4722).
func TestCalendarWaitsForAPhone(t *testing.T) {
	got := tapOnSlideshow(t, "menu-calendar", 404)
	if got.Showing != "signin" || got.Title != "Ask a phone first" {
		t.Errorf("after Calendar the screen shows %q titled %q, want the phone code", got.Showing, got.Title)
	}
	if agendaAsked(t, got.Calls) {
		t.Errorf("the calendar loaded without a phone: %v", got.Calls)
	}
}

// Now playing takes the screen off its album as Calendar does, so it asks a phone first too (#4722).
func TestNowPlayingWaitsForAPhone(t *testing.T) {
	got := tapOnSlideshow(t, "menu-music", 404)
	if got.Showing != "signin" || got.Title != "Ask a phone first" {
		t.Errorf("after Now playing the screen shows %q titled %q, want the phone code", got.Showing, got.Title)
	}
}
