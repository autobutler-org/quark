package albums_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/shares"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// Minimal valid JPEG header + EOI (passes both extension and magic-byte sniff).
var validJPEGBytes = []byte{
	0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
	0xFF, 0xD9,
}

// Minimal valid MP4 ftyp box header.
var validMP4Bytes = []byte{
	0x00, 0x00, 0x00, 0x18, 'f', 't', 'y', 'p', 'i', 's', 'o', 'm', 0x00, 0x00, 0x02, 0x00,
	'i', 's', 'o', 'm', 'm', 'p', '4', '1',
}

type guestHarness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	storage  *storageutil.StorageService
	filesDir string
	bob      int64
	carol    int64
	dave     int64
	admin    int64
	albumID  int64
	mu       sync.Mutex
	now      time.Time
}

func newGuestHarness(t *testing.T, opts ...func(*albums.Deps)) *guestHarness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	bob := testkit.CreateUser(t, database, "bob").ID
	carol := testkit.CreateUser(t, database, "carol").ID
	dave := testkit.CreateUser(t, database, "dave").ID
	admin := testkit.CreateUser(t, database, "admin").ID
	testkit.GrantPathAccess(t, database, bob, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, carol, "users/carol", accessutil.Owner)

	album, err := database.Queries.CreateAlbum(context.Background(), db.CreateAlbumParams{
		Name:   "Grandma's birthday",
		UserID: bob,
	})
	if err != nil {
		t.Fatalf("create album: %v", err)
	}

	h := &guestHarness{
		database: database,
		bus:      eventbus.New(),
		storage:  store.Service,
		filesDir: store.FilesPath,
		bob:      bob,
		carol:    carol,
		dave:     dave,
		admin:    admin,
		albumID:  album.ID,
		now:      time.Date(2026, 8, 1, 12, 0, 0, 0, time.UTC),
	}

	principals := map[string]accessutil.Principal{
		"bob":   {UserID: bob},
		"carol": {UserID: carol},
		"dave":  {UserID: dave},
		"admin": {UserID: admin, IsAdmin: true},
	}

	albumDeps := albums.Deps{
		AuthRateLimiter:        ratelimitutil.NewWithRate(100, 100),
		Database:               database,
		EventBus:               h.bus,
		GuestUploadRateLimiter: ratelimitutil.NewWithRate(100, 100),
		Storage:                store.Service,
		VFSRegistry:            store.Registry,
		Now:                    h.currentTime,
	}
	for _, opt := range opts {
		opt(&albumDeps)
	}

	shareDeps := shares.Deps{
		AuthRateLimiter: ratelimitutil.NewWithRate(100, 100),
		Database:        database,
		EventBus:        h.bus,
		Storage:         store.Service,
		VFSRegistry:     store.Registry,
		ZipSlots:        downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{}),
		Now:             h.currentTime,
	}

	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			if as := c.Query("as"); as != "" {
				c = ctxutil.With(c, "principal", principals[as])
			}
			c.Next()
		}),
		testkit.WithRouter(albums.NewRouter(albumDeps)),
		testkit.WithRouter(shares.NewRouter(shareDeps)),
	)
	albums.RegisterGuestUploads(engine, albumDeps)
	shares.Register(engine, shareDeps)
	h.engine = engine

	return h
}

func (h *guestHarness) currentTime() time.Time {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.now
}

func (h *guestHarness) advance(d time.Duration) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.now = h.now.Add(d)
}

func (h *guestHarness) doJSON(method, path string, body any) *httptest.ResponseRecorder {
	var r io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		r = bytes.NewReader(b)
	}
	req := httptest.NewRequest(method, path, r)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func (h *guestHarness) createLink(t *testing.T, payload map[string]any) albums.GuestUploadLinkJSON {
	t.Helper()
	if payload == nil {
		payload = map[string]any{}
	}
	w := h.doJSON(http.MethodPost, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links?as=bob", payload)
	if w.Code != http.StatusCreated {
		t.Fatalf("create guest upload link = %d: %s", w.Code, w.Body.String())
	}
	var out albums.GuestUploadLinkJSON
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode created link: %v", err)
	}
	return out
}

