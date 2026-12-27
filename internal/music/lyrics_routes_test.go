package music_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func TestLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	// The tracks are not real audio, so their tags are unreadable and the
	// sidecars are all there is.
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("[ti:Song]\n[00:01.50]Hello\n[00:03.00]World"))
	write(t, h.files, "shared/quiet.mp3", []byte("not audio"))
	write(t, h.files, "shared/quiet.wav", []byte("not audio"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.lrc", []byte("[00:01.00]Secret"))
	h.as(h.member)

	var got music.LyricsResponse
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("status = %d, want 200", code)
	}
	want := &music.Lyrics{Source: music.LyricsSourceLRC, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"},
	}}
	if !reflect.DeepEqual(got.Lyrics, want) {
		t.Errorf("lyrics = %#v, want %#v", got.Lyrics, want)
	}
	if got.Editable || got.CanEmbed {
		t.Errorf("read-only member got editable=%v canEmbed=%v, want false/false", got.Editable, got.CanEmbed)
	}

	got = music.LyricsResponse{Lyrics: &music.Lyrics{}}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.mp3", &got); code != http.StatusOK || got.Lyrics != nil {
		t.Errorf("no lyrics: status %d, lyrics %#v; want 200 and null", code, got.Lyrics)
	}
	if got.Editable || got.CanEmbed {
		t.Errorf("read-only member on quiet.mp3 got editable=%v canEmbed=%v, want false/false", got.Editable, got.CanEmbed)
	}

	// Admin has write access: MP3 supports embedding tags while WAV does not.
	h.as(h.admin)
	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.mp3", &got); code != http.StatusOK {
		t.Fatalf("admin mp3 status = %d, want 200", code)
	}
	if !got.Editable || !got.CanEmbed {
		t.Errorf("admin mp3 got editable=%v canEmbed=%v, want true/true", got.Editable, got.CanEmbed)
	}

	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.wav", &got); code != http.StatusOK {
		t.Fatalf("admin wav status = %d, want 200", code)
	}
	if !got.Editable || got.CanEmbed {
		t.Errorf("admin wav got editable=%v canEmbed=%v, want true/false", got.Editable, got.CanEmbed)
	}

	h.as(h.member)
	for query, want := range map[string]int{
		"relPath=private/song.mp3": http.StatusNotFound,
		"relPath=shared/gone.mp3":  http.StatusNotFound,
		"relPath=shared/song.lrc":  http.StatusBadRequest,
		"":                         http.StatusBadRequest,
	} {
		if code := h.get(t, "/api/v1/music/lyrics?"+query, nil); code != want {
			t.Errorf("%q: status = %d, want %d", query, code, want)
		}
	}
}

