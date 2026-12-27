package server

// cspell:ignore OEBPS rootfile rootfiles moby unindexed

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type appGrantAccount struct {
	id    int64
	token string
}

type appGrantHarness struct {
	database  *db.DatabaseSqlc
	engine    *gin.Engine
	filesDir  string
	filesVFS  vfs.VFS
	fileIndex *indexutil.FileIndex
	registry  vfs.Registry
}

func newAppGrantHarness(t *testing.T) *appGrantHarness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())

	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      store.Files,
		Username:   "founder",
		AuthKey:    dbtest.AuthKey("founder-password"),
		SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.Settings = settingsutil.NewStore(database.Queries)
	deps.Remote = settingspkg.NewManager(deps.Settings)
	deps.StorageService = store.Service
	deps.VFSRegistry = store.Registry
	deps.EventBus = eventbus.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: deps.EventBus})
	deps.JobQueue.Register(jobutil.RegisterParams{
		Kind: "test-job",
		Handler: jobutil.Handler{
			Run: func(context.Context, json.RawMessage, func(float64)) error { return nil },
		},
	})
	deps.IOSemaphore = iosemutil.New()
	deps.FileIndex = indexutil.NewFileIndex(database)
	deps.WithChatPresence(ChatPresenceGrace)

	collector, err := system.Register()
	if err != nil {
		t.Fatalf("system.Register: %v", err)
	}
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, collector, deps, policies)
	t.Cleanup(deps.Background.Wait)

	sharedDir := filepath.Join(store.FilesPath, "shared")
	if err := os.MkdirAll(sharedDir, 0o755); err != nil {
		t.Fatalf("mkdir shared: %v", err)
	}
	jpegBytes := tinyJPEGBytes(t)
	writeFixtureFile(t, filepath.Join(sharedDir, "photo.jpg"), jpegBytes)
	writeFixtureFile(t, filepath.Join(sharedDir, "model.stl"), []byte("solid test\nendsolid test\n"))
	writeFixtureFile(t, filepath.Join(sharedDir, "song.mp3"), []byte("not-a-mp3-with-id3"))
	writeFixtureFile(t, filepath.Join(sharedDir, "bundle.zip"), zipBytes(t, map[string][]byte{
		"entry.jpg": jpegBytes,
	}))
	writeFixtureFile(t, filepath.Join(sharedDir, "note.docx"), minimalDocxBytes(t))

	return &appGrantHarness{
		database:  database,
		engine:    engine,
		filesDir:  store.FilesPath,
		filesVFS:  store.Files,
		fileIndex: deps.FileIndex,
		registry:  store.Registry,
	}
}

func (h *appGrantHarness) account(t *testing.T, username string, isAdmin bool, apps []string) appGrantAccount {
	t.Helper()
	ctx := context.Background()
	password := username + "-password"
	user := testkit.CreateUserWithAuthKey(t, h.database, username, password)
	testkit.GrantPathAccess(t, h.database, user.ID, "shared", accessutil.Write)
	if isAdmin {
		if err := authutil.PromoteToAdmin(ctx, h.database.Queries, username); err != nil {
			t.Fatalf("promote %q: %v", username, err)
		}
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: h.database,
		Username: username,
		Apps:     apps,
	}); err != nil {
		t.Fatalf("SetUserApps(%s): %v", username, err)
	}
	login, err := authutil.Login(ctx, h.database.Queries, authutil.LoginParams{
		Username: username,
		AuthKey:  dbtest.AuthKey(password),
	})
	if err != nil {
		t.Fatalf("login %q: %v", username, err)
	}
	return appGrantAccount{id: user.ID, token: login.SessionToken}
}

func (h *appGrantHarness) do(method, target, token string, body io.Reader, contentType string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, body)
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func (h *appGrantHarness) doJSON(method, target, token string, payload any) *httptest.ResponseRecorder {
	if payload == nil {
		return h.do(method, target, token, nil, "")
	}
	encoded, _ := json.Marshal(payload)
	return h.do(method, target, token, bytes.NewReader(encoded), "application/json")
}

func (h *appGrantHarness) doMultipart(method, target, token, fieldName, fileName string, content []byte) *httptest.ResponseRecorder {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	part, _ := mw.CreateFormFile(fieldName, fileName)
	_, _ = part.Write(content)
	_ = mw.Close()
	return h.do(method, target, token, &buf, mw.FormDataContentType())
}

