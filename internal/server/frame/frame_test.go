package frame_test

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/server/frame"
	"github.com/gin-gonic/gin"
)

func engine() *gin.Engine {
	gin.SetMode(gin.TestMode)
	e := gin.New()
	frame.Register(e)
	return e
}

func get(e *gin.Engine, target string, header ...string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, target, nil)
	for i := 0; i+1 < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	return rec
}

func TestServesThePageAndItsAssets(t *testing.T) {
	cases := []struct {
		target      string
		contentType string
		contains    string
	}{
		{"/frame", "text/html", "<title>Quark Frame</title>"},
		{"/frame/", "text/html", "<title>Quark Frame</title>"},
		{"/frame/frame.js", "javascript", "deriveAuthKey"},
		{"/frame/qr.js", "javascript", "QuarkQr"},
		{"/frame/agenda.js", "javascript", "QuarkAgenda"},
		{"/frame/now-playing.js", "javascript", "QuarkNowPlaying"},
		{"/frame/player.js", "javascript", "QuarkPlayer"},
		{"/frame/player.css", "text/css", "#player-strip"},
		{"/frame/frame.css", "text/css", "object-fit: contain"},
		{"/frame/manifest.webmanifest", "application/manifest+json", `"start_url": "/frame"`},
	}
	e := engine()
	for _, tc := range cases {
		t.Run(tc.target, func(t *testing.T) {
			rec := get(e, tc.target)
			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, want 200", rec.Code)
			}
			if got := rec.Header().Get("Content-Type"); !strings.Contains(got, tc.contentType) {
				t.Errorf("Content-Type = %q, want it to contain %q", got, tc.contentType)
			}
			if !strings.Contains(rec.Body.String(), tc.contains) {
				t.Errorf("body does not contain %q", tc.contains)
			}
			if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
				t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
			}
		})
	}
}

func TestOnlyKnownAssetsAreServed(t *testing.T) {
	e := engine()
	for _, target := range []string{
		"/frame/missing.js",
		"/frame/frame.txt",
		"/frame/%2e%2e/helpers.go",
		"/frame/assets/frame.js/../../frame.go",
		"/frame/helpers.go",
	} {
		if rec := get(e, target); rec.Code != http.StatusNotFound && rec.Code != http.StatusMovedPermanently {
			t.Errorf("GET %s = %d, want 404", target, rec.Code)
		}
	}
}

func TestAssetsRevalidateWithAnETag(t *testing.T) {
	e := engine()
	first := get(e, "/frame/frame.js")
	etag := first.Header().Get("ETag")
	if etag == "" {
		t.Fatal("no ETag on the first response")
	}
	if got := first.Header().Get("Cache-Control"); got != "no-cache" {
		t.Errorf("Cache-Control = %q, want no-cache", got)
	}
	second := get(e, "/frame/frame.js", "If-None-Match", etag)
	if second.Code != http.StatusNotModified {
		t.Fatalf("status with a matching ETag = %d, want 304", second.Code)
	}
	if second.Body.Len() != 0 {
		t.Errorf("a 304 carried %d body bytes", second.Body.Len())
	}
}

// The page exists because the Flutter web client is too heavy for a small screen (#3018), so its weight is a
// requirement and not a nicety. The budget is a ceiling on everything the page loads before it signs in. It was 40 KB
// until the clock and night mode (#3021) took the page to about 44 KB, and playing several albums (#4721) to about
// 47 KB. It was 48 KB until the calendar mode's hooks (#4719) took the page to about 51 KB, and 52 KB until Now
// playing's (#4720) took it to about 55 KB; the calendar itself, agenda.js, and the Now playing view, now-playing.js,
// are left out, because the page loads each only when someone picks it. Asking a phone before leaving the album or
// signing out, with its help screen (#4722), took it to about 58 KB, and Now playing's play/pause and next (#4730),
// whose code is in now-playing.js, to about 59 KB. It was 60 KB until the reminder banner (#4855), which every mode
// shows and so cannot wait for a pick, took it to about 62 KB; working out which reminders are due is in agenda.js,
// loaded only once one of the person's events has a reminder. Play music (#5675) took it to about 63 KB; the player,
// player.js and player.css, is loaded only when someone opens it. The Flutter client is some 15 MB.
func TestPageWeightStaysSmall(t *testing.T) {
	const budget = 64 * 1024
	e := engine()
	total := 0
	for _, target := range []string{"/frame", "/frame/frame.js", "/frame/qr.js", "/frame/frame.css", "/frame/manifest.webmanifest"} {
		total += get(e, target).Body.Len()
	}
	if total > budget {
		t.Fatalf("the page loads %d bytes, over the %d byte budget", total, budget)
	}
}

// Comments, quoted text and regular expressions, which may hold anything. An expression follows an opening bracket, a
// comma or an equals sign, which tells it from a division.
var (
	jsProse  = regexp.MustCompile(`(?s)/\*.*?\*/|'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*"|//[^\n]*`)
	jsRegexp = regexp.MustCompile(`([(,=:]\s*)/(?:[^/\\\n\[]|\\.|\[(?:[^\]\\\n]|\\.)*\])+/`)
	// Syntax newer than ES5: arrows, let, const and class, template text, spread, **, ?. and ??, async and for-of.
	newerThanES5 = regexp.MustCompile("=>|\\b(?:let|const|class|async|await|import|export)\\s+[\\w{*]|`|\\.\\.\\.|\\*\\*|\\?\\.[A-Za-z_(\\[]|\\?\\?|\\bfor\\s*\\([^;)]*\\sof\\s")
)

func modernSyntax(source string) string {
	return newerThanES5.FindString(jsRegexp.ReplaceAllString(jsProse.ReplaceAllString(source, "''"), "${1}0"))
}

// A frame's browser can be years old, and one arrow function stops a whole script from loading there.
func TestScriptsStickToES5(t *testing.T) {
	scripts, err := filepath.Glob("assets/*.js")
	if err != nil || len(scripts) == 0 {
		t.Fatalf("no scripts to check: %v", err)
	}
	for _, script := range scripts {
		source, err := os.ReadFile(script)
		if err != nil {
			t.Fatal(err)
		}
		if found := modernSyntax(string(source)); found != "" {
			t.Errorf("%s uses %q, which is newer than ES5", script, found)
		}
	}
	for _, source := range []string{"f(x => x)", "let a = 1;", "const a = 1;", "a = `b`;", "f(...a);", "a?.b", "a ?? b", "for (var a of b) {}", "class A {}"} {
		if modernSyntax(source) == "" {
			t.Errorf("%q passed as ES5", source)
		}
	}
	for _, source := range []string{"a = 'x => y'; // let b", "a = b ? .5 : 1;", "a.replace(/`/g, '')", "for (var a in b) {}"} {
		if found := modernSyntax(source); found != "" {
			t.Errorf("%q failed on %q, but it is ES5", source, found)
		}
	}
}

// The player loads when someone opens it, never with the page.
func TestThePageDoesNotLoadThePlayer(t *testing.T) {
	e := engine()
	if strings.Contains(get(e, "/frame").Body.String(), "/frame/player.") {
		t.Error("the page itself loads the player")
	}
	if !strings.Contains(get(e, "/frame/frame.js").Body.String(), "loadScript('/frame/player.js'") {
		t.Error("frame.js does not load the player on demand")
	}
}