func (h *guestHarness) uploadFile(t *testing.T, token, fileName, guestName string, data []byte, accept string) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	if guestName != "" {
		if err := mw.WriteField("guestName", guestName); err != nil {
			t.Fatalf("write guestName: %v", err)
		}
	}
	part, err := mw.CreateFormFile("files", fileName)
	if err != nil {
		t.Fatalf("create form file: %v", err)
	}
	if _, err := part.Write(data); err != nil {
		t.Fatalf("write file data: %v", err)
	}
	if err := mw.Close(); err != nil {
		t.Fatalf("close multipart: %v", err)
	}
	req := httptest.NewRequest(http.MethodPost, "/u/"+token+"/upload", &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func itoa(v int64) string {
	b, _ := json.Marshal(v)
	return string(b)
}

func tokenOf(path string) string {
	return strings.TrimPrefix(path, albums.GuestUploadPublicPrefix)
}

func TestGuestUpload_CreateUploadAttributeAndSummarize(t *testing.T) {
	h := newGuestHarness(t)
	sub, unsub := h.bus.Subscribe("guest-upload-test")
	defer unsub()

	link := h.createLink(t, map[string]any{})
	if !strings.HasPrefix(link.Path, "/u/") {
		t.Fatalf("path = %q, want /u/<token>", link.Path)
	}
	if link.RelPath != "users/bob/Photos/Guest uploads/Grandma's birthday" {
		t.Fatalf("default relPath = %q", link.RelPath)
	}
	if link.ExpiresAt == nil {
		t.Fatal("expected default 7-day expiry")
	}
	wantExpiry := h.currentTime().Add(time.Duration(shares.DefaultExpirySeconds) * time.Second)
	if !link.ExpiresAt.Equal(wantExpiry) {
		t.Fatalf("expiresAt = %v, want %v", link.ExpiresAt, wantExpiry)
	}
	if link.MaxUploads != albums.DefaultGuestMaxUploads || link.MaxBytes != albums.DefaultGuestMaxBytes {
		t.Fatalf("unexpected default caps: %+v", link)
	}

	token := tokenOf(link.Path)

	// Guest opens plain HTML page with no account / sign-in.
	pageReq := httptest.NewRequest(http.MethodGet, "/u/"+token, nil)
	pageW := httptest.NewRecorder()
	h.engine.ServeHTTP(pageW, pageReq)
	if pageW.Code != http.StatusOK {
		t.Fatalf("GET /u/:token = %d: %s", pageW.Code, pageW.Body.String())
	}
	body := pageW.Body.String()
	if !strings.Contains(body, "Add photos to Grandma&#39;s birthday") {
		t.Errorf("page missing album title heading: %s", body)
	}
	if strings.Contains(body, "users/bob") || strings.Contains(body, "bob") {
		t.Errorf("page leaked owner path or username")
	}
	if got := pageW.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	if got := pageW.Header().Get("X-Frame-Options"); got != "DENY" {
		t.Errorf("X-Frame-Options = %q, want DENY", got)
	}

	// Guest 1 ("Cousin Margaret") uploads a JPEG and an MP4; Guest 2 (unnamed) uploads a JPEG.
	w1 := h.uploadFile(t, token, "cake.jpg", "Cousin Margaret", validJPEGBytes, "application/json")
	if w1.Code != http.StatusCreated {
		t.Fatalf("upload 1 = %d: %s", w1.Code, w1.Body.String())
	}
	w2 := h.uploadFile(t, token, "singing.mp4", "Cousin Margaret", validMP4Bytes, "application/json")
	if w2.Code != http.StatusCreated {
		t.Fatalf("upload 2 = %d: %s", w2.Code, w2.Body.String())
	}
	w3 := h.uploadFile(t, token, "candles.jpg", "", validJPEGBytes, "application/json")
	if w3.Code != http.StatusCreated {
		t.Fatalf("upload 3 = %d: %s", w3.Code, w3.Body.String())
	}

	// Verify files landed on disk in the album folder.
	for _, name := range []string{"cake.jpg", "singing.mp4", "candles.jpg"} {
		full := filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath), name)
		if _, err := os.Stat(full); err != nil {
			t.Errorf("expected uploaded file %s on disk: %v", full, err)
		}
	}

	// Verify album items are attributed "Added by a guest" + optional guest name.
	itemsW := h.doJSON(http.MethodGet, "/api/v0/albums/"+itoa(h.albumID)+"/items?as=bob", nil)
	if itemsW.Code != http.StatusOK {
		t.Fatalf("list album items = %d: %s", itemsW.Code, itemsW.Body.String())
	}
	var items []albums.AlbumItemJSON
	if err := json.Unmarshal(itemsW.Body.Bytes(), &items); err != nil {
		t.Fatalf("decode album items: %v", err)
	}
	if len(items) != 3 {
		t.Fatalf("len(items) = %d, want 3", len(items))
	}
	byBase := map[string]albums.AlbumItemJSON{}
	for _, it := range items {
		byBase[filepath.Base(it.RelPath)] = it
		if !it.AddedByGuest {
			t.Errorf("item %s missing addedByGuest=true", it.RelPath)
		}
	}
	if byBase["cake.jpg"].GuestName != "Cousin Margaret" {
		t.Errorf("cake.jpg guestName = %q, want Cousin Margaret", byBase["cake.jpg"].GuestName)
	}
	if byBase["candles.jpg"].GuestName != "" {
		t.Errorf("candles.jpg guestName = %q, want empty", byBase["candles.jpg"].GuestName)
	}

	// Owner lists guest upload links and sees who & how many added.
	listW := h.doJSON(http.MethodGet, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links?as=bob", nil)
	if listW.Code != http.StatusOK {
		t.Fatalf("list links = %d: %s", listW.Code, listW.Body.String())
	}
	var listed albums.GuestUploadLinksResponse
	if err := json.Unmarshal(listW.Body.Bytes(), &listed); err != nil {
		t.Fatalf("decode listed links: %v", err)
	}
	if len(listed.Items) != 1 {
		t.Fatalf("len(listed.Items) = %d, want 1", len(listed.Items))
	}
	gotLink := listed.Items[0]
	if gotLink.UploadedCount != 3 {
		t.Errorf("uploadedCount = %d, want 3", gotLink.UploadedCount)
	}
	if len(gotLink.Contributors) != 2 {
		t.Fatalf("contributors = %+v, want 2 entries", gotLink.Contributors)
	}
	if gotLink.Contributors[0].Name != "Cousin Margaret" || gotLink.Contributors[0].PhotoCount != 2 {
		t.Errorf("first contributor = %+v, want Cousin Margaret (2)", gotLink.Contributors[0])
	}
	if gotLink.Contributors[1].Name != "" || gotLink.Contributors[1].PhotoCount != 1 {
		t.Errorf("second contributor = %+v, want unnamed (1)", gotLink.Contributors[1])
	}

	// Verify GET /u/:token NEVER exposes any uploaded filenames or guest names.
	pageW2 := httptest.NewRecorder()
	h.engine.ServeHTTP(pageW2, httptest.NewRequest(http.MethodGet, "/u/"+token, nil))
	body2 := pageW2.Body.String()
	for _, secret := range []string{"cake.jpg", "singing.mp4", "candles.jpg", "Cousin Margaret", "users/bob"} {
		if strings.Contains(body2, secret) {
			t.Errorf("guest upload page leaked %q", secret)
		}
	}

	// Verify upload, album-changed, and share-links-changed events were published.
	seen := map[eventbus.EventKind]bool{}
	for draining := true; draining; {
		select {
		case evt := <-sub:
			seen[evt.Kind] = true
		default:
			draining = false
		}
	}
	for _, want := range []eventbus.EventKind{
		eventbus.EventUpload,
		eventbus.EventAlbumsChanged,
		eventbus.EventShareLinksChanged,
	} {
		if !seen[want] {
			t.Errorf("expected %s event to be published", want)
		}
	}
}