func assertAppRefused(t *testing.T, name string, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusForbidden {
		t.Fatalf("%s: status = %d, want 403; body = %s", name, w.Code, w.Body.String())
	}
	var decoded map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("%s: invalid JSON body %q: %v", name, w.Body.String(), err)
	}
	// Exact-key check ensures no stack trace, disk path, or grant list leaks.
	if len(decoded) != 1 || decoded["error"] != authutil.ErrAppNotGranted.Error() {
		t.Fatalf("%s: body = %v, want only error=%q", name, decoded, authutil.ErrAppNotGranted.Error())
	}
}

func TestAppGrants_RouterEnforcement(t *testing.T) {
	h := newAppGrantHarness(t)

	emptyUser := h.account(t, "empty", false, []string{})
	otherForApp := map[string]appGrantAccount{
		authutil.AppFiles:    h.account(t, "chat-only", false, []string{authutil.AppChat}),
		authutil.AppPhotos:   h.account(t, "files-only", false, []string{authutil.AppFiles}),
		authutil.AppCalendar: h.account(t, "photos-only", false, []string{authutil.AppPhotos}),
		authutil.AppChat:     emptyUser,
		authutil.AppVault:    emptyUser,
		authutil.AppBooks:    emptyUser,
	}

	granted := make(map[string]appGrantAccount)
	for _, app := range []string{
		authutil.AppFiles,
		authutil.AppPhotos,
		authutil.AppCalendar,
		authutil.AppChat,
		authutil.AppVault,
		authutil.AppBooks,
	} {
		granted[app] = h.account(t, "has-"+app, false, []string{app})
	}

	type routeCase struct {
		name         string
		app          string
		makeRequest  func(token string) *httptest.ResponseRecorder
		expectNon403 func(t *testing.T, w *httptest.ResponseRecorder)
	}
	expect2xx := func(t *testing.T, w *httptest.ResponseRecorder) {
		t.Helper()
		if w.Code < 200 || w.Code >= 300 {
			t.Fatalf("status = %d, want 2xx; body = %s", w.Code, w.Body.String())
		}
	}

	cases := []routeCase{
		{
			name: "files listing",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/files", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "trash listing",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/trash", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "files multipart upload",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared?keepBoth=true", tok, "files", "note.txt", []byte("hi"))
			},
			expectNon403: expect2xx,
		},
		{
			name: "files upload session",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodPost, "/api/v1/files/upload-session", tok, map[string]any{
					"rootDir":   "shared",
					"fileName":  "chunked.bin",
					"totalSize": 8,
				})
			},
			expectNon403: expect2xx,
		},
		{
			name: "versions listing",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/versions?path=shared/note.docx", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "document preview",
			app:  authutil.AppFiles,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/previews/document?filePath=shared/note.docx", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "photos listing",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/photos", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "albums listing",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/albums", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "favorites listing",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/photos/favorites", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "photo tags listing",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/photos/tags", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "takeout import gate",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodPost, "/api/v1/photos/takeout-imports", tok, map[string]any{})
			},
			expectNon403: func(t *testing.T, w *httptest.ResponseRecorder) {
				t.Helper()
				if w.Code == http.StatusUnauthorized || w.Code == http.StatusForbidden {
					t.Fatalf("status = %d, want past app gate", w.Code)
				}
			},
		},
		{
			name: "shared library move gate",
			app:  authutil.AppPhotos,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodPost, "/api/v1/photos/shared-library", tok,
					map[string]any{"action": "add", "photos": []map[string]any{{"relPath": "shared/photo.jpg"}}})
			},
			// Off until an admin turns it on.
			expectNon403: func(t *testing.T, w *httptest.ResponseRecorder) {
				t.Helper()
				if w.Code != http.StatusNotFound {
					t.Fatalf("status = %d, want 404", w.Code)
				}
			},
		},
		{
			name: "calendar events",
			app:  authutil.AppCalendar,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/calendar/events?from=2026-01-01T00:00:00Z&to=2026-02-01T00:00:00Z", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "chat channels",
			app:  authutil.AppChat,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/chat/channels", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "chat emoji list",
			app:  authutil.AppChat,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/chat/emoji", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "chat emoji picture",
			app:  authutil.AppChat,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/chat/emoji/our-dog", tok, nil)
			},
			expectNon403: func(t *testing.T, w *httptest.ResponseRecorder) {
				if w.Code != http.StatusNotFound {
					t.Fatalf("status = %d, want 404", w.Code)
				}
			},
		},
		{
			name: "chat emoji add",
			app:  authutil.AppChat,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doMultipart(http.MethodPut, "/api/v1/chat/emoji/our-dog", tok, "file", "dog.jpg", tinyJPEGBytes(t))
			},
			expectNon403: expect2xx,
		},
		{
			name: "vault items",
			app:  authutil.AppVault,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/vault/items", tok, nil)
			},
			expectNon403: expect2xx,
		},
		{
			name: "books listing",
			app:  authutil.AppBooks,
			makeRequest: func(tok string) *httptest.ResponseRecorder {
				return h.doJSON(http.MethodGet, "/api/v1/books", tok, nil)
			},
			expectNon403: expect2xx,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			assertAppRefused(t, "empty grants", tc.makeRequest(emptyUser.token))
			if other := otherForApp[tc.app]; other.token != emptyUser.token {
				assertAppRefused(t, "other grant", tc.makeRequest(other.token))
			}
			w := tc.makeRequest(granted[tc.app].token)
			tc.expectNon403(t, w)
		})
	}
}

