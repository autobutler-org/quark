package shares_test

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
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

const (
	bobFolder = "users/bob/Photos"
	bobFile   = "users/bob/Photos/beach.txt"
	bobSecret = "users/bob/Photos/private.jpg"
)

type harness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	storage  *storageutil.StorageService
	files    string
	bob      int64
	carol    int64
	dave     int64
	admin    int64
	mu       sync.Mutex
	now      time.Time
}

func newHarness(t *testing.T, opts ...func(*shares.Deps)) *harness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	bob := testkit.CreateUser(t, database, "bob").ID
	carol := testkit.CreateUser(t, database, "carol").ID
	dave := testkit.CreateUser(t, database, "dave").ID
	admin := testkit.CreateUser(t, database, "admin").ID
	testkit.GrantPathAccess(t, database, bob, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, carol, bobFolder, accessutil.Write)

	h := &harness{
		database: database,
		bus:      eventbus.New(),
		storage:  store.Service,
		files:    store.FilesPath,
		bob:      bob,
		carol:    carol,
		dave:     dave,
		admin:    admin,
		now:      time.Date(2026, 8, 1, 12, 0, 0, 0, time.UTC),
	}

	principals := map[string]accessutil.Principal{
		"bob":   {UserID: bob},
		"carol": {UserID: carol},
		"dave":  {UserID: dave},
		"admin": {UserID: admin, IsAdmin: true},
	}

	deps := shares.Deps{
		AuthRateLimiter: ratelimitutil.NewWithRate(100, 100),
		Database:        database,
		EventBus:        h.bus,
		Storage:         store.Service,
		VFSRegistry:     store.Registry,
		ZipSlots:        downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{}),
		Now:             h.currentTime,
	}
	for _, opt := range opts {
		opt(&deps)
	}

	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			if as := c.Query("as"); as != "" {
				c = ctxutil.With(c, "principal", principals[as])
			}
			c.Next()
		}),
		testkit.WithRouter(shares.NewRouter(deps)),
	)
	shares.Register(engine, deps)
	h.engine = engine

	h.write(t, bobFile, "hello grandma")
	h.write(t, bobFolder+"/notes.txt", "trip notes")
	return h
}

func (h *harness) currentTime() time.Time {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.now
}

func (h *harness) advance(d time.Duration) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.now = h.now.Add(d)
}