func TestGuestUpload_SecurityCannotReadOrDeleteOrCrossUseTokens(t *testing.T) {
	h := newGuestHarness(t)

	// Place a pre-existing private photo in the album folder and add it to the album.
	link := h.createLink(t, map[string]any{})
	token := tokenOf(link.Path)
	secretPath := filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath), "existing_secret.jpg")
	if err := os.WriteFile(secretPath, validJPEGBytes, 0o600); err != nil {
		t.Fatalf("write secret file: %v", err)
	}
	if _, err := h.database.Queries.AddPhotoToAlbum(context.Background(), db.AddPhotoToAlbumParams{
		AlbumID:      h.albumID,
		DeviceSerial: "",
		RelPath:      link.RelPath + "/existing_secret.jpg",
	}); err != nil {
		t.Fatalf("add existing photo: %v", err)
	}

	// 1. Guest token on /s/:token (download share route) MUST return 404.
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/s/"+token, nil))
	if w.Code != http.StatusNotFound {
		t.Errorf("GET /s/<guest-token> = %d, want 404", w.Code)
	}

	// 2. Guest upload route MUST refuse DELETE, PUT, nested paths, etc.
	for _, tc := range []struct {
		method string
		path   string
	}{
		{http.MethodDelete, "/u/" + token},
		{http.MethodPut, "/u/" + token},
		{http.MethodDelete, "/u/" + token + "/upload"},
		{http.MethodGet, "/u/" + token + "/upload"},
		{http.MethodGet, "/u/" + token + "/files"},
		{http.MethodGet, "/u/" + token + "/existing_secret.jpg"},
		{http.MethodDelete, "/u/" + token + "/existing_secret.jpg"},
	} {
		rec := httptest.NewRecorder()
		h.engine.ServeHTTP(rec, httptest.NewRequest(tc.method, tc.path, nil))
		if rec.Code != http.StatusNotFound && rec.Code != http.StatusMethodNotAllowed {
			t.Errorf("%s %s = %d, want 404 or 405", tc.method, tc.path, rec.Code)
		}
	}

	// Verify existing file was untouched.
	if _, err := os.Stat(secretPath); err != nil {
		t.Fatalf("existing secret file missing after probe: %v", err)
	}

	// 3. Download share link token MUST NOT be accepted on /u/:token.
	shareW := h.doJSON(http.MethodPost, "/api/v0/shares?as=bob", map[string]any{
		"deviceSerial": "",
		"relPath":      link.RelPath + "/existing_secret.jpg",
	})
	if shareW.Code != http.StatusCreated {
		t.Fatalf("create download share link = %d: %s", shareW.Code, shareW.Body.String())
	}
	var dlLink shares.ShareLink
	if err := json.Unmarshal(shareW.Body.Bytes(), &dlLink); err != nil {
		t.Fatalf("decode download share link: %v", err)
	}
	dlToken := strings.TrimPrefix(dlLink.Path, shares.PublicPrefix)

	upWithDl := h.uploadFile(t, dlToken, "hack.jpg", "Mallory", validJPEGBytes, "application/json")
	if upWithDl.Code != http.StatusNotFound {
		t.Errorf("POST /u/<download-token>/upload = %d, want 404", upWithDl.Code)
	}

	// 4. /api/v0/shares MUST NOT list or mutate guest upload links.
	listSharesW := h.doJSON(http.MethodGet, "/api/v0/shares?as=bob", nil)
	if listSharesW.Code != http.StatusOK {
		t.Fatalf("list shares = %d", listSharesW.Code)
	}
	var sharesList shares.ListResult
	_ = json.Unmarshal(listSharesW.Body.Bytes(), &sharesList)
	for _, s := range sharesList.Items {
		if s.ID == link.ID {
			t.Errorf("guest upload link %d leaked into /api/v0/shares", link.ID)
		}
	}
	delViaShares := h.doJSON(http.MethodDelete, "/api/v0/shares/"+itoa(link.ID)+"?as=bob", nil)
	if delViaShares.Code != http.StatusNotFound {
		t.Errorf("DELETE /api/v0/shares/<guest-link-id> = %d, want 404", delViaShares.Code)
	}
}

