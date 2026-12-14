package frame_test

import (
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

// Several albums play together (#4721): a photo in more than one of them shows once, and with more than one album
// the date order holds across them.
func TestSeveralAlbumsPlayEachPhotoOnce(t *testing.T) {
	out := nodeEval(t, `
const a = [{ relPath: 'x.jpg', deviceSerial: '', takenAt: '2024-03' }, { relPath: 'y.jpg', deviceSerial: '', takenAt: '2024-01' }];
const b = [{ relPath: 'x.jpg', deviceSerial: '', takenAt: '2024-03' }, { relPath: 'x.jpg', deviceSerial: 'USB', takenAt: '2024-02' },
  { relPath: 'clip.mp4', deviceSerial: '' }];
const paths = (list) => list.map((i) => i.deviceSerial + ':' + i.relPath).join(',');
process.stdout.write(JSON.stringify({
  newest: paths(frame.together([a, b], false)),
  oldest: paths(frame.together([a, b], true)),
  one: paths(frame.together([a.concat(a)], true)),
}));`)
	var got map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		// The same path on another drive is another photo; a video is never played.
		"newest": ":x.jpg,USB:x.jpg,:y.jpg",
		"oldest": ":y.jpg,USB:x.jpg,:x.jpg",
		// One album keeps the order the Quark sent.
		"one": ":x.jpg,:y.jpg",
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s: together = %q, want %q", k, got[k], v)
		}
	}
}

// Which albums are asked for: a comma-separated album= in the address first, then the saved list, then a save from
// before several albums could play, which named one album as {id, name}.
func TestWhichAlbumsAreAskedFor(t *testing.T) {
	out := nodeEval(t, `
const ids = (text, saved) => frame.wantedIds(text, saved).join(',');
process.stdout.write(JSON.stringify({
  one: ids('3', [1]), list: ids('3,4, 5', null), junk: ids('x,,2', null),
  saved: ids('', [1, 2]), older: ids('', { id: 7, name: 'Trip' }), none: ids('', null),
}));`)
	var got map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{"one": "3", "list": "3,4,5", "junk": "2", "saved": "1,2", "older": "7", "none": ""}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s: wantedIds = %q, want %q", k, got[k], v)
		}
	}
}

// albumScreen drives the page against a stand-in document and a Quark where the person showing sees albums 1 and 2;
// album 3 is someone else's. It runs then after the page settles and returns what it printed.
func albumScreen(t *testing.T, search, saved, then string) json.RawMessage {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	script := `
const els = {};
const node = () => ({ style: {}, children: [], hidden: true, focus() {}, removeAttribute() {}, setAttribute(k, v) { this[k] = v; },
  appendChild(c) { this.children.push(c); } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ text }),
  documentElement: {},
};
let saved = JSON.stringify({ username: 'ann', album: SAVED });
const asked = [];
const answers = {
  '/api/v0/albums': [{ id: 1, name: 'Trip', itemCount: 2 }, { id: 2, name: 'Home', itemCount: 2 }],
  '/api/v0/albums/1/items?sort=taken&order=desc': [{ relPath: 'a.jpg', deviceSerial: '' }, { relPath: 'b.jpg', deviceSerial: '' }],
  '/api/v0/albums/2/items?sort=taken&order=desc': [{ relPath: 'b.jpg', deviceSerial: '' }, { relPath: 'c.jpg', deviceSerial: '' }],
  '/api/v0/albums/3/items?sort=taken&order=desc': [{ relPath: 'secret.jpg', deviceSerial: '' }],
  // Albums asks a phone first (#4722); this one says yes.
  '/api/v0/auth/display-sign-in': { code: 'c', pollToken: 'p' },
  '/api/v0/auth/display-sign-in/claim': { unlocked: true },
};
const timers = [];
global.window = {
  document,
  location: { search: SEARCH },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: (fn, ms) => timers.push({ fn, ms }),
  clearTimeout() {},
  QuarkQr: { svg: (text) => text },
  fetch: (url) => {
    asked.push(url);
    return Promise.resolve({ status: url === '/api/v0/auth/display-sign-in' ? 201 : 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(answers[url])) });
  },
};
global.document = document;
require('./assets/frame.js');
const items = () => asked.filter((u) => u.indexOf('/items') > 0).map((u) => u.split('/')[4]).join(',');
const albums = () => els.albums.children.map((li) => li.children[0]);
const settle = (f) => setImmediate(() => setImmediate(() => setImmediate(f)));
const approve = (f) => settle(() => { timers.filter((x) => x.ms === 3000).pop().fn(); settle(f); });
settle(() => { THEN });`
	script = strings.NewReplacer("SEARCH", search, "SAVED", saved, "THEN", then).Replace(script)
	out, err := exec.Command(node, "-e", script).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	return out
}

// album=1,2,3 plays the two albums the person showing can see, and never asks for album 3, which is not theirs
// (#4703).
func TestAddressPlaysOnlyAlbumsThePersonCanSee(t *testing.T) {
	out := albumScreen(t, `'?album=1,2,3'`, "null", `
process.stdout.write(JSON.stringify({ items: items(), show: els.show.hidden === false }));`)
	var got struct {
		Items string
		Show  bool
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if got.Items != "1,2" || !got.Show {
		t.Errorf("asked for the items of albums %q, showing %v; want albums 1 and 2 playing", got.Items, got.Show)
	}
}

// The chooser starts from the last choice, here a save from before several albums could play. Ticking a second
// album and pressing Play plays both and remembers both for the person (#4721). Albums asks a phone first (#4722),
// and the stand-in Quark approves.
func TestChooserPlaysTheTickedAlbums(t *testing.T) {
	out := albumScreen(t, `''`, "{ id: 1, name: 'Trip' }", `
els['menu-albums'].onclick({ stopPropagation() {} });
approve(() => {
  const before = albums().map((b) => b.className).join(',');
  const disabled = els['chooser-play'].disabled;
  albums()[1].onclick.call(albums()[1]);
  asked.length = 0;
  els['chooser-play'].onclick();
  settle(() => {
    process.stdout.write(JSON.stringify({ before, disabled, pressed: albums()[1]['aria-pressed'], items: items(),
      saved: JSON.parse(saved).album }));
  });
});`)
	var got struct {
		Before   string
		Disabled bool
		Pressed  string
		Items    string
		Saved    []int
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if got.Before != "chosen," || got.Disabled {
		t.Errorf("the chooser opened with %q ticked and Play disabled %v; want Trip ticked and Play ready", got.Before, got.Disabled)
	}
	if got.Pressed != "true" || got.Items != "1,2" {
		t.Errorf("after ticking Home, pressed %q and asked for albums %q; want Home pressed and both played", got.Pressed, got.Items)
	}
	if len(got.Saved) != 2 || got.Saved[0] != 1 || got.Saved[1] != 2 {
		t.Errorf("saved %v, want [1 2]", got.Saved)
	}
}
