package frame_test

import (
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

// cspell:ignore onplay onpause onplaying onloadedmetadata Fone

// playerPage loads the page against a stand-in document with ann showing her album on a screen she shares with bob,
// and an <audio> element that records what it is told. steps run with these at hand: tap(id) and pick(label) press a
// button by its id or by the text of its row, later() waits for the answers, audio is the player's element, answer
// overrides what the stand-in Quark says, timers holds what the page set, and out is what the test gets back.
const playerPage = `
const all = [];
const events = { stopPropagation() {}, preventDefault() {} };
class El {
  constructor(tag) {
    Object.assign(this, { tag, style: {}, children: [], hidden: false, className: '', textContent: '', attributes: {} });
    all.push(this);
  }
  set innerHTML(v) { this.html = v; this.children = []; }
  get lastChild() { return this.children[this.children.length - 1]; }
  appendChild(c) { this.children.push(c); return c; }
  insertBefore(c) { return this.appendChild(c); }
  removeChild(c) { this.children = this.children.filter((x) => x !== c); }
  setAttribute(k, v) { this.attributes[k] = v; }
  getAttribute(k) { return this.attributes[k]; }
  removeAttribute(k) { delete this[k]; }
  focus() {}
}
class Media extends El {
  constructor() { super('audio'); this.paused = true; this.currentTime = 0; }
  play() { this.paused = false; this.onplay(); return Promise.resolve(); }
  pause() { if (!this.paused) { this.paused = true; this.onpause(); } }
  load() {}
}
let audio = null;
const el = (id) => all.filter((e) => e.id === id)[0] || Object.assign(new El('div'), { id });
const document = {
  getElementById: el,
  createElement: (tag) => (tag === 'audio' ? (audio = new Media()) : new El(tag)),
  createTextNode: (text) => ({ textContent: text, children: [] }),
  documentElement: {}, head: new El('head'), body: new El('body'),
};
let saved = JSON.stringify({ people: [{ id: 1, name: 'ann', token: 'a1' }, { id: 2, name: 'bob', token: 'b1' }], who: 1, album1: [5], album2: [5] });
const calls = [], timers = [];
const track = (n) => ({ serial: '', relPath: 'Music/' + n + '.mp3', title: n, artist: 'Ann', hasCover: true });
let answer = () => null;
const body = (path) => path === '/settings/public' ? { sharedScreens: true } : path === '/albums' ? [{ id: 5, name: 'Home', itemCount: 1 }] :
  path.indexOf('/items') > 0 ? [{ relPath: 'a.jpg' }] :
  path.indexOf('/music/albums') === 0 ? { albums: [{ albumKey: 'k 1', title: 'Blue', albumArtist: 'Ann', trackCount: 3 }], total: 1 } :
  path.indexOf('/music/artists') === 0 ? { artists: [{ name: 'Ann & Co', trackCount: 3 }], total: 1 } :
  path.indexOf('/music/playlists?') === 0 ? { playlists: [{ name: 'Slow/Sunday', trackCount: 2 }] } :
  path.indexOf('/music/playlists/') === 0 ? { tracks: [{ missing: true, title: 'gone' }, track('four')] } :
  path.indexOf('/music/tracks') === 0 ? { tracks: ['one', 'two', 'three'].map(track), total: 3 } :
  path.indexOf('/music/gain') === 0 ? { gain: null } : {};
global.document = document;
global.window = {
  document,
  location: { search: '?night=off', protocol: 'http:', host: 'quark.local' },
  localStorage: { getItem: () => saved, setItem(_, v) { saved = v; } },
  setTimeout: (fn, ms) => timers.push({ fn, ms }),
  clearTimeout() {},
  QuarkQr: { svg: (text) => text },
  fetch: (url, init) => {
    const path = url.replace('/api/v1', '');
    calls.push(init.method + ' ' + path + ' ' + init.headers.Authorization);
    const a = answer(path) || { status: 200, body: body(path) };
    if (a.down) return Promise.reject(new Error('down'));
    return Promise.resolve({ status: a.status, headers: { get: () => null }, text: () => Promise.resolve(JSON.stringify(a.body || {})) });
  },
};
global.window.QuarkPlayer = require('./assets/player.js');
require('./assets/frame.js');
const later = () => new Promise((resolve) => setTimeout(resolve, 5));
const tap = async (id) => { el(id).onclick(events); await later(); };
const rows = () => el('player-list').children.map((li) => li.children[0]);
const pick = async (label) => { rows().filter((b) => b.textContent === label)[0].onclick(events); await later(); };
const strip = () => el('player-strip');
const key = async (label) => { strip().children.filter((b) => b.attributes['aria-label'] === label)[0].onclick(events); await later(); };
const title = () => strip().children[0].children[1].children[0].textContent;
const says = () => el('status').textContent;
const out = {};
(async () => {
  await later();
  el('menu').hidden = false;
  await tap('menu-player');
  STEPS
  process.stdout.write(JSON.stringify(out));
})().catch((e) => { console.error(e); process.exit(1); });`

// runPlayer runs steps on playerPage and decodes what they put in out.
func runPlayer(t *testing.T, steps string) map[string]any {
	t.Helper()
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	out, err := exec.Command(node, "-e", strings.Replace(playerPage, "STEPS", steps, 1)).Output()
	if exitErr, ok := err.(*exec.ExitError); ok {
		t.Fatalf("node failed: %v\n%s", err, exitErr.Stderr)
	}
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	return got
}

func expect(t *testing.T, got, want map[string]any) {
	t.Helper()
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %v, want %v", k, got[k], v)
		}
	}
}