func TestGuestUpload_SecurityCannotWriteOutsideAlbumOrOverwrite(t *testing.T) {
	h := newGuestHarness(t)
	link := h.createLink(t, map[string]any{})
	token := tokenOf(link.Path)

	// Pre-populate cake.jpg to verify guests can never overwrite an existing file.
	existingContent := append([]byte(nil), validJPEGBytes...)
	existingContent = append(existingContent, []byte("ORIGINAL")...)
	existingPath := filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath), "cake.jpg")
	if err := os.WriteFile(existingPath, existingContent, 0o600); err != nil {
		t.Fatalf("write existing cake.jpg: %v", err)
	}

	// Attempt path traversal filenames and collision.
	for _, name := range []string{"../../escape.jpg", "../sibling.jpg", "/etc/escape2.jpg", "cake.jpg"} {
		w := h.uploadFile(t, token, name, "Guest", validJPEGBytes, "application/json")
		if w.Code != http.StatusCreated {
			t.Fatalf("upload %q = %d: %s", name, w.Code, w.Body.String())
		}
	}

	// Verify nothing was written outside link.RelPath.
	for _, escaped := range []string{
		filepath.Join(h.filesDir, "users/bob/Photos/escape.jpg"),
		filepath.Join(h.filesDir, "users/bob/Photos/Guest uploads/sibling.jpg"),
		filepath.Join(h.filesDir, "escape.jpg"),
		filepath.Join(h.filesDir, "escape2.jpg"),
	} {
		if _, err := os.Stat(escaped); err == nil {
			t.Errorf("path traversal escaped album folder: %s", escaped)
		}
	}

	// Verify cake.jpg kept its original bytes and the new upload landed as cake_(1).jpg.
	gotExisting, err := os.ReadFile(existingPath)
	if err != nil {
		t.Fatalf("read existing cake.jpg: %v", err)
	}
	if !bytes.Equal(gotExisting, existingContent) {
		t.Errorf("existing cake.jpg was overwritten by guest upload")
	}
	numberedPath := filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath), "cake_(1).jpg")
	if _, err := os.Stat(numberedPath); err != nil {
		t.Errorf("expected collision-renamed cake_(1).jpg: %v", err)
	}

	// Creating links targeting disallowed folders MUST be refused.
	for _, badFolder := range []string{
		"users/bob",
		"users",
		"groups",
		".trash/deleted",
		"users/bob/../carol/Photos",
		"users/carol/Photos",
	} {
		w := h.doJSON(http.MethodPost, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links?as=bob", map[string]any{
			"relPath": badFolder,
		})
		if w.Code != http.StatusBadRequest {
			t.Errorf("create link with folder %q = %d, want 400: %s", badFolder, w.Code, w.Body.String())
		}
	}
}

