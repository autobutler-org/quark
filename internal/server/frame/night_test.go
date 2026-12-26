package frame_test

import (
	"encoding/json"
	"os/exec"
	"strconv"
	"strings"
	"testing"
)

// The hours the screen goes dark (#3021): 22 to 7 unless the address names others, and none for night=off. Hours
// that make no sense fall back to the default rather than leaving the screen lit all night.
func TestNightHours(t *testing.T) {
	out := nodeEval(t, `
const at = (spec) => [0, 6, 7, 12, 21, 22, 23].filter((h) => frame.isNight(frame.nightHours(spec), h)).join(',');
process.stdout.write(JSON.stringify({
  default: at(''), off: at('off'), late: at('23-6'), day: at('9-17'), bad: at('25-7'), same: at('7-7'), junk: at('x'),
}));`)
	var got map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"default": "0,6,22,23",
		"off":     "",
		"late":    "0,23",
		"day":     "12",
		"bad":     "0,6,22,23",
		"same":    "0,6,22,23",
		"junk":    "0,6,22,23",
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s: dark at hours %q, want %q", k, got[k], v)
		}
	}
}

// nightScreen loads the page against a stand-in document at the given hour, signed in and showing an album, then
// taps the picture once. It reports the screen's look before and after the tap.
func nightScreen(t *testing.T, hour int, clockOn bool) (got struct {
	Before, After           string
	ClockBefore, ClockAfter bool
	MenuAfter               bool
}) {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	script := `
const RealDate = Date;
global.Date = class extends RealDate { constructor(...a) { if (a.length) { super(...a); } else { super(2026, 11, 14, HOUR, 30); } } };
const els = {};
const node = () => ({ style: {}, children: [], hidden: true, focus() {}, removeAttribute() {}, appendChild(c) { this.children.push(c); } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ text }),
  documentElement: {},
};
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }], who: 1, album1: { id: 5, name: 'Home' }, clock: CLOCK });
global.window = {
  document,
  location: { search: '' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url) => {
    const body = url === '/api/v1/albums' ? [{ id: 5, name: 'Home', itemCount: 1 }] : url.indexOf('/items') > 0 ? [{ relPath: 'a.jpg' }] : {};
    return Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.document = document;
require('./assets/frame.js');
setImmediate(() => setImmediate(() => setImmediate(() => {
  const before = els.show.className, clockBefore = !els.clock.hidden;
  els.show.onclick();
  process.stdout.write(JSON.stringify({
    before, after: els.show.className, clockBefore, clockAfter: !els.clock.hidden, menuAfter: (els.menu || {}).hidden === false,
  }));
})));`
	script = strings.NewReplacer("HOUR", strconv.Itoa(hour), "CLOCK", strconv.FormatBool(clockOn)).Replace(script)
	out, err := exec.Command(node, "-e", script).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	return got
}

// At night the photos go dark behind a clock, and a tap wakes the screen instead of opening the menu (#3021).
func TestNightDarkensAndATapWakes(t *testing.T) {
	got := nightScreen(t, 23, false)
	if got.Before != "night" || !got.ClockBefore {
		t.Errorf("at 23:30 the screen is %q with clock %v, want night with the clock", got.Before, got.ClockBefore)
	}
	if got.After != "" || got.ClockAfter || got.MenuAfter {
		t.Errorf("after a tap the screen is %q, clock %v, menu %v; want photos back, no clock, no menu",
			got.After, got.ClockAfter, got.MenuAfter)
	}
}

// By day the clock shows only when someone turned it on, and a tap opens the menu as before.
func TestDayClockFollowsTheSetting(t *testing.T) {
	if got := nightScreen(t, 12, false); got.Before != "" || got.ClockBefore || !got.MenuAfter {
		t.Errorf("clock off: screen %q, clock %v, menu after a tap %v; want lit, no clock, menu", got.Before, got.ClockBefore, got.MenuAfter)
	}
	if got := nightScreen(t, 12, true); !got.ClockBefore {
		t.Error("clock on: the clock is hidden by day")
	}
}
