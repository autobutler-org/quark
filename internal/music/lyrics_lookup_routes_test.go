package music_test

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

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
	req := httptest.NewRequest(method, "/api/v0/music/lyrics/lookup"+path, reader)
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