func TestGuestUpload_RejectsNonMediaAndSpoofedFiles(t *testing.T) {
	h := newGuestHarness(t)
	link := h.createLink(t, map[string]any{})
	token := tokenOf(link.Path)

	cases := []struct {
		name     string
		fileName string
		data     []byte
		wantCode int
	}{
		{"plain text", "notes.txt", []byte("hello"), http.StatusUnsupportedMediaType},
		{"html file", "page.html", []byte("<html><script>alert(1)</script></html>"), http.StatusUnsupportedMediaType},
		{"svg file", "icon.svg", []byte("<svg xmlns='http://www.w3.org/2000/svg'></svg>"), http.StatusUnsupportedMediaType},
		{"html disguised as jpg", "trick.jpg", []byte("<!doctype html><script>alert(1)</script>"), http.StatusUnsupportedMediaType},
		{"shell script disguised as jpg", "run.jpg", []byte("#!/bin/sh\nrm -rf /\n"), http.StatusUnsupportedMediaType},
		{"elf disguised as mp4", "bin.mp4", []byte{0x7f, 'E', 'L', 'F', 2, 1, 1, 0, 0, 0, 0, 0}, http.StatusUnsupportedMediaType},
		{"zip disguised as jpg", "arch.jpg", []byte{'P', 'K', 0x03, 0x04, 0x14, 0x00}, http.StatusUnsupportedMediaType},
		{"empty jpg", "empty.jpg", []byte{}, http.StatusBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := h.uploadFile(t, token, tc.fileName, "Mallory", tc.data, "application/json")
			if w.Code != tc.wantCode {
				t.Errorf("upload %s = %d, want %d: %s", tc.name, w.Code, tc.wantCode, w.Body.String())
			}
		})
	}

	entries, err := os.ReadDir(filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath)))
	if err != nil {
		t.Fatalf("read target dir: %v", err)
	}
	if len(entries) != 0 {
		t.Errorf("rejected uploads left %d file(s) behind", len(entries))
	}
}