// Loudness only ever comes down, and the volume moves in tenths between silent and full.
func TestPlayerVolume(t *testing.T) {
	out := nodeEval(t, `
const p = require('./assets/player.js');
process.stdout.write(JSON.stringify({
  quieter: Math.round(p.gainScale({ trackGainDb: -6 }) * 1000) / 1000, never: p.gainScale({ trackGainDb: 4 }), untagged: p.gainScale(null),
  up: p.stepped(0.7, 1), down: p.stepped(0.3, -1), full: p.stepped(1, 1), silent: p.stepped(0, -1),
}));`)
	var got map[string]any
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	expect(t, got, map[string]any{
		"quieter": 0.501, "never": 1.0, "untagged": 1.0, "up": 0.8, "down": 0.2, "full": 1.0, "silent": 0.0,
	})
}

// Picking an album plays it as the person showing and goes back to the photos, which never stopped, with the strip
// over them. Nothing is sent to the phone's Now playing.
func TestPlayerPlaysAnAlbumOverTheSlideshow(t *testing.T) {
	got := runPlayer(t, `
  out.album = rows()[0].textContent;
  await pick('Blue');
  Object.assign(out, { src: audio.src, volume: audio.volume, title: title(), panel: el('player').hidden, strip: strip().hidden,
    body: document.body.className, show: el('show').hidden, music: el('music').hidden,
    asked: calls.some((c) => c === 'GET /music/tracks?albumKey=k%201&offset=0&limit=200 Bearer a1'),
    phone: calls.some((c) => c.indexOf('now-playing') >= 0) });
  await key('Next');
  out.next = title();
  await key('Previous');
  out.previous = title();
  await key('Pause');
  out.paused = audio.paused;
  await key('Play');
  out.resumed = !audio.paused;
  audio.ended = true; audio.pause(); audio.onended(); audio.ended = false;
  await later();
  out.then = title() + ' ' + !audio.paused;`)
	expect(t, got, map[string]any{
		"album": "Blue", "src": "/api/v1/files/download?filePath=Music%2Fone.mp3&token=a1", "volume": 0.7, "title": "one",
		"panel": true, "strip": false, "body": "playing", "show": false, "music": true, "asked": true, "phone": false,
		"next": "two", "previous": "one", "paused": true, "resumed": true, "then": "two true",
	})
}

// An artist opens their albums with everything by them first; a playlist plays without the tracks it has lost.
func TestPlayerBrowsesArtistsAndPlaylists(t *testing.T) {
	got := runPlayer(t, `
  await tap('player-artists');
  await pick('Ann & Co');
  out.artist = rows().map((b) => b.textContent).join('|');
  await pick('Play everything by Ann & Co');
  out.all = calls.some((c) => c.indexOf('GET /music/tracks?artist=Ann%20%26%20Co&') === 0);
  await tap('player-open');
  await tap('player-playlists');
  await pick('Slow/Sunday');
  out.playlist = calls.some((c) => c.indexOf('GET /music/playlists/Slow%2FSunday?') === 0);
  out.title = title();`)
	expect(t, got, map[string]any{
		"artist": "Play everything by Ann & Co|Blue", "all": true, "playlist": true, "title": "four",
	})
}

// A tap on Someone else stops the sound at once and leaves nothing of the last person behind, and an answer that was
// still on its way to them starts nothing (#3438).
func TestPlayerStopsWhenThePersonChanges(t *testing.T) {
	for name, act := range map[string]string{
		"playing": `await pick('Blue'); el('menu-people').onclick(events);`,
		"loading": `rows()[0].onclick(events); el('menu-people').onclick(events);`,
		"signed out": `await pick('Blue'); answer = (path) => path.indexOf('/music/gain') === 0 ? { status: 401 } : null;
      await key('Next');`,
	} {
		t.Run(name, func(t *testing.T) {
			got := runPlayer(t, act+`
  const check = () => (audio.paused && audio.src === undefined && strip().hidden && el('player').hidden &&
    title() === '' && rows().length === 0 && document.body.className === '');
  out.now = check();
  await later();
  out.after = check();`)
			expect(t, got, map[string]any{"now": true, "after": true})
		})
	}
}

// A file the browser cannot play is passed over quietly, and an album of nothing else stops instead of going round.
func TestPlayerPassesOverWhatItCannotPlay(t *testing.T) {
	got := runPlayer(t, `
  await pick('Blue');
  audio.error = { code: 4 };
  audio.onerror(); await later();
  out.next = title();
  audio.onerror(); await later();
  audio.onerror(); await later();
  Object.assign(out, { strip: strip().hidden, says: says() });`)
	expect(t, got, map[string]any{
		"next": "two", "strip": true, "says": "None of these tracks can play on this screen.",
	})
}

// When Quark goes away mid-song the player keeps its place and tries again by itself.
func TestPlayerWaitsForQuark(t *testing.T) {
	got := runPlayer(t, `
  await pick('Blue');
  audio.onplaying(); audio.currentTime = 42; audio.error = { code: 2 };
  answer = () => ({ down: true });
  audio.onerror(); await later();
  out.says = says();
  timers.filter((x) => x.ms === 30000).pop().fn(); await later();
  out.still = title() + ' ' + says();
  answer = () => null;
  audio.currentTime = 0;
  timers.filter((x) => x.ms === 30000).pop().fn(); await later();
  audio.onloadedmetadata();
  Object.assign(out, { title: title(), at: audio.currentTime, playing: !audio.paused, quiet: says() });`)
	expect(t, got, map[string]any{
		"says": "Can't reach Quark. Trying again soon.", "still": "one Can't reach Quark. Trying again soon.",
		"title": "one", "at": 42.0, "playing": true, "quiet": "",
	})
}