func readFile(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestParseLyricsText(t *testing.T) {
	lines, synced, err := music.ParseLyricsText("[ar:Someone]\n[00:03.00]World\n[00:01.50]Hello\n")
	want := []music.LyricLine{{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"}}
	if err != nil || !synced || !reflect.DeepEqual(lines, want) {
		t.Errorf("timed text = %v, synced %v, err %v; want %v synced", lines, synced, err, want)
	}
	lines, synced, err = music.ParseLyricsText("\nHello\n\nWorld\n\n")
	want = []music.LyricLine{{Text: "Hello"}, {Text: ""}, {Text: "World"}}
	if err != nil || synced || !reflect.DeepEqual(lines, want) {
		t.Errorf("plain text = %v, synced %v, err %v; want %v plain", lines, synced, err, want)
	}
	for name, tc := range map[string]struct {
		text string
		want error
	}{
		"empty":          {"", music.ErrLyricsEmpty},
		"blank lines":    {" \n\n\t\n", music.ErrLyricsEmpty},
		"only times":     {"[00:01.00]\n[00:02.00]\n", music.ErrLyricsEmpty},
		"too many bytes": {strings.Repeat("a", music.MaxLyricsBytes+1), music.ErrLyricsTooLong},
		"too many lines": {strings.Repeat("la\n", 2000), music.ErrLyricsTooLong},
		"not UTF-8":      {"caf\xe9", music.ErrLyricsInvalid},
		"NUL byte":       {"la\x00la", music.ErrLyricsInvalid},
	} {
		if _, _, err := music.ParseLyricsText(tc.text); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
	}
}

func TestSaveLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	audio := []byte("not audio")
	write(t, h.files, "shared/song.mp3", audio)
	write(t, h.files, "shared/song.txt", []byte("Old words"))
	events, cancel := h.bus.Subscribe("test")
	defer cancel()

	body := map[string]any{"relPath": "shared/song.mp3", "text": "Hello\nWorld"}
	var got music.LyricsResponse
	if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", body, &got); code != http.StatusOK {
		t.Fatalf("PUT = %d, want 200", code)
	}
	want := &music.Lyrics{Source: music.LyricsSourceLRC, Lines: []music.LyricLine{{Text: "Hello"}, {Text: "World"}}}
	if !reflect.DeepEqual(got.Lyrics, want) || !got.Editable || !got.CanEmbed {
		t.Errorf("PUT answered %#v editable=%v canEmbed=%v, want %#v true true", got.Lyrics, got.Editable, got.CanEmbed, want)
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "Hello\nWorld\n" {
		t.Errorf("song.lrc = %q", text)
	}
	if evt := <-events; evt.Kind != eventbus.EventUpload || evt.Path != "shared/song.lrc" {
		t.Errorf("event = %+v, want an upload of shared/song.lrc", evt)
	}

	// Pasted .lrc text replaces the file and comes back synced, and is what
	// a read answers from then on, ahead of the .txt.
	body["text"] = "[00:03.00]World\r\n[00:01.50]Hello\r\n"
	if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", body, &got); code != http.StatusOK {
		t.Fatalf("second PUT = %d, want 200", code)
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "[00:01.50]Hello\n[00:03.00]World\n" {
		t.Errorf("song.lrc after the second save = %q", text)
	}
	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("GET = %d, want 200", code)
	}
	want = &music.Lyrics{Source: music.LyricsSourceLRC, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"},
	}}
	if !reflect.DeepEqual(got.Lyrics, want) {
		t.Errorf("GET after save = %#v, want %#v", got.Lyrics, want)
	}
	if text := readFile(t, h.files, "shared/song.mp3"); text != string(audio) {
		t.Errorf("the audio file changed: %q", text)
	}

	// An existing file with the extension in capitals is the one replaced.
	write(t, h.files, "shared/loud.mp3", audio)
	write(t, h.files, "shared/loud.LRC", []byte("Old"))
	body = map[string]any{"relPath": "shared/loud.mp3", "text": "New"}
	if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", body, nil); code != http.StatusOK {
		t.Fatalf("PUT over .LRC = %d, want 200", code)
	}
	if text := readFile(t, h.files, "shared/loud.LRC"); text != "New\n" {
		t.Errorf("loud.LRC = %q, want the new lyrics", text)
	}

	for name, tc := range map[string]struct {
		body any
		want int
	}{
		"no words":      {map[string]any{"relPath": "shared/song.mp3", "text": " \n"}, http.StatusBadRequest},
		"not audio":     {map[string]any{"relPath": "shared/song.txt", "text": "la"}, http.StatusBadRequest},
		"no path":       {map[string]any{"text": "la"}, http.StatusBadRequest},
		"not JSON":      {"la", http.StatusBadRequest},
		"missing track": {map[string]any{"relPath": "shared/gone.mp3", "text": "la"}, http.StatusNotFound},
		"too long": {
			map[string]any{"relPath": "shared/song.mp3", "text": strings.Repeat("a", music.MaxLyricsBytes+1)},
			http.StatusRequestEntityTooLarge,
		},
		"body past the cap": {
			map[string]any{"relPath": "shared/song.mp3", "text": strings.Repeat("a", 9*music.MaxLyricsBytes)},
			http.StatusRequestEntityTooLarge,
		},
	} {
		if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", tc.body, nil); code != tc.want {
			t.Errorf("%s: PUT = %d, want %d", name, code, tc.want)
		}
	}
}