func TestGuestUpload_ExpiryRenewRevokeAndPurge(t *testing.T) {
	h := newGuestHarness(t)
	oneHour := int64(3600)
	link := h.createLink(t, map[string]any{"expiresInSeconds": oneHour})
	token := tokenOf(link.Path)

	// Upload one photo while active.
	if w := h.uploadFile(t, token, "before.jpg", "Sam", validJPEGBytes, "application/json"); w.Code != http.StatusCreated {
		t.Fatalf("upload while active = %d: %s", w.Code, w.Body.String())
	}

	// Expire the link.
	h.advance(2 * time.Hour)

	if w := httptest.NewRecorder(); func() int {
		h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/u/"+token, nil))
		return w.Code
	}() != http.StatusGone {
		t.Errorf("GET expired link = %d, want 410", w.Code)
	}
	if w := h.uploadFile(t, token, "after.jpg", "Sam", validJPEGBytes, "application/json"); w.Code != http.StatusGone {
		t.Errorf("POST expired link = %d, want 410: %s", w.Code, w.Body.String())
	}

	// Renewing extends expiry and revives uploads immediately.
	renewW := h.doJSON(http.MethodPatch, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links/"+itoa(link.ID)+"?as=bob", map[string]any{
		"expiresInSeconds": 7200,
	})
	if renewW.Code != http.StatusOK {
		t.Fatalf("renew = %d: %s", renewW.Code, renewW.Body.String())
	}
	if w := h.uploadFile(t, token, "revived.jpg", "Sam", validJPEGBytes, "application/json"); w.Code != http.StatusCreated {
		t.Fatalf("upload after renew = %d: %s", w.Code, w.Body.String())
	}

	// Revoking stops uploads immediately while keeping previously uploaded photos.
	revokeW := h.doJSON(http.MethodDelete, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links/"+itoa(link.ID)+"?as=bob", nil)
	if revokeW.Code != http.StatusNoContent {
		t.Fatalf("revoke = %d: %s", revokeW.Code, revokeW.Body.String())
	}
	if w := h.uploadFile(t, token, "post_revoke.jpg", "Sam", validJPEGBytes, "application/json"); w.Code != http.StatusNotFound {
		t.Errorf("upload after revoke = %d, want 404", w.Code)
	}

	// Previously uploaded photos still live in the album with guest attribution.
	itemsW := h.doJSON(http.MethodGet, "/api/v0/albums/"+itoa(h.albumID)+"/items?as=bob", nil)
	var items []albums.AlbumItemJSON
	_ = json.Unmarshal(itemsW.Body.Bytes(), &items)
	if len(items) != 2 {
		t.Fatalf("expected 2 uploaded photos to stay after revoke, got %d", len(items))
	}
	for _, it := range items {
		if !it.AddedByGuest || it.GuestName != "Sam" {
			t.Errorf("attribution lost after revoke: %+v", it)
		}
	}

	// Create a second link, expire it past the 30-day retention, and confirm
	// shares.PurgeExpired cleans it up automatically.
	link2 := h.createLink(t, map[string]any{"expiresInSeconds": oneHour})
	h.advance(shares.ExpiredRetention + 2*time.Hour)
	purged, err := shares.PurgeExpired(context.Background(), shares.PurgeExpiredParams{
		Database: h.database,
		EventBus: h.bus,
		Now:      h.currentTime,
	})
	if err != nil {
		t.Fatalf("PurgeExpired: %v", err)
	}
	if purged.Purged != 1 {
		t.Errorf("Purged = %d, want 1", purged.Purged)
	}
	if w := h.uploadFile(t, tokenOf(link2.Path), "late.jpg", "", validJPEGBytes, "application/json"); w.Code != http.StatusNotFound {
		t.Errorf("upload after purge = %d, want 404", w.Code)
	}
}

