package music_test

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"reflect"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/music"
)

// fakeLyricsService is a stand-in for the lyrics service that records every
// request it gets.
type fakeLyricsService struct {
	*httptest.Server
	mu       sync.Mutex
	requests []*http.Request
}

func newFakeLyricsService(t *testing.T, handler http.HandlerFunc) *fakeLyricsService {
	t.Helper()
	fake := &fakeLyricsService{}
	fake.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fake.mu.Lock()
		fake.requests = append(fake.requests, r.Clone(context.Background()))
		fake.mu.Unlock()
		handler(w, r)
	}))
	t.Cleanup(fake.Close)
	return fake
}

func (f *fakeLyricsService) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.requests)
}

// service returns a lookup service aimed at the fake, with its own cache.
func (f *fakeLyricsService) service(t *testing.T, timeout time.Duration) *music.LyricsLookupService {
	t.Helper()
	return music.NewLyricsLookupService(music.LyricsLookupServiceParams{
		BaseURL:  f.URL,
		CacheDir: t.TempDir(),
		Timeout:  timeout,
	})
}

func jsonAnswer(status int, body string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}
}

const foundAnswer = `{"id":7,"trackName":"The Chain","artistName":"Fleetwood Mac","albumName":"Rumours","duration":269,
	"instrumental":false,"plainLyrics":"Listen to the wind blow\nWatch the sun rise\n",
	"syncedLyrics":"[00:27.10] Listen to the wind blow\n[00:31.50] Watch the sun rise\n","lyricsfile":"version: '1.0'"}`

var chainQuery = music.LyricsLookupQuery{Title: " The Chain ", Artist: "Fleetwood Mac", Album: "Rumours", DurationSeconds: 269}

func lookup(s *music.LyricsLookupService, relPath string, q music.LyricsLookupQuery) (music.LyricsLookupResult, error) {
	return s.Lookup(music.LookupParams{Ctx: context.Background(), UserID: 1, RelPath: relPath, Query: q})
}

func TestLyricsLookup_FoundSendsOnlyTheSong(t *testing.T) {
	fake := newFakeLyricsService(t, jsonAnswer(http.StatusOK, foundAnswer))
	svc := fake.service(t, 0)

	got, err := lookup(svc, "private/My Secret Folder/01 chain.mp3", chainQuery)
	if err != nil {
		t.Fatal(err)
	}
	want := music.LyricsLookupResult{Status: music.LyricsLookupFound, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 27100, Text: "Listen to the wind blow"}, {TimeMs: 31500, Text: "Watch the sun rise"},
	}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("result = %#v, want %#v", got, want)
	}

	if fake.count() != 1 {
		t.Fatalf("requests = %d, want 1", fake.count())
	}
	req := fake.requests[0]
	if req.Method != http.MethodGet || req.URL.Path != "/api/get" {
		t.Errorf("request = %s %s, want GET /api/get", req.Method, req.URL.Path)
	}
	wantQuery := map[string]string{"track_name": "The Chain", "artist_name": "Fleetwood Mac", "album_name": "Rumours", "duration": "269"}
	gotQuery := map[string]string{}
	for k, v := range req.URL.Query() {
		gotQuery[k] = strings.Join(v, ",")
	}
	if !reflect.DeepEqual(gotQuery, wantQuery) {
		t.Errorf("query = %v, want %v", gotQuery, wantQuery)
	}
	// Nothing but what a plain GET needs: no cookie, no credentials, no
	// referrer, nothing naming the household.
	var headers []string
	for name := range req.Header {
		headers = append(headers, name)
	}
	sort.Strings(headers)
	if want := []string{"Accept", "Accept-Encoding", "User-Agent"}; !reflect.DeepEqual(headers, want) {
		t.Errorf("headers = %v, want %v", headers, want)
	}
	if ua := req.Header.Get("User-Agent"); !strings.HasPrefix(ua, "Quark/") || !strings.HasSuffix(ua, "(https://github.com/autobutler-org/quark)") {
		t.Errorf("User-Agent = %q", ua)
	}
	if raw := req.URL.RawQuery + req.Header.Get("User-Agent"); strings.Contains(raw, "Secret") || strings.Contains(raw, "mp3") {
		t.Errorf("the file's path leaked into the request: %q", raw)
	}
}

