package files_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// headHarness is the files router behind the production auth middleware,
// signed in as bob, who can read shared/ and nothing else (#4901).
type headHarness struct {
	engine *gin.Engine
	token  string
}

func newHeadHarness(t *testing.T) headHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-pass-1!", nil)
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pass-1!")
	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)
	login, err := authutil.Login(context.Background(), database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pass-1!"),
	})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}

	store := testkit.NewTempStorage(t)
	for rel, body := range map[string]string{
		"shared/doc.pdf":     "%PDF-1.7 shared",
		"private/doc.pdf":    "%PDF-1.7 private",
		"shared/album/a.txt": "a",
	} {
		full := filepath.Join(store.FilesPath, rel)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database, DownloadTokens: tokens},
		files.NewRouter(files.Deps{
			Database:       database,
			DownloadTokens: tokens,
			EventBus:       eventbus.New(),
			Storage:        store.Service,
			UploadSessions: newTestSessionStore(store.MountPoint),
			VFSRegistry:    store.Registry,
		}))
	return headHarness{engine: engine, token: login.SessionToken}
}

func (h headHarness) do(method, target string, bearer bool) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, nil)
	if bearer {
		req.Header.Set("Authorization", "Bearer "+h.token)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func downloadURL(filePath string) string {
	return "/api/v0/files/download?filePath=" + url.QueryEscape(filePath)
}

// TestDownloadHead_SendsTheHeadersOfAGet verifies HEAD answers what GET does
// for a file, headers and no body, which pdfrx needs to read a PDF in ranges
// in a browser (#4901).
func TestDownloadHead_SendsTheHeadersOfAGet(t *testing.T) {
	h := newHeadHarness(t)
	get := h.do(http.MethodGet, downloadURL("shared/doc.pdf"), true)
	head := h.do(http.MethodHead, downloadURL("shared/doc.pdf"), true)

	if get.Code != http.StatusOK || head.Code != http.StatusOK {
		t.Fatalf("GET %d, HEAD %d; want 200 for both: %s", get.Code, head.Code, head.Body.String())
	}
	if head.Body.Len() != 0 {
		t.Errorf("HEAD body = %q, want empty", head.Body.String())
	}
	if got, want := head.Header().Get("Content-Length"), strconv.Itoa(len("%PDF-1.7 shared")); got != want {
		t.Errorf("Content-Length = %q, want %q", got, want)
	}
	for _, name := range []string{"Content-Length", "Content-Type", "Accept-Ranges", "Last-Modified", "Content-Disposition", "Cache-Control"} {
		if head.Header().Get(name) == "" {
			t.Errorf("HEAD has no %s", name)
		}
		if got, want := head.Header().Get(name), get.Header().Get(name); got != want {
			t.Errorf("%s: HEAD %q, GET %q", name, got, want)
		}
	}
}

// TestDownloadHead_FolderDoesNotZip verifies a folder's HEAD names the zip
// a GET would send without building it.
func TestDownloadHead_FolderDoesNotZip(t *testing.T) {
	h := newHeadHarness(t)
	w := h.do(http.MethodHead, downloadURL("shared/album"), true)
	if w.Code != http.StatusOK {
		t.Fatalf("HEAD folder = %d, want 200: %s", w.Code, w.Body.String())
	}
	if w.Body.Len() != 0 {
		t.Errorf("HEAD body has %d bytes, want none", w.Body.Len())
	}
	if got, want := w.Header().Get("Content-Disposition"), `attachment; filename="album.zip"`; got != want {
		t.Errorf("Content-Disposition = %q, want %q", got, want)
	}
}

// TestDownloadHead_AuthenticatesAsGetDoes verifies HEAD takes the same
// credentials as GET and refuses what GET refuses.
func TestDownloadHead_AuthenticatesAsGetDoes(t *testing.T) {
	h := newHeadHarness(t)
	for _, tc := range []struct {
		name   string
		target string
		bearer bool
	}{
		{"no credentials", downloadURL("shared/doc.pdf"), false},
		{"query token", downloadURL("shared/doc.pdf") + "&token=" + url.QueryEscape(h.token), false},
		{"unreadable path", downloadURL("private/doc.pdf"), true},
		{"missing path", downloadURL("shared/none.pdf"), true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			get := h.do(http.MethodGet, tc.target, tc.bearer)
			head := h.do(http.MethodHead, tc.target, tc.bearer)
			if head.Code != get.Code {
				t.Errorf("HEAD = %d, GET = %d; want the same", head.Code, get.Code)
			}
		})
	}
	if w := h.do(http.MethodHead, downloadURL("private/doc.pdf"), true); w.Code != http.StatusNotFound {
		t.Errorf("HEAD of an unreadable path = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodHead, downloadURL("shared/doc.pdf"), false); w.Code != http.StatusUnauthorized {
		t.Errorf("HEAD with no credentials = %d, want 401", w.Code)
	}
}

// TestDownloadHead_LeavesTheDownloadToken verifies a HEAD authenticated by a
// download token leaves it for the GET that follows.
func TestDownloadHead_LeavesTheDownloadToken(t *testing.T) {
	h := newHeadHarness(t)
	for _, path := range []string{"shared/doc.pdf", "shared/album"} {
		t.Run(path, func(t *testing.T) {
			w := h.do(http.MethodPost, "/api/v0/files/download-token?filePath="+url.QueryEscape(path), true)
			if w.Code != http.StatusOK {
				t.Fatalf("download-token = %d: %s", w.Code, w.Body.String())
			}
			var body struct {
				Token string `json:"token"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			target := downloadURL(path) + "&downloadToken=" + url.QueryEscape(body.Token)

			if w := h.do(http.MethodHead, target, false); w.Code != http.StatusOK {
				t.Fatalf("HEAD = %d, want 200: %s", w.Code, w.Body.String())
			}
			get := h.do(http.MethodGet, target, false)
			if get.Code != http.StatusOK {
				t.Fatalf("GET after HEAD = %d, want 200: %s", get.Code, get.Body.String())
			}
			if get.Body.Len() == 0 {
				t.Error("GET after HEAD sent no body")
			}
		})
	}
}