func TestGuestUpload_ManagementAccessControl(t *testing.T) {
	h := newGuestHarness(t)

	// Share album with carol as contributor.
	if _, err := h.database.Queries.UpsertAlbumShare(context.Background(), db.UpsertAlbumShareParams{
		AlbumID:  h.albumID,
		UserID:   h.carol,
		Role:     albums.ShareRoleContributor,
		SharedBy: sql.NullInt64{Int64: h.bob, Valid: true},
	}); err != nil {
		t.Fatalf("share album: %v", err)
	}

	// Contributor (carol) gets 403; non-member (dave) and admin get 404.
	for _, tc := range []struct {
		as   string
		want int
	}{
		{"carol", http.StatusForbidden},
		{"dave", http.StatusNotFound},
		{"admin", http.StatusNotFound},
	} {
		wList := h.doJSON(http.MethodGet, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links?as="+tc.as, nil)
		if wList.Code != tc.want {
			t.Errorf("GET as %s = %d, want %d", tc.as, wList.Code, tc.want)
		}
		wCreate := h.doJSON(http.MethodPost, "/api/v0/albums/"+itoa(h.albumID)+"/guest-upload-links?as="+tc.as, map[string]any{})
		if wCreate.Code != tc.want {
			t.Errorf("POST as %s = %d, want %d", tc.as, wCreate.Code, tc.want)
		}
	}

	// Favorites (system album) refuses guest upload links with 403.
	fav, err := favorites.EnsureFavoritesAlbum(context.Background(), h.database.Queries, h.bob)
	if err != nil {
		t.Fatalf("ensure favorites: %v", err)
	}
	wFav := h.doJSON(http.MethodPost, "/api/v0/albums/"+itoa(fav.ID)+"/guest-upload-links?as=bob", map[string]any{})
	if wFav.Code != http.StatusForbidden {
		t.Errorf("POST on Favorites = %d, want 403", wFav.Code)
	}
}

func TestGuestUpload_PerFileCapPerLinkCapAndRateLimit(t *testing.T) {
	h := newGuestHarness(t, func(d *albums.Deps) {
		d.MaxGuestFileBytes = 1024
		d.GuestUploadRateLimiter = ratelimitutil.NewWithRate(0.001, 4)
	})

	// Create link capped at 2 photos and 1500 total bytes.
	link := h.createLink(t, map[string]any{
		"maxUploads": 2,
		"maxBytes":   1500,
	})
	token := tokenOf(link.Path)

	// 1. Oversized single file (> 1024 bytes) is rejected with 413 and leaves no file.
	big := append(append([]byte(nil), validJPEGBytes...), bytes.Repeat([]byte{'A'}, 1100)...)
	if w := h.uploadFile(t, token, "too_big.jpg", "Guest", big, "application/json"); w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized file = %d, want 413: %s", w.Code, w.Body.String())
	}

	// 2. Two 600-byte files fit inside 1500-byte / 2-file cap.
	med := append(append([]byte(nil), validJPEGBytes...), bytes.Repeat([]byte{'B'}, 578)...)
	if w := h.uploadFile(t, token, "p1.jpg", "Guest", med, "application/json"); w.Code != http.StatusCreated {
		t.Fatalf("p1 = %d: %s", w.Code, w.Body.String())
	}
	if w := h.uploadFile(t, token, "p2.jpg", "Guest", med, "application/json"); w.Code != http.StatusCreated {
		t.Fatalf("p2 = %d: %s", w.Code, w.Body.String())
	}

	// 3. Third file hits per-link count cap (413).
	if w := h.uploadFile(t, token, "p3.jpg", "Guest", validJPEGBytes, "application/json"); w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("p3 over count cap = %d, want 413: %s", w.Code, w.Body.String())
	}

	// 4. Next request exhausts burst of 4 (429 with Retry-After).
	wRate := h.uploadFile(t, token, "p4.jpg", "Guest", validJPEGBytes, "application/json")
	if wRate.Code != http.StatusTooManyRequests {
		t.Fatalf("rate-limited request = %d, want 429: %s", wRate.Code, wRate.Body.String())
	}
	if wRate.Header().Get("Retry-After") == "" {
		t.Errorf("expected Retry-After header on 429")
	}
}