func TestLyricsEditRoutes_NeedWriteAccess(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("Kept"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.lrc", []byte("Secret"))
	h.as(h.member)

	for relPath, want := range map[string]int{
		"shared/song.mp3":  http.StatusForbidden,
		"private/song.mp3": http.StatusNotFound,
	} {
		body := map[string]any{"relPath": relPath, "text": "Mine"}
		if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", body, nil); code != want {
			t.Errorf("member PUT %s = %d, want %d", relPath, code, want)
		}
		if code := h.send(t, http.MethodDelete, "/api/v1/music/lyrics?relPath="+relPath, nil); code != want {
			t.Errorf("member DELETE %s = %d, want %d", relPath, code, want)
		}
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "Kept" {
		t.Errorf("shared/song.lrc = %q, want it untouched", text)
	}

	// Write access on the folder is enough.
	testkit.GrantPathAccess(t, h.database, h.member.UserID, "shared", accessutil.Write)
	body := map[string]any{"relPath": "shared/song.mp3", "text": "Mine"}
	if code := h.sendJSON(t, http.MethodPut, "/api/v1/music/lyrics", body, nil); code != http.StatusOK {
		t.Errorf("member with write access PUT = %d, want 200", code)
	}
}

func TestDeleteLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("[00:01.00]Timed"))
	write(t, h.files, "shared/song.txt", []byte("Plain"))
	write(t, h.files, "shared/quiet.mp3", []byte("not audio"))
	events, cancel := h.bus.Subscribe("test")
	defer cancel()

	if code := h.send(t, http.MethodDelete, "/api/v1/music/lyrics?relPath=shared/song.mp3", nil); code != http.StatusNoContent {
		t.Fatalf("DELETE = %d, want 204", code)
	}
	ctx := context.Background()
	if _, err := h.files.Stat(ctx, "shared/song.lrc"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("song.lrc after DELETE: err = %v, want not found", err)
	}
	trashed, err := h.files.(vfs.Trasher).ListTrash(ctx)
	if err != nil || len(trashed) != 1 || trashed[0].OriginalPath != "shared/song.lrc" {
		t.Errorf("trash = %+v, err %v; want shared/song.lrc", trashed, err)
	}
	var kinds []eventbus.EventKind
	for range 2 {
		evt := <-events
		kinds = append(kinds, evt.Kind)
		if evt.Kind == eventbus.EventDelete && evt.Path != "shared/song.lrc" {
			t.Errorf("delete event path = %q, want shared/song.lrc", evt.Path)
		}
	}
	if want := []eventbus.EventKind{eventbus.EventTrashChanged, eventbus.EventDelete}; !reflect.DeepEqual(kinds, want) {
		t.Errorf("events = %v, want %v", kinds, want)
	}

	// The .txt beside the track stays, and is what a read answers with next.
	var got music.LyricsResponse
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("GET = %d, want 200", code)
	}
	if got.Lyrics == nil || got.Lyrics.Source != music.LyricsSourceText {
		t.Errorf("GET after DELETE = %#v, want the .txt lyrics", got.Lyrics)
	}

	for query, want := range map[string]int{
		"relPath=shared/song.mp3":  http.StatusNotFound, // already removed
		"relPath=shared/quiet.mp3": http.StatusNotFound,
		"relPath=shared/gone.mp3":  http.StatusNotFound,
		"relPath=shared/song.txt":  http.StatusBadRequest,
		"":                         http.StatusBadRequest,
	} {
		if code := h.send(t, http.MethodDelete, "/api/v1/music/lyrics?"+query, nil); code != want {
			t.Errorf("DELETE %q = %d, want %d", query, code, want)
		}
	}
}

// lookupHarness serves the lyrics lookup routes against a fake lyrics
// service, as an admin or as a member who may only read "shared".
type lookupHarness struct {
	engine    *gin.Engine
	principal *accessutil.Principal
	admin     accessutil.Principal
	member    accessutil.Principal
	files     vfs.VFS
	bus       *eventbus.Bus
	fake      *fakeLyricsService
}

func newLookupHarness(t *testing.T, handler http.HandlerFunc) lookupHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	admin := testkit.CreateUser(t, database, "admin")
	if _, err := database.Queries.PromoteToAdmin(context.Background(), "admin"); err != nil {
		t.Fatal(err)
	}
	member := testkit.CreateUser(t, database, "member")
	testkit.GrantPathAccess(t, database, member.ID, "shared", accessutil.Read)
	settings := settingsutil.NewStore(database.Queries)
	h := lookupHarness{
		principal: &accessutil.Principal{UserID: admin.ID, IsAdmin: true},
		admin:     accessutil.Principal{UserID: admin.ID, IsAdmin: true},
		member:    accessutil.Principal{UserID: member.ID},
		files:     store.Files,
		bus:       eventbus.New(),
		fake:      newFakeLyricsService(t, handler),
	}
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *h.principal }),
		// RequireAdmin looks the caller up by name.
		testkit.WithMiddleware(func(c *gin.Context) {
			name := "member"
			if h.principal.IsAdmin {
				name = "admin"
			}
			c = ctxutil.With(c, "username", name)
			c.Next()
		}),
		testkit.WithRouter(music.NewLyricsLookupRouter(music.LyricsLookupDeps{
			Database:    database,
			EventBus:    h.bus,
			Settings:    settings,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
			Lookup:      h.fake.service(t, 0),
		})),
		testkit.WithAdminRouter(database, music.NewLyricsLookupAdminRouter(music.LyricsLookupAdminDeps{
			Settings: settings,
		})),
	)
	return h
}

