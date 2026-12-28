package files_test

import (
	"net/http"
	"net/url"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/gin-gonic/gin"
)

// newDownloadTokenEngine is the house engine with a named caller on the
// context, which the token endpoint needs to know who the download runs as.
// viaToken marks the request the way requireAuth does when a download token
// authenticated it.
func newDownloadTokenEngine(deps files.Deps, username string, viaToken bool) *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithUser(0, username),
		testkit.WithMiddleware(func(c *gin.Context) {
			if viaToken {
				c = ctxutil.With(c, "downloadToken", true)
			}
			c.Next()
		}),
		testkit.WithRouter(files.NewRouter(deps)),
	)
}

func TestCreateDownloadToken_IssuesATokenForThePath(t *testing.T) {
	t.Parallel()
	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	deps := files.Deps{DownloadTokens: tokens}
	engine := newDownloadTokenEngine(deps, "alice", false)

	w := testkit.DoRequest(engine, http.MethodPost,
		"/api/v1/files/download-token?filePath=users/video.mp4&serial=disk-1", nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("got %d, want 200: %s", w.Code, w.Body.String())
	}
	body := testkit.DecodeJSON[struct {
		Token string `json:"token"`
	}](t, w)

	consumed, err := tokens.ConsumeToken(downloadutil.ConsumeTokenParams{
		Token: body.Token, FilePath: "users/video.mp4", Serial: "disk-1",
	})
	if err != nil {
		t.Fatalf("ConsumeToken: %v", err)
	}
	if consumed.Username != "alice" {
		t.Errorf("username = %q, want alice", consumed.Username)
	}
}

func TestCreateDownloadToken_NeedsACaller(t *testing.T) {
	t.Parallel()
	engine := newDownloadTokenEngine(files.Deps{}, "", false)

	w := testkit.DoRequest(engine, http.MethodPost,
		"/api/v1/files/download-token?filePath=users/video.mp4", nil, "")
	if w.Code != http.StatusUnauthorized {
		t.Errorf("got %d, want 401", w.Code)
	}
}

// TestDownload_TokenMakesAnAttachment verifies a download authenticated by a
// download token is always an attachment, so the browser saves it instead of
// opening it in the tab, while every other request keeps its disposition —
// the video player relies on inline (#2226).
func TestDownload_TokenMakesAnAttachment(t *testing.T) {
	t.Parallel()
	deps, filesDir := newStorageVFSDeps(t)
	for _, name := range []string{"video.mp4", "café.mp4", "album/a.jpg"} {
		testkit.WriteFile(t, filesDir, name, []byte("content"))
	}

	for _, tc := range []struct {
		name, filePath string
		viaToken       bool
		want           string
	}{
		{"file with token", "video.mp4", true, `attachment; filename=video.mp4`},
		{"file without token", "video.mp4", false, `inline; filename=video.mp4`},
		{"non-ASCII name with token", "café.mp4", true, `attachment; filename*=utf-8''caf%C3%A9.mp4`},
		{"folder with token", "album", true, `attachment; filename=album.zip`},
		{"folder without token", "album", false, `attachment; filename="album.zip"`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			engine := newDownloadTokenEngine(deps, "alice", tc.viaToken)
			w := testkit.DoGet(engine, "/api/v1/files/download?filePath="+url.QueryEscape(tc.filePath))
			if w.Code != http.StatusOK {
				t.Fatalf("got %d, want 200: %s", w.Code, w.Body.String())
			}
			if got := w.Header().Get("Content-Disposition"); got != tc.want {
				t.Errorf("Content-Disposition = %q, want %q", got, tc.want)
			}
		})
	}
}
