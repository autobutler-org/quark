package frame_test

import (
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

// A screen several people share (#3438).
// On a shared screen (#3438) an <img> cannot send a header, so the sign-in of the person showing rides in the
// address of every photo.
func TestPhotoAddressesCarryTheSignIn(t *testing.T) {
	out := nodeEval(t, `
process.stdout.write(JSON.stringify(frame.photoUrls({ relPath: 'a.jpg', deviceSerial: '' }, 'display_a+b')));`)
	var got []string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 {
		t.Fatalf("photoUrls = %v, want a preview and the file", got)
	}
	for _, url := range got {
		if !strings.HasSuffix(url, "&token=display_a%2Bb") {
			t.Errorf("%s does not carry the sign-in", url)
		}
	}
}

// Who stays on the screen when someone signs it in (#3438): on a screen that is not shared, only the newcomer; on a
// shared one, everyone, with the newcomer's own earlier sign-in replaced.
func TestWhoStaysOnTheScreen(t *testing.T) {
	out := nodeEval(t, `
const ann = { id: 1, name: 'ann', token: 'a1' }, bob = { id: 2, name: 'bob', token: 'b1' };
const ann2 = { id: 1, name: 'ann', token: 'a2' };
const ids = (list) => list.map((p) => p.token).join(',');
process.stdout.write(JSON.stringify({
  alone: ids(frame.joined([ann], bob, false)),
  shared: ids(frame.joined([ann], bob, true)),
  again: ids(frame.joined([ann, bob], ann2, true)),
  first: ids(frame.joined([], ann, true)),
}));`)
	var got map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{"alone": "b1", "shared": "a1,b1", "again": "b1,a2", "first": "a1"}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s: joined = %q, want %q", k, got[k], v)
		}
	}
}

// sharedScreen drives the page against a stand-in document with two people signed in, ann (showing when who is 1)
// and bob, and a Quark whose public settings say whether screens may be shared. It returns which panel shows, the
// names the picker lists, the sign-ins sent to /auth/logout, and who the page keeps.
func sharedScreen(t *testing.T, shared bool, who string) (got struct {
	Picker  bool
	Names   []string
	Logouts []string
	Kept    []string
}) {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	script := `
const els = {};
const node = () => ({ style: {}, children: [], focus() {}, removeAttribute() {}, appendChild(c) { this.children.push(c); } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ text }),
  documentElement: {},
};
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }, { id: 2, name: 'bob', token: 'b1' }], who: WHO });
const logouts = [];
global.window = {
  document,
  location: { search: '' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url, init) => {
    if (url === '/api/v1/auth/logout') logouts.push(init.headers.Authorization);
    const body = url === '/api/v1/settings/public' ? { sharedScreens: SHARED } : url === '/api/v1/albums' ? [] : {};
    return Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.document = document;
require('./assets/frame.js');
setImmediate(() => setImmediate(() => {
  const names = (els.people || node()).children.map((li) => li.children[0].children[0].text);
  process.stdout.write(JSON.stringify({ picker: els.picker.hidden === false, names, logouts, kept: JSON.parse(saved).people.map((p) => p.name) }));
}));`
	script = strings.NewReplacer("WHO", who, "SHARED", map[bool]string{true: "true", false: "false"}[shared]).Replace(script)
	out, err := exec.Command(node, "-e", script).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	return got
}

// A shared screen with nobody picked asks who's looking, lists everyone, and signs nobody out (#3438).
func TestSharedScreenAsksWhoIsLooking(t *testing.T) {
	got := sharedScreen(t, true, "null")
	if !got.Picker || strings.Join(got.Names, ",") != "ann,bob" {
		t.Errorf("picker shown %v listing %v, want it listing ann and bob", got.Picker, got.Names)
	}
	if len(got.Logouts) != 0 || len(got.Kept) != 2 {
		t.Errorf("a shared screen signed out %v and kept %v, want nobody out and both kept", got.Logouts, got.Kept)
	}
}

// Once an admin turns sharing off, the screen keeps the person showing and signs everyone else out of it, so their
// albums are no longer one tap away (#3438).
func TestScreenNoLongerSharedKeepsThePersonShowing(t *testing.T) {
	got := sharedScreen(t, false, "1")
	if got.Picker {
		t.Error("a screen that is not shared asked who's looking")
	}
	if strings.Join(got.Logouts, ",") != "Bearer b1" || strings.Join(got.Kept, ",") != "ann" {
		t.Errorf("signed out %v and kept %v, want bob signed out and ann kept", got.Logouts, got.Kept)
	}
}