func TestLyricsLookup_OptionalFieldsLeftOut(t *testing.T) {
	fake := newFakeLyricsService(t, jsonAnswer(http.StatusOK, foundAnswer))
	svc := fake.service(t, 0)
	if _, err := lookup(svc, "a.mp3", music.LyricsLookupQuery{Title: "Song", Artist: "Band", DurationSeconds: 7200}); err != nil {
		t.Fatal(err)
	}
	if got := fake.requests[0].URL.RawQuery; got != "artist_name=Band&track_name=Song" {
		t.Errorf("query = %q, want only the title and artist", got)
	}
}

func TestLyricsLookup_OneRequestPerTrack(t *testing.T) {
	fake := newFakeLyricsService(t, jsonAnswer(http.StatusOK, foundAnswer))
	svc := fake.service(t, 0)
	for range 3 {
		if _, err := lookup(svc, "a.mp3", chainQuery); err != nil {
			t.Fatal(err)
		}
	}
	if fake.count() != 1 {
		t.Errorf("requests after three identical lookups = %d, want 1", fake.count())
	}
	// Corrected details are a new question.
	other := chainQuery
	other.Artist = "Fleetwood Mac (band)"
	if _, err := lookup(svc, "a.mp3", other); err != nil {
		t.Fatal(err)
	}
	if fake.count() != 2 {
		t.Errorf("requests after a corrected lookup = %d, want 2", fake.count())
	}
}

func TestLyricsLookup_Answers(t *testing.T) {
	cases := []struct {
		name    string
		handler http.HandlerFunc
		timeout time.Duration
		want    music.LyricsLookupStatus
		wantErr error
		// cached is whether a second identical lookup sends nothing.
		cached bool
	}{
		{
			name:    "not found",
			handler: jsonAnswer(http.StatusNotFound, `{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}`),
			want:    music.LyricsLookupNotFound, cached: true,
		},
		{
			name:    "instrumental",
			handler: jsonAnswer(http.StatusOK, `{"instrumental":true,"plainLyrics":null,"syncedLyrics":null}`),
			want:    music.LyricsLookupInstrumental, cached: true,
		},
		{
			name:    "plain only",
			handler: jsonAnswer(http.StatusOK, `{"instrumental":false,"plainLyrics":"One\nTwo","syncedLyrics":null}`),
			want:    music.LyricsLookupFound, cached: true,
		},
		{
			name:    "found but empty",
			handler: jsonAnswer(http.StatusOK, `{"instrumental":false,"plainLyrics":"","syncedLyrics":""}`),
			want:    music.LyricsLookupNotFound, cached: true,
		},
		{
			name: "timeout",
			handler: func(w http.ResponseWriter, r *http.Request) {
				select {
				case <-r.Context().Done():
				case <-time.After(2 * time.Second):
				}
			},
			timeout: 50 * time.Millisecond,
			wantErr: music.ErrLyricsLookupTimeout,
		},
		{
			name: "oversized",
			handler: jsonAnswer(http.StatusOK,
				`{"instrumental":false,"plainLyrics":"`+strings.Repeat("la ", music.MaxLyricsBytes/3+1)+`","syncedLyrics":null}`),
			wantErr: music.ErrLyricsLookupUpstream,
		},
		{
			name:    "malformed",
			handler: jsonAnswer(http.StatusOK, `<html>Service temporarily unavailable</html>`),
			wantErr: music.ErrLyricsLookupUpstream,
		},
		{
			name:    "wrong shape",
			handler: jsonAnswer(http.StatusOK, `{"instrumental":"no","plainLyrics":["a"],"syncedLyrics":7}`),
			wantErr: music.ErrLyricsLookupUpstream,
		},
		{
			name:    "server error",
			handler: jsonAnswer(http.StatusInternalServerError, `{"name":"UnknownError"}`),
			wantErr: music.ErrLyricsLookupUpstream,
		},
		{
			name: "redirect is not followed",
			handler: func(w http.ResponseWriter, r *http.Request) {
				http.Redirect(w, r, "http://elsewhere.invalid/api/get?"+r.URL.RawQuery, http.StatusFound)
			},
			wantErr: music.ErrLyricsLookupUpstream,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fake := newFakeLyricsService(t, tc.handler)
			svc := fake.service(t, tc.timeout)
			got, err := lookup(svc, "a.mp3", chainQuery)
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("err = %v, want %v", err, tc.wantErr)
			}
			if err != nil && strings.Contains(err.Error(), "Chain") {
				t.Errorf("the error names the song: %v", err)
			}
			if got.Status != tc.want {
				t.Errorf("status = %q, want %q", got.Status, tc.want)
			}
			_, _ = lookup(svc, "a.mp3", chainQuery)
			wantRequests := 2
			if tc.cached {
				wantRequests = 1
			}
			if fake.count() != wantRequests {
				t.Errorf("requests after a second lookup = %d, want %d", fake.count(), wantRequests)
			}
		})
	}
}

