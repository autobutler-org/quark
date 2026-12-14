package playback_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// next returns the relPath of the episode after the video at relPath, empty
// when nothing follows.
func (h playbackHarness) next(t *testing.T, relPath string) string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/playback/next?relPath="+url.QueryEscape(relPath), "")
	var upNext playback.UpNext
	if err := json.Unmarshal(w.Body.Bytes(), &upNext); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET next for %s = %d %s: %v", relPath, w.Code, w.Body.String(), err)
	}
	if upNext.Next == nil {
		return ""
	}
	return upNext.Next.RelPath
}

func TestNext_FollowsTheShowsOrder(t *testing.T) {
	h := newTheaterHarness(t)
	for relPath, want := range map[string]string{
		"Media/TV Shows/Show/Season 1/Show S01E02.mkv": "Media/TV Shows/Show/Season 1/Show S01E10.mkv",
		// The last of a season goes on to the next season.
		"Media/TV Shows/Show/Season 1/Show S01E10.mkv": "Media/TV Shows/Show/Season 2/01 - Return.mkv",
		// But not on into Specials, and nothing follows a special.
		"Media/TV Shows/Show/Season 2/01 - Return.mkv":    "",
		"Media/TV Shows/Show/Specials/Show S00E01.mkv":    "",
		"Media/TV Shows/Other.Show.1x03.mkv":              "",
		"Media/Movies/Arrival (2016).mp4":                 "",
		"Media/Movies/Heist (2019)/heist-1080p.mkv":       "",
		"/Media/TV Shows/Show/./Season 1/Show S01E02.mkv": "Media/TV Shows/Show/Season 1/Show S01E10.mkv",
	} {
		if got := h.next(t, relPath); got != want {
			t.Errorf("next after %s = %q, want %q", relPath, got, want)
		}
	}
	for relPath, want := range map[string]int{"Private/Movies/Secret (2020).mp4": 404, "Media/TV Shows/Show/Missing.mkv": 404, "": 400} {
		if w := h.do(http.MethodGet, "/api/v0/playback/next?relPath="+url.QueryEscape(relPath), ""); w.Code != want {
			t.Errorf("bob's next for %q = %d, want %d", relPath, w.Code, want)
		}
	}
	// A video outside any library has nothing after it.
	*h.principal = h.founder
	if got := h.next(t, "Clips/Movie (2001).mp4"); got != "" {
		t.Errorf("next after a video outside a library = %q, want none", got)
	}
}

func TestNext_SkipsWhatTheCallerCannotRead(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	user := testkit.CreateUser(t, database, "bob")
	for _, rel := range []string{
		"users/bob/TV/Show/Show S01E01.mkv",
		"users/bob/TV/Show/Show S01E02.mkv",
		"users/bob/TV/Show/Show S01E03.mkv",
		"users/bob/TV/Show/.hidden/Show S01E01b.mkv",
		"users/bob/TV/Show/Extras/Show S01E01c.mkv",
		"users/bob/TV/Loose S01E01.mkv",
		"users/bob/TV/Loose S01E02.mkv",
		"users/bob/TV/Another S01E01.mkv",
	} {
		if err := store.Files.Write(ctx, rel, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	for _, rel := range []string{"users/bob/TV/Show/Show S01E01.mkv", "users/bob/TV/Show/Show S01E03.mkv", "users/bob/TV/Loose S01E01.mkv", "users/bob/TV/Loose S01E02.mkv"} {
		testkit.GrantPathAccess(t, database, user.ID, rel, accessutil.Read)
	}
	principal := accessutil.Principal{UserID: user.ID}
	h := playbackHarness{
		queries:   database.Queries,
		principal: &principal,
		user:      principal,
		engine: testkit.NewTestEngine(
			testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
			testkit.WithRouter(playback.NewRouter(playback.Deps{
				Database:    database,
				Storage:     store.Service,
				VFSRegistry: store.Registry,
			})),
		),
	}
	if got := h.next(t, "users/bob/TV/Show/Show S01E01.mkv"); got != "users/bob/TV/Show/Show S01E03.mkv" {
		t.Errorf("next after E01 = %q, want E03, skipping the E02 bob cannot read", got)
	}
	// A show with no folder of its own is its loose files, not its neighbors'.
	if got := h.next(t, "users/bob/TV/Loose S01E01.mkv"); got != "users/bob/TV/Loose S01E02.mkv" {
		t.Errorf("next after a loose E01 = %q, want its own E02", got)
	}
}