func TestAppGrants_AdminEditorAndNonAppRoutes(t *testing.T) {
	h := newAppGrantHarness(t)

	// Admin privilege never bypasses missing app grants (#4115).
	chatOnlyAdmin := h.account(t, "chat-admin", true, []string{authutil.AppChat})
	for _, target := range []string{
		"/api/v1/files",
		"/api/v1/photos",
		"/api/v1/calendar/events?from=2026-01-01T00:00:00Z&to=2026-02-01T00:00:00Z",
		"/api/v1/vault/items",
		"/api/v1/books",
	} {
		assertAppRefused(t, "admin without app "+target, h.doJSON(http.MethodGet, target, chatOnlyAdmin.token, nil))
	}
	filesOnlyAdmin := h.account(t, "files-admin", true, []string{authutil.AppFiles})
	assertAppRefused(t, "admin without chat removing an emoji", h.doJSON(http.MethodDelete, "/api/v1/chat/emoji/our-dog", filesOnlyAdmin.token, nil))
	if w := h.doJSON(http.MethodDelete, "/api/v1/chat/emoji/our-dog", chatOnlyAdmin.token, nil); w.Code != http.StatusNotFound {
		t.Fatalf("admin with chat removing a missing emoji = %d, want 404; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/chat/channels", chatOnlyAdmin.token, nil); w.Code != http.StatusOK {
		t.Fatalf("admin granted chat = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/admin/users", chatOnlyAdmin.token, nil); w.Code != http.StatusOK {
		t.Fatalf("admin users route = %d, want 200; body = %s", w.Code, w.Body.String())
	}

	// The accounts and default-apps admin routes need no app, so an admin who
	// took every app away can always put them back (#5132).
	bareAdmin := h.account(t, "bare-admin", true, []string{})
	for _, r := range []struct {
		method, target string
		body           any
	}{
		{http.MethodGet, "/api/v1/admin/users", nil},
		{http.MethodGet, "/api/v1/admin/apps/default", nil},
		{http.MethodPut, "/api/v1/admin/apps/default", map[string]any{"apps": []string{authutil.AppFiles}}},
		{http.MethodDelete, "/api/v1/admin/users/bare-admin/apps", nil},
	} {
		if w := h.doJSON(r.method, r.target, bareAdmin.token, r.body); w.Code != http.StatusOK {
			t.Errorf("admin without apps %s %s = %d, want 200; body = %s", r.method, r.target, w.Code, w.Body.String())
		}
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/files", bareAdmin.token, nil); w.Code != http.StatusOK {
		t.Errorf("admin reset to a default of files: GET /files = %d, want 200; body = %s", w.Code, w.Body.String())
	}

	// Phone backup asks where the shared library is with any app or none (#4181).
	if w := h.doJSON(http.MethodGet, "/api/v1/settings/shared-library", bareAdmin.token, nil); w.Code != http.StatusOK {
		t.Errorf("GET /settings/shared-library = %d, want 200; body = %s", w.Code, w.Body.String())
	}

	// Docs, Sheets, and Slides do not authorize arbitrary folder listings,
	// non-owned file types (.docx, .txt), or previews (#4115, #4121).
	editorsOnly := h.account(t, "editors", false, []string{authutil.AppDocs, authutil.AppSheets, authutil.AppSlides})
	for _, req := range []struct {
		method string
		target string
	}{
		{http.MethodGet, "/api/v1/files"},
		{http.MethodGet, "/api/v1/versions?path=shared/note.docx"},
		{http.MethodGet, "/api/v1/previews/document?filePath=shared/note.docx"},
	} {
		assertAppRefused(t, "editors without files "+req.target, h.doJSON(req.method, req.target, editorsOnly.token, nil))
	}
	assertAppRefused(t, "editors upload", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", editorsOnly.token, "files", "x.txt", []byte("hi")))

	// Non-app routes remain reachable for an account holding zero apps.
	empty := h.account(t, "no-apps", false, []string{})
	nonAppRoutes := []struct {
		method string
		target string
	}{
		{http.MethodGet, "/api/v1/access/principals"},
		{http.MethodGet, "/api/v1/settings/me"},
		{http.MethodGet, "/api/v1/health"},
		{http.MethodGet, "/api/v1/version"},
		{http.MethodGet, "/api/v1/devices"},
		{http.MethodGet, "/api/v1/jobs?kind=test-job"},
		{http.MethodGet, "/api/v1/storage/devices/status"},
		{http.MethodGet, "/api/v1/notifications"},
		{http.MethodDelete, "/api/v1/users/me/avatar"},
	}
	for _, r := range nonAppRoutes {
		w := h.doJSON(r.method, r.target, empty.token, nil)
		if w.Code < 200 || w.Code >= 300 {
			t.Errorf("empty-grant account %s %s = %d, want 2xx; body = %s", r.method, r.target, w.Code, w.Body.String())
		}
	}
	// GET avatar for an account with no picture yet answers 404 (not 403).
	if w := h.doJSON(http.MethodGet, "/api/v1/users/1/avatar", empty.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("empty-grant avatar GET = %d, want 404", w.Code)
	}
	// PUT /users/me/landing-app is not app-gated (#4120): clearing succeeds
	// with 200 even with zero apps, and picking a disallowed app returns 400.
	if w := h.doJSON(http.MethodPut, "/api/v1/users/me/landing-app", empty.token, map[string]any{"landingApp": nil}); w.Code != http.StatusOK {
		t.Errorf("empty-grant landing-app clear = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodPut, "/api/v1/users/me/landing-app", empty.token, map[string]any{"landingApp": authutil.AppFiles}); w.Code != http.StatusBadRequest {
		t.Errorf("empty-grant landing-app files = %d, want 400; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodPut, "/api/v1/users/me/landing-app", empty.token, map[string]any{"pinnedApps": []string{}}); w.Code != http.StatusOK {
		t.Errorf("empty-grant pinnedApps clear = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodPut, "/api/v1/users/me/landing-app", empty.token, map[string]any{"pinnedApps": []string{authutil.AppFiles}}); w.Code != http.StatusBadRequest {
		t.Errorf("empty-grant pinnedApps files = %d, want 400; body = %s", w.Code, w.Body.String())
	}
}

func TestAppGrants_MultiAppObjects(t *testing.T) {
	h := newAppGrantHarness(t)
	photosOnly := h.account(t, "photos-user", false, []string{authutil.AppPhotos})
	filesOnly := h.account(t, "files-user", false, []string{authutil.AppFiles})
	chatOnly := h.account(t, "chat-user", false, []string{authutil.AppChat})

	// Files-only uploads a 3D model thumbnail first; Photos-only and Chat-only
	// cannot upload or read non-photo/non-video thumbnails.
	assertAppRefused(t, "photos PUT model thumbnail", h.doMultipart(http.MethodPut, "/api/v1/thumbnails/shared/model.stl", photosOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)))
	if w := h.doMultipart(http.MethodPut, "/api/v1/thumbnails/shared/model.stl", filesOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)); w.Code != http.StatusNoContent {
		t.Fatalf("files PUT model thumbnail = %d, want 204; body = %s", w.Code, w.Body.String())
	}

	// Both Files and Photos can read photo thumbnails, video transcode formats,
	// and video playback theater.
	for _, caller := range []struct {
		name string
		acct appGrantAccount
	}{
		{"files", filesOnly},
		{"photos", photosOnly},
	} {
		for _, target := range []string{
			"/api/v1/thumbnails/shared/photo.jpg?size=sm",
			"/api/v1/videos/transcode/formats",
			"/api/v1/playback/theater",
		} {
			if w := h.doJSON(http.MethodGet, target, caller.acct.token, nil); w.Code != http.StatusOK {
				t.Errorf("%s GET %s = %d, want 200; body = %s", caller.name, target, w.Code, w.Body.String())
			}
		}
	}

	// Files-only also accesses 3D model thumbnails, archive entry thumbnails,
	// document previews, and audio cover checks.
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/model.stl", filesOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("files GET model thumbnail = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/bundle.zip/entry.jpg?size=sm", filesOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("files GET archive thumbnail = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/previews/document?filePath=shared/note.docx", filesOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("files GET document preview = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/song.mp3", filesOnly.token, nil); w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
		t.Errorf("files GET audio cover = %d, want past app gate", w.Code)
	}

	// Photos-only cannot fetch 3D model thumbnails, archive entry thumbnails,
	// unrelated audio covers, or document previews.
	for _, target := range []string{
		"/api/v1/thumbnails/shared/model.stl",
		"/api/v1/thumbnails/shared/bundle.zip/entry.jpg?size=sm",
		"/api/v1/thumbnails/shared/song.mp3",
		"/api/v1/previews/document?filePath=shared/note.docx",
	} {
		assertAppRefused(t, "photos GET "+target, h.doJSON(http.MethodGet, target, photosOnly.token, nil))
	}

	// Chat-only is refused across thumbnails, previews, videos, and playback.
	for _, target := range []string{
		"/api/v1/thumbnails/shared/photo.jpg?size=sm",
		"/api/v1/previews/document?filePath=shared/note.docx",
		"/api/v1/videos/transcode/formats",
		"/api/v1/playback/theater",
	} {
		assertAppRefused(t, "chat GET "+target, h.doJSON(http.MethodGet, target, chatOnly.token, nil))
	}
	assertAppRefused(t, "chat POST video transcode", h.doJSON(http.MethodPost, "/api/v1/videos/transcode", chatOnly.token, map[string]any{
		"relPath": "shared/clip.mp4",
		"format":  "mkv",
	}))
	assertAppRefused(t, "chat PUT thumbnail", h.doMultipart(http.MethodPut, "/api/v1/thumbnails/shared/photo.jpg", chatOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)))
}

func writeFixtureFile(t *testing.T, path string, data []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func tinyJPEGBytes(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for y := range 16 {
		for x := range 16 {
			img.Set(x, y, color.RGBA{R: 32, G: 128, B: 200, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 85}); err != nil {
		t.Fatalf("encode jpeg: %v", err)
	}
	return buf.Bytes()
}

func zipBytes(t *testing.T, entries map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, data := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("zip create %s: %v", name, err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatalf("zip write %s: %v", name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("zip close: %v", err)
	}
	return buf.Bytes()
}

func minimalDocxBytes(t *testing.T) []byte {
	t.Helper()
	return zipBytes(t, map[string][]byte{
		"[Content_Types].xml": []byte(`<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>`),
		"_rels/.rels": []byte(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>`),
		"word/document.xml": []byte(`<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>` +
			strings.Repeat("Hello Quark ", 2) +
			`</w:t></w:r></w:p></w:body></w:document>`),
	})
}

// coverEPUB is an EPUB whose package names cover.jpg, holding cover, as its
// cover image.
func coverEPUB(t *testing.T, cover []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, part := range [][2]string{
		{"mimetype", "application/epub+zip"},
		{"META-INF/container.xml", `<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`},
		{"OEBPS/content.opf", `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Moby-Dick</dc:title></metadata><manifest><item id="cov" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/></manifest><spine/></package>`},
		{"OEBPS/cover.jpg", string(cover)},
	} {
		w, err := zw.Create(part[0])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(part[1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// TestAppGrants_BookCovers: an account granted only Books gets the covers of
// the books it can read (#4888, #4121), uploads a PDF's first page, and is
// refused every other kind of thumbnail; an account granted only Photos is
// refused a book's cover.
func TestAppGrants_BookCovers(t *testing.T) {
	h := newAppGrantHarness(t)
	booksOnly := h.account(t, "books-user", false, []string{authutil.AppBooks})
	photosOnly := h.account(t, "photos-user", false, []string{authutil.AppPhotos})

	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "moby.epub"), coverEPUB(t, tinyJPEGBytes(t)))
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "paper.pdf"), []byte("%PDF-1.7 not much of one"))
	writeFixtureFile(t, filepath.Join(h.filesDir, "private", "secret.epub"), coverEPUB(t, tinyJPEGBytes(t)))
	for _, rel := range []string{"shared/moby.epub", "shared/paper.pdf", "private/secret.epub"} {
		if _, err := books.IndexBook(context.Background(), h.database.Db, h.filesVFS, "", rel); err != nil {
			t.Fatalf("index %s: %v", rel, err)
		}
	}

	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/moby.epub?size=sm", booksOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("books GET EPUB cover = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/private/secret.epub?size=sm", booksOnly.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("books GET unreadable EPUB cover = %d, want 404", w.Code)
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/paper.pdf?size=sm", booksOnly.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("books GET unrendered PDF cover = %d, want 404", w.Code)
	}
	if w := h.doMultipart(http.MethodPut, "/api/v1/thumbnails/shared/paper.pdf", booksOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)); w.Code != http.StatusNoContent {
		t.Fatalf("books PUT PDF cover = %d, want 204; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/paper.pdf?size=sm", booksOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("books GET rendered PDF cover = %d, want 200; body = %s", w.Code, w.Body.String())
	}

	assertAppRefused(t, "books GET photo thumbnail", h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/photo.jpg?size=sm", booksOnly.token, nil))
	assertAppRefused(t, "photos GET EPUB cover", h.doJSON(http.MethodGet, "/api/v1/thumbnails/shared/moby.epub?size=sm", photosOnly.token, nil))
	assertAppRefused(t, "photos PUT PDF cover", h.doMultipart(http.MethodPut, "/api/v1/thumbnails/shared/paper.pdf", photosOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)))
}

// TestAppGrants_MusicVideosFeeds pins what each of the three opens on its own
// (#5325): Music and Videos play their files without Files and reach nothing
// else, and only Feeds opens the Feeds API.
func TestAppGrants_MusicVideosFeeds(t *testing.T) {
	h := newAppGrantHarness(t)
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "clip.mp4"), []byte("not-a-video"))

	const (
		song       = "/api/v1/files/download?filePath=shared/song.mp3"
		clip       = "/api/v1/files/download?filePath=shared/clip.mp4"
		note       = "/api/v1/files/download?filePath=shared/note.docx"
		listing    = "/api/v1/files"
		archive    = "/api/v1/files/download-archive-file?filePath=shared/bundle.zip&entryPath=entry.jpg"
		tracks     = "/api/v1/music/tracks"
		songCover  = "/api/v1/thumbnails/shared/song.mp3"
		clipCover  = "/api/v1/thumbnails/shared/clip.mp4"
		photoCover = "/api/v1/thumbnails/shared/photo.jpg"
		formats    = "/api/v1/videos/transcode/formats"
		theater    = "/api/v1/playback/theater"
		feedList   = "/api/v1/feeds"
	)
	all := []string{song, clip, note, listing, archive, tracks, songCover, clipCover, photoCover, formats, theater, feedList}
	for _, tc := range []struct {
		app   string
		opens []string
	}{
		{authutil.AppMusic, []string{song, tracks, songCover, theater}},
		{authutil.AppVideos, []string{clip, clipCover, formats, theater}},
		{authutil.AppFeeds, []string{feedList}},
		{authutil.AppFiles, []string{song, clip, note, listing, archive, tracks, songCover, clipCover, photoCover, formats, theater}},
		{authutil.AppChat, nil},
	} {
		t.Run(tc.app, func(t *testing.T) {
			account := h.account(t, "only-"+tc.app, false, []string{tc.app})
			opens := make(map[string]bool, len(tc.opens))
			for _, target := range tc.opens {
				opens[target] = true
			}
			for _, target := range all {
				w := h.doJSON(http.MethodGet, target, account.token, nil)
				if !opens[target] {
					assertAppRefused(t, "GET "+target, w)
				} else if w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
					t.Errorf("GET %s = %d, want past the app gate; body = %s", target, w.Code, w.Body.String())
				}
			}
			assertAppRefusedUnlessFiles(t, h, tc.app, account)
		})
	}
}

// assertAppRefusedUnlessFiles checks that playing media never lets an account
// change it: deleting a file needs Files.
func assertAppRefusedUnlessFiles(t *testing.T, h *appGrantHarness, app string, account appGrantAccount) {
	t.Helper()
	if app == authutil.AppFiles {
		return
	}
	assertAppRefused(t, "upload", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", account.token, "files", "new.mp3", []byte("hi")))
}

// TestNotifications_FeedEntriesNeedTheFeedsApp keeps the bell from linking to
// an app the account cannot open (#5325).
func TestNotifications_FeedEntriesNeedTheFeedsApp(t *testing.T) {
	h := newAppGrantHarness(t)
	for app, want := range map[string]bool{authutil.AppFeeds: true, authutil.AppChat: false} {
		account := h.account(t, "notified-"+app, false, []string{app})
		if _, err := h.database.Queries.CreateFeedNotificationBatch(context.Background(), db.CreateFeedNotificationBatchParams{
			UserID: account.id, Mode: "all", EntryCount: 2, FeedCount: 1, CreatedAt: time.Now(),
		}); err != nil {
			t.Fatal(err)
		}
		w := h.doJSON(http.MethodGet, "/api/v1/notifications", account.token, nil)
		if got := strings.Contains(w.Body.String(), "feed_new_entries"); w.Code != http.StatusOK || got != want {
			t.Errorf("%s: GET /notifications = %d, has feed_new_entries %v, want %v; body = %s", app, w.Code, got, want, w.Body.String())
		}
	}
}

// TestDisplaySession_MusicIsReadOnly: a photo frame's display session browses
// its account's music library, streams the tracks and fetches their covers
// (#5463), but still cannot read documents, SVGs or the trash, nor change the
// library.
func TestDisplaySession_MusicIsReadOnly(t *testing.T) {
	h := newAppGrantHarness(t)
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "drawing.svg"), []byte("<svg/>"))
	owner := h.account(t, "frame-owner", false, []string{authutil.AppMusic, authutil.AppPhotos})
	display, err := authutil.NewDisplaySession(context.Background(), h.database.Queries, owner.id)
	if err != nil {
		t.Fatal(err)
	}

	for _, target := range []string{
		"/api/v1/music/tracks",
		"/api/v1/music/albums",
		"/api/v1/music/artists",
		"/api/v1/music/playlists",
		"/api/v1/files/download?filePath=shared/song.mp3",
	} {
		if w := h.doJSON(http.MethodGet, target, display, nil); w.Code != http.StatusOK {
			t.Errorf("display GET %s = %d, want 200; body = %s", target, w.Code, w.Body.String())
		}
	}
	// These answer for the file or playlist named, so only the gate is pinned.
	for _, target := range []string{
		"/api/v1/music/playlists/missing",
		"/api/v1/music/gain?relPath=shared/song.mp3",
		"/api/v1/thumbnails/shared/song.mp3",
	} {
		if w := h.doJSON(http.MethodGet, target, display, nil); w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
			t.Errorf("display GET %s = %d, want past the display gate; body = %s", target, w.Code, w.Body.String())
		}
	}

	refused := []struct{ method, target string }{
		{http.MethodGet, "/api/v1/files/download?filePath=shared/note.docx"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/drawing.svg"},
		{http.MethodGet, "/api/v1/files/download?filePath=.trash/song.mp3/song.mp3"},
		{http.MethodGet, "/api/v1/thumbnails/shared/note.docx"},
		{http.MethodGet, "/api/v1/thumbnails/shared/drawing.svg"},
		{http.MethodGet, "/api/v1/thumbnails/.trash/song.mp3/song.mp3"},
		{http.MethodPost, "/api/v1/music/playlists"},
		{http.MethodPut, "/api/v1/music/playlists/mix"},
		{http.MethodDelete, "/api/v1/music/playlists/mix"},
		{http.MethodPatch, "/api/v1/music/tags"},
		{http.MethodPost, "/api/v1/music/rescan"},
		{http.MethodPut, "/api/v1/music/now-playing"},
	}
	for _, r := range refused {
		if w := h.doJSON(r.method, r.target, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display %s %s = %d, want 403; body = %s", r.method, r.target, w.Code, w.Body.String())
		}
	}
}