func TestGuestUpload_LargeUploadStreamsWithoutBuffering(t *testing.T) {
	const (
		largeSize  = 32 << 20 // 32 MiB valid streaming JPEG
		abortLimit = 2 << 20  // 2 MiB per-file cap for the early-abort check
	)

	h := newGuestHarness(t, func(d *albums.Deps) {
		d.MaxGuestFileBytes = 64 << 20
	})
	link := h.createLink(t, map[string]any{
		"maxBytes": 128 << 20,
	})
	token := tokenOf(link.Path)

	srv := httptest.NewServer(h.engine)
	defer srv.Close()

	// Stream a 32 MiB synthetic JPEG over a real HTTP pipe so neither client nor
	// server holds the 32 MiB body in memory.
	pr, pw := io.Pipe()
	mw := multipart.NewWriter(pw)
	contentType := mw.FormDataContentType()

	go func() {
		defer pw.Close()
		part, err := mw.CreateFormFile("files", "big_panorama.jpg")
		if err != nil {
			_ = pw.CloseWithError(err)
			return
		}
		// Write valid JPEG header, then stream 32 MiB of zeros in 64 KiB chunks, then EOI.
		if _, err := part.Write(validJPEGBytes[:len(validJPEGBytes)-2]); err != nil {
			_ = pw.CloseWithError(err)
			return
		}
		chunk := make([]byte, 64<<10)
		remaining := largeSize - len(validJPEGBytes)
		for remaining > 0 {
			n := min(len(chunk), remaining)
			if _, err := part.Write(chunk[:n]); err != nil {
				_ = pw.CloseWithError(err)
				return
			}
			remaining -= n
		}
		if _, err := part.Write(validJPEGBytes[len(validJPEGBytes)-2:]); err != nil {
			_ = pw.CloseWithError(err)
			return
		}
		_ = mw.Close()
	}()

	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)

	req, err := http.NewRequest(http.MethodPost, srv.URL+"/u/"+token+"/upload", pr)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Content-Type", contentType)
	req.Header.Set("Accept", "application/json")
	resp, err := srv.Client().Do(req)
	if err != nil {
		t.Fatalf("streamed upload failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("streamed upload status = %d: %s", resp.StatusCode, string(b))
	}

	var after runtime.MemStats
	runtime.ReadMemStats(&after)

	// Confirm all 32 MiB landed intact on disk.
	landed := filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath), "big_panorama.jpg")
	info, err := os.Stat(landed)
	if err != nil {
		t.Fatalf("stat landed file: %v", err)
	}
	if info.Size() != largeSize {
		t.Fatalf("landed size = %d, want %d", info.Size(), largeSize)
	}

	// Verify heap did not grow proportionally to the 32 MiB body (buffering the
	// whole body would allocate >= 32 MiB on HeapAlloc / TotalAlloc).
	if after.TotalAlloc-before.TotalAlloc >= largeSize {
		t.Errorf("streaming upload allocated %d bytes (>= %d file size); upload appears buffered in memory",
			after.TotalAlloc-before.TotalAlloc, largeSize)
	}

	// Also verify an upload exceeding MaxGuestFileBytes aborts mid-stream cleanly
	// without leaving any file behind.
	h2 := newGuestHarness(t, func(d *albums.Deps) {
		d.MaxGuestFileBytes = abortLimit
	})
	link2 := h2.createLink(t, map[string]any{})
	srv2 := httptest.NewServer(h2.engine)
	defer srv2.Close()

	pr2, pw2 := io.Pipe()
	mw2 := multipart.NewWriter(pw2)
	ct2 := mw2.FormDataContentType()
	go func() {
		defer pw2.Close()
		part, err := mw2.CreateFormFile("files", "oversized_stream.jpg")
		if err != nil {
			return
		}
		_, _ = part.Write(validJPEGBytes[:len(validJPEGBytes)-2])
		chunk := make([]byte, 64<<10)
		for written := 0; written < abortLimit*4; written += len(chunk) {
			if _, err := part.Write(chunk); err != nil {
				return
			}
		}
		_ = mw2.Close()
	}()

	req2, _ := http.NewRequest(http.MethodPost, srv2.URL+"/u/"+tokenOf(link2.Path)+"/upload", pr2)
	req2.Header.Set("Content-Type", ct2)
	req2.Header.Set("Accept", "application/json")
	resp2, err := srv2.Client().Do(req2)
	if err != nil {
		t.Fatalf("oversized streamed upload error: %v", err)
	}
	defer resp2.Body.Close()
	if resp2.StatusCode != http.StatusRequestEntityTooLarge {
		t.Errorf("oversized streamed upload status = %d, want 413", resp2.StatusCode)
	}
	entries, err := os.ReadDir(filepath.Join(h2.filesDir, filepath.FromSlash(link2.RelPath)))
	if err != nil {
		t.Fatalf("read dir after aborted upload: %v", err)
	}
	if len(entries) != 0 {
		t.Errorf("aborted oversized upload left %d file(s) behind", len(entries))
	}
}