// send sends body as JSON and decodes a 200 into out. It returns the status.
func (h lookupHarness) send(t *testing.T, method, path string, body, out any) int {
	t.Helper()
	var reader io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(encoded)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(method, "/api/v1/music/lyrics/lookup"+path, reader)
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	if w.Code == http.StatusOK && out != nil {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Code
}

func (h lookupHarness) turnOn(t *testing.T) {
	t.Helper()
	*h.principal = h.admin
	if code := h.send(t, http.MethodPut, "/settings", map[string]any{"enabled": true}, nil); code != http.StatusOK {
		t.Fatalf("turning the lookup on = %d, want 200", code)
	}
}

func lookupBody(relPath string) map[string]any {
	return map[string]any{"relPath": relPath, "title": "The Chain", "artist": "Fleetwood Mac", "album": "Rumours", "durationSeconds": 269.4}
}

func TestLyricsLookupRoutes_OffByDefaultSendsNothing(t *testing.T) {
	h := newLookupHarness(t, jsonAnswer(http.StatusOK, foundAnswer))
	write(t, h.files, "shared/song.mp3", []byte("not audio"))

	var settings music.LyricsLookupSettingsResponse
	if code := h.send(t, http.MethodGet, "/settings", nil, &settings); code != http.StatusOK {
		t.Fatalf("GET settings = %d, want 200", code)
	}
	if want := (music.LyricsLookupSettingsResponse{Enabled: false, Service: "LRCLIB", Host: "lrclib.net"}); settings != want {
		t.Errorf("settings = %+v, want %+v", settings, want)
	}
	if code := h.send(t, http.MethodPost, "", lookupBody("shared/song.mp3"), nil); code != http.StatusForbidden {
		t.Errorf("lookup while off = %d, want 403", code)
	}
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "shared/song.mp3"}, nil); code != http.StatusForbidden {
		t.Errorf("save while off = %d, want 403", code)
	}

	// Only an admin flips the switch; everyone may read it.
	*h.principal = h.member
	if code := h.send(t, http.MethodPut, "/settings", map[string]any{"enabled": true}, nil); code != http.StatusForbidden {
		t.Errorf("member PUT settings = %d, want 403", code)
	}
	if code := h.send(t, http.MethodGet, "/settings", nil, &settings); code != http.StatusOK || settings.Enabled {
		t.Errorf("member GET settings = %d enabled=%v, want 200 and off", code, settings.Enabled)
	}
	if h.fake.count() != 0 {
		t.Errorf("requests to the lyrics service = %d, want 0", h.fake.count())
	}

	// Turning it on sends nothing either, and off again refuses again.
	h.turnOn(t)
	if h.fake.count() != 0 {
		t.Errorf("requests after turning the lookup on = %d, want 0", h.fake.count())
	}
	if code := h.send(t, http.MethodPut, "/settings", map[string]any{"enabled": false}, &settings); code != http.StatusOK || settings.Enabled {
		t.Errorf("turning off = %d enabled=%v", code, settings.Enabled)
	}
	if code := h.send(t, http.MethodPost, "", lookupBody("shared/song.mp3"), nil); code != http.StatusForbidden {
		t.Errorf("lookup after turning off = %d, want 403", code)
	}
	if h.fake.count() != 0 {
		t.Errorf("requests to the lyrics service = %d, want 0", h.fake.count())
	}
}