func TestLyricsLookup_RefusesWithoutTitleAndArtist(t *testing.T) {
	fake := newFakeLyricsService(t, jsonAnswer(http.StatusOK, foundAnswer))
	svc := fake.service(t, 0)
	for _, q := range []music.LyricsLookupQuery{
		{Title: "", Artist: "Band"},
		{Title: "Song", Artist: "  "},
		{Title: strings.Repeat("x", 600), Artist: "Band"},
		{Title: "Song", Artist: "Band", Album: "\xff\xfe"},
	} {
		if _, err := lookup(svc, "a.mp3", q); !errors.Is(err, music.ErrLyricsLookupInvalid) {
			t.Errorf("%+v: err = %v, want ErrLyricsLookupInvalid", q, err)
		}
	}
	if fake.count() != 0 {
		t.Errorf("requests = %d, want 0", fake.count())
	}
}

func TestLyricsLookup_HonorsRetryAfter(t *testing.T) {
	fake := newFakeLyricsService(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Retry-After", "120")
		w.WriteHeader(http.StatusTooManyRequests)
	})
	svc := fake.service(t, 0)
	_, err := lookup(svc, "a.mp3", chainQuery)
	throttled, ok := errors.AsType[*music.LyricsLookupThrottledError](err)
	if !ok || throttled.RetryAfter != 2*time.Minute {
		t.Fatalf("err = %v, want throttled for 2m", err)
	}
	// Until then nothing is sent, for any track.
	_, err = lookup(svc, "b.mp3", music.LyricsLookupQuery{Title: "Other", Artist: "Band"})
	if _, ok := errors.AsType[*music.LyricsLookupThrottledError](err); !ok {
		t.Errorf("second lookup err = %v, want throttled", err)
	}
	if fake.count() != 1 {
		t.Errorf("requests = %d, want 1", fake.count())
	}
}

func TestLyricsLookup_PerPersonRateLimit(t *testing.T) {
	fake := newFakeLyricsService(t, jsonAnswer(http.StatusNotFound, `{}`))
	svc := fake.service(t, 0)
	var throttled int
	for i := range 12 {
		_, err := lookup(svc, "a.mp3", music.LyricsLookupQuery{Title: "Song " + string(rune('a'+i)), Artist: "Band"})
		if _, ok := errors.AsType[*music.LyricsLookupThrottledError](err); ok {
			throttled++
		} else if err != nil {
			t.Fatal(err)
		}
	}
	if throttled == 0 || fake.count() > 6 {
		t.Errorf("12 quick lookups: %d throttled, %d sent; want a burst of about 5 sent and the rest refused", throttled, fake.count())
	}
	// Someone else is not held back by them.
	if _, err := svc.Lookup(music.LookupParams{Ctx: context.Background(), UserID: 2, RelPath: "b.mp3", Query: chainQuery}); err != nil {
		t.Errorf("another person's lookup: %v", err)
	}
}

func TestFormatLRC(t *testing.T) {
	synced := music.FormatLRC([]music.LyricLine{{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3_723_456, Text: ""}}, true)
	if want := "[00:01.50]Hello\n[62:03.45]\n"; synced != want {
		t.Errorf("synced = %q, want %q", synced, want)
	}
	plain := music.FormatLRC([]music.LyricLine{{Text: "One"}, {Text: ""}, {Text: "Two"}}, false)
	if want := "One\n\nTwo\n"; plain != want {
		t.Errorf("plain = %q, want %q", plain, want)
	}
}