func (h *harness) write(t *testing.T, rel, body string) {
	t.Helper()
	p := filepath.Join(h.files, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func (h *harness) do(method, target, body string, headers ...string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	for i := 0; i+1 < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	rec := httptest.NewRecorder()
	h.engine.ServeHTTP(rec, req)
	return rec
}

func (h *harness) createLink(t *testing.T, as string, payload map[string]any) (int, shares.ShareLink) {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	rec := h.do(http.MethodPost, "/api/v1/shares?as="+as, string(raw), "Content-Type", "application/json")
	var link shares.ShareLink
	if rec.Code == http.StatusCreated {
		if err := json.Unmarshal(rec.Body.Bytes(), &link); err != nil {
			t.Fatalf("unmarshal created link: %v", err)
		}
	}
	return rec.Code, link
}

func TestCreateServeExpireExtendAndRevoke(t *testing.T) {
	h := newHarness(t)
	ch, unsub := h.bus.Subscribe("test")
	defer unsub()

	// Default expiry is 7 days when expiresInSeconds is omitted.
	code, link := h.createLink(t, "bob", map[string]any{"relPath": bobFile})
	if code != http.StatusCreated {
		t.Fatalf("POST /shares = %d, want 201", code)
	}
	if !strings.HasPrefix(link.Path, shares.PublicPrefix) || len(link.Path) < 20 {
		t.Fatalf("unexpected share path: %q", link.Path)
	}
	if link.ExpiresAt == nil {
		t.Fatal("expected default 7-day expiry, got nil")
	}
	wantExp := h.currentTime().Add(7 * 24 * time.Hour)
	if !link.ExpiresAt.Equal(wantExp) {
		t.Errorf("expiresAt = %v, want %v", link.ExpiresAt, wantExp)
	}
	if link.Expired || link.HasPassword || link.Name != "beach.txt" || link.IsDir {
		t.Errorf("unexpected created link metadata: %+v", link)
	}

	// Create event published without leaking token.
	select {
	case evt := <-ch:
		if evt.Kind != eventbus.EventShareLinksChanged {
			t.Fatalf("event kind = %q, want share_links_changed", evt.Kind)
		}
		data, ok := evt.Data.(eventbus.ShareLinksChanged)
		if !ok || data.LinkID != link.ID || data.UserID != h.bob {
			t.Errorf("unexpected event data: %#v", evt.Data)
		}
	default:
		t.Fatal("expected share_links_changed event after create")
	}

	// Public GET serves the file with attachment & security headers and increments accessCount.
	rec := h.do(http.MethodGet, link.Path, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s = %d, want 200: %s", link.Path, rec.Code, rec.Body.String())
	}
	if rec.Body.String() != "hello grandma" {
		t.Errorf("body = %q, want %q", rec.Body.String(), "hello grandma")
	}
	if got := rec.Header().Get("Content-Disposition"); !strings.Contains(got, "attachment") || !strings.Contains(got, "beach.txt") {
		t.Errorf("Content-Disposition = %q", got)
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	if got := rec.Header().Get("Content-Security-Policy"); got != "sandbox" {
		t.Errorf("Content-Security-Policy = %q, want sandbox", got)
	}
	if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}

	// HEAD does not increment accessCount.
	headRec := h.do(http.MethodHead, link.Path, "")
	if headRec.Code != http.StatusOK || headRec.Body.Len() != 0 {
		t.Errorf("HEAD = %d len=%d", headRec.Code, headRec.Body.Len())
	}

	// Range request works on streamed file.
	rangeRec := h.do(http.MethodGet, link.Path, "", "Range", "bytes=0-4")
	if rangeRec.Code != http.StatusPartialContent || rangeRec.Body.String() != "hello" {
		t.Errorf("Range GET = %d %q", rangeRec.Code, rangeRec.Body.String())
	}

	// Advance past 7-day expiry -> server enforces 410 Gone, never serves data.
	h.advance(7*24*time.Hour + time.Minute)
	goneHTML := h.do(http.MethodGet, link.Path, "")
	if goneHTML.Code != http.StatusGone {
		t.Fatalf("expired GET (HTML) = %d, want 410", goneHTML.Code)
	}
	if strings.Contains(goneHTML.Body.String(), "hello grandma") {
		t.Fatal("expired link leaked file contents")
	}
	if !strings.Contains(goneHTML.Body.String(), "This link has expired") {
		t.Errorf("expired HTML missing friendly copy: %s", goneHTML.Body.String())
	}

	goneJSON := h.do(http.MethodGet, link.Path, "", "Accept", "application/json")
	if goneJSON.Code != http.StatusGone {
		t.Fatalf("expired GET (JSON) = %d, want 410", goneJSON.Code)
	}
	var goneBody struct {
		Error   string `json:"error"`
		Expired bool   `json:"expired"`
	}
	if err := json.Unmarshal(goneJSON.Body.Bytes(), &goneBody); err != nil || !goneBody.Expired {
		t.Errorf("unexpected 410 JSON: %s", goneJSON.Body.String())
	}

	// List shows expired=true and accessCount=2 (GET + Range GET, not HEAD).
	listRec := h.do(http.MethodGet, "/api/v1/shares?as=bob", "")
	if listRec.Code != http.StatusOK {
		t.Fatalf("GET /shares = %d", listRec.Code)
	}
	var listed shares.ListResult
	if err := json.Unmarshal(listRec.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed.Items) != 1 || !listed.Items[0].Expired || listed.Items[0].AccessCount != 2 {
		t.Fatalf("unexpected listed items: %+v", listed.Items)
	}

	// Extend the expired link by 30 days -> revives it and publishes event.
	patchBody := `{"expiresInSeconds":2592000}`
	patchRec := h.do(http.MethodPatch, "/api/v1/shares/"+itoa(link.ID)+"?as=bob", patchBody, "Content-Type", "application/json")
	if patchRec.Code != http.StatusOK {
		t.Fatalf("PATCH /shares = %d: %s", patchRec.Code, patchRec.Body.String())
	}
	var extended shares.ShareLink
	if err := json.Unmarshal(patchRec.Body.Bytes(), &extended); err != nil {
		t.Fatal(err)
	}
	if extended.Expired || extended.ExpiresAt == nil {
		t.Fatalf("expected active extended link, got %+v", extended)
	}
	if rec := h.do(http.MethodGet, link.Path, ""); rec.Code != http.StatusOK {
		t.Fatalf("GET after extend = %d, want 200", rec.Code)
	}
	select {
	case evt := <-ch:
		if evt.Kind != eventbus.EventShareLinksChanged {
			t.Errorf("event after extend = %q", evt.Kind)
		}
	default:
		t.Error("expected share_links_changed event after extend")
	}

	// Extend to never (0) clears expiresAt.
	neverRec := h.do(http.MethodPatch, "/api/v1/shares/"+itoa(link.ID)+"?as=bob", `{"expiresInSeconds":0}`, "Content-Type", "application/json")
	if neverRec.Code != http.StatusOK {
		t.Fatalf("PATCH never = %d: %s", neverRec.Code, neverRec.Body.String())
	}
	var neverLink shares.ShareLink
	if err := json.Unmarshal(neverRec.Body.Bytes(), &neverLink); err != nil {
		t.Fatal(err)
	}
	if neverLink.ExpiresAt != nil || neverLink.Expired {
		t.Errorf("expected nil expiresAt, got %+v", neverLink)
	}
	<-ch // drain extend event

	// Revoke deletes immediately and publishes event.
	delRec := h.do(http.MethodDelete, "/api/v1/shares/"+itoa(link.ID)+"?as=bob", "")
	if delRec.Code != http.StatusNoContent {
		t.Fatalf("DELETE /shares = %d, want 204", delRec.Code)
	}
	if rec := h.do(http.MethodGet, link.Path, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("GET after revoke = %d, want 404", rec.Code)
	}
	select {
	case evt := <-ch:
		if evt.Kind != eventbus.EventShareLinksChanged {
			t.Errorf("event after revoke = %q", evt.Kind)
		}
	default:
		t.Error("expected share_links_changed event after revoke")
	}
}

func TestPasswordProtectionAndExpiryPrecedence(t *testing.T) {
	h := newHarness(t)
	code, link := h.createLink(t, "bob", map[string]any{
		"relPath":          bobFile,
		"expiresInSeconds": 3600,
		"password":         "sunshine",
	})
	if code != http.StatusCreated || !link.HasPassword {
		t.Fatalf("create password link = %d, hasPassword=%v", code, link.HasPassword)
	}

	// Missing password -> 401 HTML form and JSON.
	rec := h.do(http.MethodGet, link.Path, "")
	if rec.Code != http.StatusUnauthorized || !strings.Contains(rec.Body.String(), `<input id="password"`) {
		t.Fatalf("missing password HTML = %d", rec.Code)
	}
	recJSON := h.do(http.MethodGet, link.Path, "", "Accept", "application/json")
	if recJSON.Code != http.StatusUnauthorized || !strings.Contains(recJSON.Body.String(), `"passwordRequired":true`) {
		t.Fatalf("missing password JSON = %d %s", recJSON.Code, recJSON.Body.String())
	}

	// Wrong password -> 401.
	wrong := h.do(http.MethodGet, link.Path, "", "X-Share-Password", "wrong")
	if wrong.Code != http.StatusUnauthorized {
		t.Fatalf("wrong password = %d, want 401", wrong.Code)
	}

	// Correct password via header -> 200.
	okHeader := h.do(http.MethodGet, link.Path, "", "X-Share-Password", "sunshine")
	if okHeader.Code != http.StatusOK || okHeader.Body.String() != "hello grandma" {
		t.Fatalf("header auth = %d %q", okHeader.Code, okHeader.Body.String())
	}

	// Correct password via POST form -> 200.
	form := url.Values{"password": {"sunshine"}}.Encode()
	okForm := h.do(http.MethodPost, link.Path, form, "Content-Type", "application/x-www-form-urlencoded")
	if okForm.Code != http.StatusOK || okForm.Body.String() != "hello grandma" {
		t.Fatalf("form auth = %d %q", okForm.Code, okForm.Body.String())
	}

	// Once expired, returns 410 Gone even with no password.
	h.advance(2 * time.Hour)
	expired := h.do(http.MethodGet, link.Path, "")
	if expired.Code != http.StatusGone {
		t.Fatalf("expired password link = %d, want 410", expired.Code)
	}
}

func TestFolderDownloadAndPrivatePhotoExclusion(t *testing.T) {
	h := newHarness(t)
	h.write(t, bobSecret, "not-a-public-photo")
	if err := h.database.Queries.MarkPhotoVisibility(context.Background(), db.MarkPhotoVisibilityParams{
		UserID:       h.bob,
		DeviceSerial: "",
		RelPath:      bobSecret,
		State:        "private",
	}); err != nil {
		t.Fatal(err)
	}

	// Sharing the folder streams a zip without the private photo.
	code, folderLink := h.createLink(t, "bob", map[string]any{"relPath": bobFolder})
	if code != http.StatusCreated || !folderLink.IsDir {
		t.Fatalf("create folder link = %d isDir=%v", code, folderLink.IsDir)
	}
	rec := h.do(http.MethodGet, folderLink.Path, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("GET folder share = %d: %s", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/zip" {
		t.Errorf("Content-Type = %q, want application/zip", ct)
	}
	zr, err := zip.NewReader(bytes.NewReader(rec.Body.Bytes()), int64(rec.Body.Len()))
	if err != nil {
		t.Fatalf("open zip: %v", err)
	}
	names := map[string]string{}
	for _, f := range zr.File {
		rc, err := f.Open()
		if err != nil {
			t.Fatal(err)
		}
		b, _ := io.ReadAll(rc)
		rc.Close()
		names[f.Name] = string(b)
	}
	if names["Photos/beach.txt"] != "hello grandma" || names["Photos/notes.txt"] != "trip notes" {
		t.Errorf("unexpected zip entries: %+v", names)
	}
	if _, leaked := names["Photos/private.jpg"]; leaked {
		t.Fatal("private photo was leaked in folder share zip")
	}

	// Direct link to a private photo returns 404.
	code, privLink := h.createLink(t, "bob", map[string]any{"relPath": bobSecret})
	if code != http.StatusCreated {
		t.Fatalf("create link on private photo = %d", code)
	}
	if rec := h.do(http.MethodGet, privLink.Path, ""); rec.Code != http.StatusNotFound {
		t.Errorf("GET private photo share = %d, want 404", rec.Code)
	}
}

func TestPermissionsValidationAndRateLimit(t *testing.T) {
	h := newHarness(t, func(d *shares.Deps) {
		d.AuthRateLimiter = ratelimitutil.NewWithRate(1, 2)
	})

	// Non-owners cannot create a share link.
	if code, _ := h.createLink(t, "carol", map[string]any{"relPath": bobFile}); code != http.StatusForbidden {
		t.Errorf("carol create = %d, want 403", code)
	}
	if code, _ := h.createLink(t, "dave", map[string]any{"relPath": bobFile}); code != http.StatusNotFound && code != http.StatusForbidden {
		t.Errorf("dave create = %d, want 403/404", code)
	}

	// Broad roots are refused even for owners/admins.
	for _, broad := range []string{"users/bob", "users", "groups"} {
		if code, _ := h.createLink(t, "admin", map[string]any{"relPath": broad}); code != http.StatusBadRequest {
			t.Errorf("create on %q = %d, want 400", broad, code)
		}
	}

	// Invalid expiry / password lengths are refused.
	if code, _ := h.createLink(t, "bob", map[string]any{"relPath": bobFile, "expiresInSeconds": -1}); code != http.StatusBadRequest {
		t.Errorf("negative expiry = %d, want 400", code)
	}
	if code, _ := h.createLink(t, "bob", map[string]any{"relPath": bobFile, "password": strings.Repeat("a", 73)}); code != http.StatusBadRequest {
		t.Errorf("oversized password = %d, want 400", code)
	}

	code, link := h.createLink(t, "bob", map[string]any{"relPath": bobFile})
	if code != http.StatusCreated {
		t.Fatalf("bob create = %d", code)
	}

	// Dave cannot see bob's links, extend, or revoke them.
	daveList := h.do(http.MethodGet, "/api/v1/shares?as=dave", "")
	if !strings.Contains(daveList.Body.String(), `"items":[]`) {
		t.Errorf("dave saw bob's links: %s", daveList.Body.String())
	}
	if rec := h.do(http.MethodPatch, "/api/v1/shares/"+itoa(link.ID)+"?as=dave", `{"expiresInSeconds":3600}`, "Content-Type", "application/json"); rec.Code != http.StatusForbidden {
		t.Errorf("dave patch = %d, want 403", rec.Code)
	}
	if rec := h.do(http.MethodDelete, "/api/v1/shares/"+itoa(link.ID)+"?as=dave", ""); rec.Code != http.StatusForbidden {
		t.Errorf("dave delete = %d, want 403", rec.Code)
	}

	// Admin sees all links and can revoke bob's link.
	adminList := h.do(http.MethodGet, "/api/v1/shares?as=admin", "")
	if !strings.Contains(adminList.Body.String(), link.Path) {
		t.Errorf("admin list missing bob's link: %s", adminList.Body.String())
	}

	// Rate limiter triggers 429 on burst against /s/:token.
	_ = h.do(http.MethodGet, link.Path, "")
	_ = h.do(http.MethodGet, link.Path, "")
	limited := h.do(http.MethodGet, link.Path, "")
	if limited.Code != http.StatusTooManyRequests {
		t.Errorf("third rapid request = %d, want 429", limited.Code)
	}
}

func TestPurgeExpiredAndMoveDeleteHooks(t *testing.T) {
	h := newHarness(t)
	ch, unsub := h.bus.Subscribe("purge")
	defer unsub()

	// Create one 1-day link and one never-expiring link.
	code, shortLink := h.createLink(t, "bob", map[string]any{"relPath": bobFile, "expiresInSeconds": 86400})
	if code != http.StatusCreated {
		t.Fatalf("create short link = %d", code)
	}
	code, neverLink := h.createLink(t, "bob", map[string]any{"relPath": bobFile, "expiresInSeconds": 0})
	if code != http.StatusCreated {
		t.Fatalf("create never link = %d", code)
	}
	<-ch
	<-ch

	// 10 days after expiry: still within 30-day retention, so purge removes 0.
	h.advance(11 * 24 * time.Hour)
	res, err := shares.PurgeExpired(context.Background(), shares.PurgeExpiredParams{
		Database: h.database,
		EventBus: h.bus,
		Now:      h.currentTime,
	})
	if err != nil || res.Purged != 0 {
		t.Fatalf("early purge = %+v, err=%v", res, err)
	}

	// 31 days after expiry: purge removes shortLink, keeps neverLink, publishes event.
	h.advance(21 * 24 * time.Hour)
	res, err = shares.PurgeExpired(context.Background(), shares.PurgeExpiredParams{
		Database: h.database,
		EventBus: h.bus,
		Now:      h.currentTime,
	})
	if err != nil || res.Purged != 1 {
		t.Fatalf("late purge = %+v, err=%v", res, err)
	}
	select {
	case evt := <-ch:
		if evt.Kind != eventbus.EventShareLinksChanged {
			t.Errorf("purge event = %q", evt.Kind)
		}
	default:
		t.Error("expected share_links_changed event after purge")
	}
	if rec := h.do(http.MethodGet, shortLink.Path, ""); rec.Code != http.StatusNotFound {
		t.Errorf("purged link = %d, want 404", rec.Code)
	}
	if rec := h.do(http.MethodGet, neverLink.Path, ""); rec.Code != http.StatusOK {
		t.Errorf("never-expiring link = %d, want 200", rec.Code)
	}

	// Moving the file via accessutil.MoveRows keeps the link working.
	movedPath := "users/bob/Photos/renamed.txt"
	if err := os.Rename(
		filepath.Join(h.files, filepath.FromSlash(bobFile)),
		filepath.Join(h.files, filepath.FromSlash(movedPath)),
	); err != nil {
		t.Fatal(err)
	}
	if _, err := accessutil.MoveRows(accessutil.MoveRowsParams{
		Ctx:      context.Background(),
		Database: h.database,
		OldPath:  bobFile,
		NewPath:  movedPath,
	}); err != nil {
		t.Fatal(err)
	}
	if rec := h.do(http.MethodGet, neverLink.Path, ""); rec.Code != http.StatusOK || rec.Body.String() != "hello grandma" {
		t.Errorf("link after move = %d %q", rec.Code, rec.Body.String())
	}

	// Permanently deleting via accessutil.DeleteRows removes the link and publishes event.
	if _, err := accessutil.DeleteRows(accessutil.DeleteRowsParams{
		Ctx:      context.Background(),
		Database: h.database,
		EventBus: h.bus,
		Paths:    []string{movedPath},
	}); err != nil {
		t.Fatal(err)
	}
	if rec := h.do(http.MethodGet, neverLink.Path, ""); rec.Code != http.StatusNotFound {
		t.Errorf("link after delete = %d, want 404", rec.Code)
	}
}

func TestEventFilteringAndRelayRoundTrip(t *testing.T) {
	h := newHarness(t)
	evt := eventbus.Event{
		Kind: eventbus.EventShareLinksChanged,
		Data: eventbus.ShareLinksChanged{
			LinkID:       42,
			DeviceSerial: "",
			RelPath:      bobFile,
			UserID:       h.bob,
		},
	}

	raw, err := eventbus.EncodeRelayPayload("origin-1", "public", evt)
	if err != nil {
		t.Fatalf("EncodeRelayPayload: %v", err)
	}
	_, decoded, err := eventbus.DecodeRelayPayload(raw)
	if err != nil {
		t.Fatalf("DecodeRelayPayload: %v", err)
	}
	got, ok := decoded.Data.(eventbus.ShareLinksChanged)
	if !ok || got.LinkID != 42 || got.UserID != h.bob || got.RelPath != bobFile {
		t.Fatalf("unexpected decoded payload: %#v", decoded.Data)
	}

	load := func(p accessutil.Principal) accessutil.Access {
		res, err := accessutil.Load(accessutil.LoadParams{
			Ctx:       context.Background(),
			Database:  h.database,
			Storage:   h.storage,
			Principal: p,
		})
		if err != nil {
			t.Fatal(err)
		}
		return res.Access
	}

	// Creator hears it; admin hears it; unrelated user does not.
	creator := load(accessutil.Principal{UserID: h.bob})
	admin := load(accessutil.Principal{UserID: h.admin, IsAdmin: true})
	other := load(accessutil.Principal{UserID: h.dave})

	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: creator, Event: decoded}).Deliver {
		t.Error("creator should hear share_links_changed")
	}
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: decoded}).Deliver {
		t.Error("admin should hear share_links_changed")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: other, Event: decoded}).Deliver {
		t.Error("unrelated user should not hear share_links_changed")
	}
}

func itoa(v int64) string {
	return string(bytes.TrimSpace(mustMarshal(v)))
}

func mustMarshal(v any) []byte {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}
