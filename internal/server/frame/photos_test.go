package frame_test

import (
	"encoding/json"
	"os"
	"os/exec"
	"strings"
	"testing"
)

// nodeEval runs a snippet against the real frame.js under Node, which exports the page's pure helpers, and returns
// what the snippet printed as JSON. It skips the test when Node is not installed.
func nodeEval(t *testing.T, snippet string) json.RawMessage {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	if _, err := os.Stat("assets/frame.js"); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(node, "-e", "const frame = require('./assets/frame.js');"+snippet).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	return json.RawMessage(out)
}

func TestWhichPhotosThePageShows(t *testing.T) {
	out := nodeEval(t, `
const cases = {
  'a.jpg': 1, 'a.JPEG': 1, 'a.png': 1, 'a.webp': 1, 'a.gif': 1, 'a.heic': 1, 'a.HEIF': 1, 'a.jxl': 1, 'a.JXL': 1, 'raw/a.dng': 1, 'a.nef': 1,
  'a.mp4': 0, 'a.mov': 0, 'a.pdf': 0, 'a.txt': 0, 'a': 0, 'jpg': 0, 'a.jpg.zip': 0,
};
const got = {};
for (const name of Object.keys(cases)) got[name] = frame.playable({ relPath: name }) ? 1 : 0;
got['null'] = frame.playable(null) ? 1 : 0;
got['no path'] = frame.playable({}) ? 1 : 0;
process.stdout.write(JSON.stringify({ got, cases }));`)
	var res struct {
		Got   map[string]int `json:"got"`
		Cases map[string]int `json:"cases"`
	}
	if err := json.Unmarshal(out, &res); err != nil {
		t.Fatal(err)
	}
	for name, want := range res.Cases {
		if res.Got[name] != want {
			t.Errorf("playable(%q) = %d, want %d", name, res.Got[name], want)
		}
	}
	if res.Got["null"] != 0 || res.Got["no path"] != 0 {
		t.Errorf("an item with no path counted as playable: %v", res.Got)
	}
}

func TestPhotoAddresses(t *testing.T) {
	out := nodeEval(t, `
process.stdout.write(JSON.stringify([
  frame.photoUrls({ relPath: 'users/ann/a b&c.jpg', deviceSerial: '' }),
  frame.photoUrls({ relPath: 'Camera/IMG_1.HEIC', deviceSerial: 'ABC 1' }),
  frame.photoUrls({ relPath: '/x/ü.png', deviceSerial: 'S' }),
  frame.photoUrls({ relPath: 'raw/a.dng', deviceSerial: '' }),
  frame.photoUrls({ relPath: 'hdr/a.jxl', deviceSerial: '' }),
  frame.photoUrls({ relPath: 'fun/cat.GIF', deviceSerial: '' }),
]));`)
	var got [][]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	// A slash in a query value travels as %2F.
	const slash = "%2F"
	want := [][]string{
		// The screen-sized preview first (#3440), and the file itself when the Quark has no preview of it.
		{
			"/api/v0/thumbnails/users/ann/a%20b%26c.jpg?size=preview",
			"/api/v0/files/download?filePath=users" + slash + "ann" + slash + "a%20b%26c.jpg",
		},
		// The Quark does not decode HEIC (#2382): the frame asks for the preview a client uploaded (#4470), and
		// shows the stored thumbnail without one.
		{
			"/api/v0/thumbnails/Camera/IMG_1.HEIC?size=preview&serial=ABC%201",
			"/api/v0/thumbnails/Camera/IMG_1.HEIC?size=lg&serial=ABC%201",
		},
		{
			"/api/v0/thumbnails/x/%C3%BC.png?size=preview&serial=S",
			"/api/v0/files/download?filePath=" + slash + "x" + slash + "%C3%BC.png&serial=S",
		},
		{
			"/api/v0/thumbnails/raw/a.dng?size=preview",
			"/api/v0/files/download?filePath=raw" + slash + "a.dng&format=jpeg",
		},
		{
			"/api/v0/thumbnails/hdr/a.jxl?size=preview",
			"/api/v0/files/download?filePath=hdr" + slash + "a.jxl&format=jpeg",
		},
		// A preview is a still, so a GIF is only ever asked for as it is.
		{"/api/v0/files/download?filePath=fun" + slash + "cat.GIF"},
	}
	if len(got) != len(want) {
		t.Fatalf("got %d photos, want %d", len(got), len(want))
	}
	for i := range want {
		if strings.Join(got[i], "\n") != strings.Join(want[i], "\n") {
			t.Errorf("addresses %d = %q, want %q", i, got[i], want[i])
		}
	}
}

func TestShuffleKeepsEveryPhotoOnce(t *testing.T) {
	out := nodeEval(t, `
const list = []; for (let i = 0; i < 500; i++) list.push(i);
const mixed = frame.shuffled(list);
const same = mixed.slice().sort((a, b) => a - b).every((v, i) => v === i);
process.stdout.write(JSON.stringify({ same, moved: mixed.some((v, i) => v !== i), untouched: list.every((v, i) => v === i), n: mixed.length }));`)
	var got struct {
		Same, Moved, Untouched bool
		N                      int
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	if !got.Same || got.N != 500 {
		t.Errorf("a shuffle lost or repeated photos: %+v", got)
	}
	if !got.Moved {
		t.Error("a shuffle of 500 photos changed nothing")
	}
	if !got.Untouched {
		t.Error("shuffled changed the list it was given")
	}
}

// TestFallsBackToTheFileWhenThereIsNoPreview drives the page itself against a stand-in document: the hidden layer
// asks for the preview, and a preview that fails to load is answered by asking for the file, not by skipping the
// photo (#3440).
func TestFallsBackToTheFileWhenThereIsNoPreview(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	out, err := exec.Command(node, "-e", `
const els = {};
const document = {
  getElementById: (id) => els[id] || (els[id] = { id, style: {}, focus() {}, removeAttribute() {} }),
  createElement: () => ({ appendChild() {} }),
  createTextNode: () => ({}),
  documentElement: {},
};
const answers = { '/api/v0/albums': [{ id: 1, name: 'A', itemCount: 1 }], '/api/v0/albums/1/items?sort=taken&order=desc': [{ relPath: 'a.jpg', deviceSerial: '' }] };
global.window = {
  document,
  location: { search: '?album=1' },
  localStorage: { getItem: () => null, setItem() {} },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url) => Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(answers[url])) }),
};
global.document = document;
require('./assets/frame.js');
setImmediate(() => setImmediate(() => {
  const layer = els['layer-a'];
  const seen = [layer.src];
  layer.onerror();
  seen.push(layer.src);
  layer.onload();
  process.stdout.write(JSON.stringify({ seen, shown: layer.className, status: els.status.textContent }));
}));`).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	var got struct {
		Seen   []string
		Shown  string
		Status string
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	want := []string{"/api/v0/thumbnails/a.jpg?size=preview", "/api/v0/files/download?filePath=a.jpg"}
	if strings.Join(got.Seen, "\n") != strings.Join(want, "\n") {
		t.Errorf("the layer asked for %q, want %q", got.Seen, want)
	}
	if got.Shown != "visible" || got.Status != "" {
		t.Errorf("the file was not shown after the preview failed: class %q, status %q", got.Shown, got.Status)
	}
}
