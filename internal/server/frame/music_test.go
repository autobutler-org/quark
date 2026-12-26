package frame_test

import (
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

// Now playing (#4720) moves the bar on between the screen's questions while a track plays, holds it while paused,
// and stops it at the end of the track; a track of unknown length shows only the time.
func TestNowPlayingProgress(t *testing.T) {
	out := nodeEval(t, `
const np = require('./assets/now-playing.js');
process.stdout.write(JSON.stringify({
  playing: np.progress({ positionMs: 60000, durationMs: 240000 }, 5000),
  paused: np.progress({ positionMs: 60000, durationMs: 240000, paused: true }, 5000),
  ended: np.progress({ positionMs: 238000, durationMs: 240000 }, 9000),
  unknown: np.progress({ positionMs: 65000, durationMs: 0 }, 0),
}));`)
	var got map[string]struct {
		Pct   float64
		Label string
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]struct {
		Pct   float64
		Label string
	}{
		"playing": {27.1, "1:05 / 4:00"},
		"paused":  {25, "1:00 / 4:00 · Paused"},
		"ended":   {100, "4:00 / 4:00"},
		"unknown": {0, "1:05"},
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %+v, want %+v", k, got[k], v)
		}
	}
}

// In Now playing (#4720), a mode each person keeps like Calendar, the screen asks Quark as the person showing, with
// their own sign-in, and shows their track and its cover in place of the photos, with play/pause and next for it.
func TestNowPlayingShowsTheTrackOfThePersonShowing(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	script := `
const els = {};
const node = () => ({ style: {}, children: [], hidden: true, focus() {}, removeAttribute() {}, appendChild(c) { this.children.push(c); } });
const document = {
  getElementById: (id) => els[id] || (els[id] = Object.assign(node(), { id })),
  createElement: node,
  createTextNode: (text) => ({ text }),
  documentElement: {},
};
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }, { id: 2, name: 'bob', token: 'b1' }], who: 2,
  mode1: 'calendar', mode2: 'music' });
const asked = [];
const posted = [];
global.window = {
  document,
  location: { search: '?night=off' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: () => 0,
  clearTimeout() {},
  fetch: (url, init) => {
    asked.push(url + ' ' + init.headers.Authorization);
    if (init.method === 'POST') {
      posted.push(url + ' ' + init.headers.Authorization + ' ' + init.body);
    }
    const playing = { serial: '', relPath: 'Music/a.flac', title: 'Alpha', artist: 'Ann', album: 'Mixed', hasCover: true,
      positionMs: 0, durationMs: 60000, paused: true };
    const body = url === '/api/v1/albums' ? [{ id: 5, name: 'Home', itemCount: 1 }] :
      url.indexOf('/items') > 0 ? [{ relPath: 'a.jpg' }] : url === '/api/v1/music/now-playing' ? { playing } : { sharedScreens: true };
    return Promise.resolve({ status: 200, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(body)) });
  },
};
global.document = document;
global.window.QuarkNowPlaying = require('./assets/now-playing.js');
require('./assets/frame.js');
setTimeout(() => {
  let stopped = 0;
  const tap = { stopPropagation: () => { stopped += 1; } };
  const label = els['music-toggle'].textContent;
  els['music-toggle'].onclick(tap);
  els['music-next'].onclick(tap);
  process.stdout.write(JSON.stringify({
    label, stopped, posted,
    music: !els.music.hidden, now: !els['music-now'].hidden, title: els['music-title'].textContent,
    artist: els['music-artist'].textContent, time: els['music-time'].textContent, cover: els['music-cover'].src,
    menuMusic: els['menu-music'].hidden, menuCalendar: els['menu-calendar'].hidden,
    asked: asked.filter((a) => a.indexOf('now-playing') >= 0 && a.indexOf('command') < 0), album: asked.some((a) => a.indexOf('/albums') >= 0),
  }));
}, 100);`
	out, err := exec.Command(node, "-e", script).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	var got struct {
		Music, Now, MenuMusic, MenuCalendar, Album bool
		Title, Artist, Time, Cover, Label          string
		Asked, Posted                              []string
		Stopped                                    int
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if !got.Music || !got.Now || got.Title != "Alpha" || got.Artist != "Ann \u00b7 Mixed" || got.Time != "0:00 / 1:00 \u00b7 Paused" {
		t.Errorf("screen shows %+v, want bob's track", got)
	}
	if got.Cover != "/api/v1/thumbnails/Music/a.flac?size=lg&token=b1" {
		t.Errorf("cover = %q, want the track's cover with bob's sign-in", got.Cover)
	}
	if !got.MenuMusic || got.MenuCalendar {
		t.Errorf("menu hides Now playing %v and Calendar %v; want Now playing hidden, Calendar offered", got.MenuMusic, got.MenuCalendar)
	}
	if got.Album {
		t.Error("Now playing asked for the album list")
	}
	if len(got.Asked) != 1 || got.Asked[0] != "/api/v1/music/now-playing Bearer b1" {
		t.Errorf("asked %v, want one question as bob", got.Asked)
	}
	// Play/pause and next (#4730) name the track on screen and go as bob, and a tap on them does not open the menu.
	if got.Label != "Play" {
		t.Errorf("play/pause reads %q for a paused track, want Play", got.Label)
	}
	want := []string{
		`/api/v1/music/now-playing/command Bearer b1 {"action":"toggle","serial":"","relPath":"Music/a.flac"}`,
		`/api/v1/music/now-playing/command Bearer b1 {"action":"next","serial":"","relPath":"Music/a.flac"}`,
	}
	if strings.Join(got.Posted, "\n") != strings.Join(want, "\n") || got.Stopped != 2 {
		t.Errorf("taps sent %v and stopped %d, want %v and 2", got.Posted, got.Stopped, want)
	}
}