func TestLyricsLookupRoutes_LookupThenSave(t *testing.T) {
	h := newLookupHarness(t, jsonAnswer(http.StatusOK, foundAnswer))
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	h.turnOn(t)
	events, cancel := h.bus.Subscribe("test")
	defer cancel()

	// A member with read access may look up, and nothing is written.
	*h.principal = h.member
	var found music.LyricsLookupResult
	if code := h.send(t, http.MethodPost, "", lookupBody("shared/song.mp3"), &found); code != http.StatusOK {
		t.Fatalf("lookup = %d, want 200", code)
	}
	wantLines := []music.LyricLine{{TimeMs: 27100, Text: "Listen to the wind blow"}, {TimeMs: 31500, Text: "Watch the sun rise"}}
	if found.Status != music.LyricsLookupFound || !found.Synced || !reflect.DeepEqual(found.Lines, wantLines) {
		t.Errorf("lookup = %+v", found)
	}
	if got := h.fake.requests[0].URL.Query().Get("duration"); got != "269" {
		t.Errorf("duration sent = %q, want 269", got)
	}
	if _, err := h.files.Stat(context.Background(), "shared/song.lrc"); err == nil {
		t.Fatal("a lookup wrote a lyrics file before anyone saved it")
	}
	for body, want := range map[string]int{
		"private/song.mp3": http.StatusNotFound,
		"shared/gone.mp3":  http.StatusNotFound,
		"shared/song.txt":  http.StatusBadRequest,
		"":                 http.StatusBadRequest,
	} {
		if code := h.send(t, http.MethodPost, "", lookupBody(body), nil); code != want {
			t.Errorf("lookup %q = %d, want %d", body, code, want)
		}
	}
	if code := h.send(t, http.MethodPost, "", map[string]any{"relPath": "shared/song.mp3", "title": "Song"}, nil); code != http.StatusBadRequest {
		t.Errorf("lookup with no artist = %d, want 400", code)
	}
	// The member cannot write beside the track.
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "shared/song.mp3"}, nil); code != http.StatusForbidden {
		t.Errorf("read-only save = %d, want 403", code)
	}
	if h.fake.count() != 1 {
		t.Errorf("requests = %d, want 1", h.fake.count())
	}

	*h.principal = h.admin
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "private/song.mp3"}, nil); code != http.StatusNotFound {
		t.Errorf("save with no lookup behind it = %d, want 404", code)
	}
	var saved music.LyricsResponse
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "shared/song.mp3"}, &saved); code != http.StatusOK {
		t.Fatalf("save = %d, want 200", code)
	}
	if saved.Lyrics == nil || saved.Lyrics.Source != music.LyricsSourceLRC || !reflect.DeepEqual(saved.Lyrics.Lines, wantLines) {
		t.Errorf("saved = %+v", saved.Lyrics)
	}
	f, err := h.files.Open(context.Background(), "shared/song.lrc")
	if err != nil {
		t.Fatal(err)
	}
	text, _ := io.ReadAll(f)
	_ = f.Close()
	if want := "[00:27.10]Listen to the wind blow\n[00:31.50]Watch the sun rise\n"; string(text) != want {
		t.Errorf("song.lrc = %q, want %q", text, want)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "shared/song.lrc" {
			t.Errorf("event = %+v, want an upload of shared/song.lrc", evt)
		}
	default:
		t.Error("saving published no event")
	}
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "shared/song.mp3"}, nil); code != http.StatusConflict {
		t.Errorf("second save = %d, want 409", code)
	}
	if h.fake.count() != 1 {
		t.Errorf("requests after saving = %d, want 1", h.fake.count())
	}
}

func TestLyricsLookupRoutes_FailureStatuses(t *testing.T) {
	cases := []struct {
		name    string
		handler http.HandlerFunc
		want    int
	}{
		{"malformed", jsonAnswer(http.StatusOK, `not json`), http.StatusBadGateway},
		{"throttled", func(w http.ResponseWriter, _ *http.Request) {
			w.Header().Set("Retry-After", "30")
			w.WriteHeader(http.StatusServiceUnavailable)
		}, http.StatusTooManyRequests},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := newLookupHarness(t, tc.handler)
			write(t, h.files, "shared/song.mp3", []byte("not audio"))
			h.turnOn(t)
			if code := h.send(t, http.MethodPost, "", lookupBody("shared/song.mp3"), nil); code != tc.want {
				t.Errorf("status = %d, want %d", code, tc.want)
			}
		})
	}

	h := newLookupHarness(t, jsonAnswer(http.StatusNotFound, `{}`))
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	h.turnOn(t)
	var got music.LyricsLookupResult
	if code := h.send(t, http.MethodPost, "", lookupBody("shared/song.mp3"), &got); code != http.StatusOK || got.Status != music.LyricsLookupNotFound {
		t.Errorf("not found = %d %+v, want 200 with status not_found", code, got)
	}
	if code := h.send(t, http.MethodPost, "/save", map[string]any{"relPath": "shared/song.mp3"}, nil); code != http.StatusNotFound {
		t.Errorf("saving a not-found lookup = %d, want 404", code)
	}
}
