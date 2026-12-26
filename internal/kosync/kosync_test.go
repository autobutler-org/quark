package kosync_test

// cspell:ignore kosync KOReader opds OPDS rootfiles OEBPS oebps itemref idref DocFragment XPointer xpointer Paperwhite

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/kosync"
	"github.com/autobutler-org/quark/internal/opds"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func md5Hex(s string) string {
	sum := md5.Sum([]byte(s))
	return hex.EncodeToString(sum[:])
}

func buildMinimalEPUB(t *testing.T, title, bodyText string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	writePart := func(name string, data []byte) {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("zip create %s: %v", name, err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatalf("zip write %s: %v", name, err)
		}
	}
	writePart("mimetype", []byte("application/epub+zip"))
	writePart("META-INF/container.xml", []byte(`<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`))
	opf := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>%s</dc:title>
    <dc:creator>Author Name</dc:creator>
  </metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</package>`, title)
	writePart("OEBPS/content.opf", []byte(opf))
	writePart("OEBPS/ch1.xhtml", []byte(`<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><body><p>`+bodyText+`</p></body></html>`))
	if err := zw.Close(); err != nil {
		t.Fatalf("close epub: %v", err)
	}
	return buf.Bytes()
}

func buildMinimalCBZ(t *testing.T, pages int) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 1; i <= pages; i++ {
		w, err := zw.Create(fmt.Sprintf("page-%03d.jpg", i))
		if err != nil {
			t.Fatalf("cbz create: %v", err)
		}
		_, _ = w.Write([]byte{0xff, 0xd8, 0xff, 0xd9})
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("close cbz: %v", err)
	}
	return buf.Bytes()
}

type kosyncFixture struct {
	database      *db.DatabaseSqlc
	storage       testkit.Storage
	engine        *gin.Engine
	alice         db.User
	bob           db.User
	aliceToken    string
	bobToken      string
	aliceKOPass   string
	aliceCombined string
	aliceOPDSOnly string
	bobKOPass     string
	clockUnix     atomic.Int64
}

func newKosyncFixture(t *testing.T) *kosyncFixture {
	t.Helper()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t)

	alice, adminSetup := testkit.CreateAdmin(t, database, "alice", "alice-pw", storage.Files)
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pw")
	bobLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pw"),
	})
	if err != nil {
		t.Fatalf("bob login: %v", err)
	}

	// Shared folder readable by both Alice and Bob; Alice's private folder hidden from Bob.
	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)

	f := &kosyncFixture{
		database:   database,
		storage:    storage,
		alice:      alice,
		bob:        bob,
		aliceToken: adminSetup.SessionToken,
		bobToken:   bobLogin.SessionToken,
	}
	f.clockUnix.Store(1766520000)
	nowFn := func() time.Time { return time.Unix(f.clockUnix.Load(), 0).UTC() }

	mainLoginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{Database: database})
	kosyncLoginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "kosync",
	})
	opdsLoginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "opds",
	})

	authRouter := auth.NewRouter(auth.Deps{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      mainLoginGuard,
	})
	readingRouter := reading.NewRouter(reading.Deps{
		Database:    database,
		Storage:     storage.Service,
		VFSRegistry: storage.Registry,
	})
	kosyncDeps := kosync.Deps{
		Database:      database,
		LoginGuard:    kosyncLoginGuard,
		Storage:       storage.Service,
		VFSRegistry:   storage.Registry,
		LANAddresses:  func() []string { return []string{"quark.local", "192.168.1.42"} },
		RemoteURL:     func() string { return "https://quark.tail.ts.net" },
		AuthLimiter:   ratelimitutil.NewWithRate(1000, 1000),
		UnauthLimiter: ratelimitutil.NewWithRate(1000, 1000),
		Now:           nowFn,
	}
	opdsDeps := opds.Deps{
		Database:      database,
		LoginGuard:    opdsLoginGuard,
		Storage:       storage.Service,
		VFSRegistry:   storage.Registry,
		ProbeLimiter:  ratelimitutil.NewWithRate(1000, 1000),
		BrowseLimiter: ratelimitutil.NewWithRate(1000, 1000),
	}

	engine := testkit.NewAuthEngine(t, middleware.Config{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      mainLoginGuard,
	}, authRouter, readingRouter)

	// Mount kosync info router under AppBooks just like internal/server/routes.go.
	booksGroup := engine.Group("/api/v1", middleware.RequireApp(database, authutil.AppBooks))
	for _, r := range kosync.NewRouter(kosyncDeps).Routes() {
		booksGroup.Handle(r.Method, r.Path, r.Handler)
	}
	// Mount third-party protocol handlers outside /api/v1.
	kosync.Register(engine, kosyncDeps)
	opds.Register(engine, opdsDeps)
	f.engine = engine

	aliceKO, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  alice.ID,
		Label:   "Kobo Clara",
		Scope:   authutil.ScopeBooksKOReader,
	})
	if err != nil {
		t.Fatalf("create alice kosync pw: %v", err)
	}
	f.aliceKOPass = aliceKO.Password

	aliceComb, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  alice.ID,
		Label:   "Paperwhite",
		Scope:   authutil.ScopeBooksOPDSAndKOReader,
	})
	if err != nil {
		t.Fatalf("create alice combined pw: %v", err)
	}
	f.aliceCombined = aliceComb.Password

	aliceOPDS, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  alice.ID,
		Label:   "OPDS Tablet",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatalf("create alice opds-only pw: %v", err)
	}
	f.aliceOPDSOnly = aliceOPDS.Password

	bobKO, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  bob.ID,
		Label:   "Bob's Kobo",
		Scope:   authutil.ScopeBooksKOReader,
	})
	if err != nil {
		t.Fatalf("create bob kosync pw: %v", err)
	}
	f.bobKOPass = bobKO.Password

	return f
}

func (f *kosyncFixture) putAndIndexBook(t *testing.T, relPath string, data []byte) string {
	t.Helper()
	ctx := context.Background()
	if err := f.storage.Files.Write(ctx, relPath, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write %s: %v", relPath, err)
	}
	if _, err := books.IndexBook(ctx, f.database.Db, f.storage.Files, "", relPath); err != nil {
		t.Fatalf("IndexBook(%s): %v", relPath, err)
	}
	hash, err := books.PartialMD5(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("PartialMD5(%s): %v", relPath, err)
	}
	return hash
}

func (f *kosyncFixture) doKosync(method, path, username, userKey string, body any, remoteAddr string) *httptest.ResponseRecorder {
	var bodyReader *bytes.Reader
	if body != nil {
		raw, _ := json.Marshal(body)
		bodyReader = bytes.NewReader(raw)
	} else {
		bodyReader = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, path, bodyReader)
	req.Header.Set("Accept", "application/vnd.koreader.v1+json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if username != "" {
		req.Header.Set("x-auth-user", username)
	}
	if userKey != "" {
		req.Header.Set("x-auth-key", userKey)
	}
	if remoteAddr != "" {
		req.RemoteAddr = remoteAddr
	}
	return testkit.Serve(f.engine, req)
}

func TestKosyncProtocolEndpointsAndAuth(t *testing.T) {
	f := newKosyncFixture(t)

	// Healthcheck works with single or double slash without auth.
	for _, p := range []string{"/kosync/healthcheck", "/kosync//healthcheck"} {
		w := f.doKosync(http.MethodGet, p, "", "", nil, "127.0.0.1:1234")
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s status = %d, want 200 (%s)", p, w.Code, w.Body.String())
		}
		got := testkit.DecodeJSON[map[string]string](t, w)
		if got["state"] != "OK" {
			t.Fatalf("GET %s body = %+v", p, got)
		}
	}

	// Register is refused with 402 and helpful guidance.
	w := f.doKosync(http.MethodPost, "/kosync/users/create", "", "", map[string]string{
		"username": "new_user",
		"password": md5Hex("secret"),
	}, "127.0.0.1:1234")
	if w.Code != http.StatusPaymentRequired {
		t.Fatalf("POST /users/create status = %d, want 402 (%s)", w.Code, w.Body.String())
	}
	if !strings.Contains(w.Body.String(), "Quark Settings") {
		t.Fatalf("POST /users/create body = %s", w.Body.String())
	}

	// /users/me and /users/password are refused with 403.
	w = f.doKosync(http.MethodDelete, "/kosync/users/me", "alice", md5Hex(f.aliceKOPass), nil, "127.0.0.1:1234")
	if w.Code != http.StatusForbidden {
		t.Fatalf("DELETE /users/me status = %d, want 403", w.Code)
	}
	w = f.doKosync(http.MethodPut, "/kosync/users/password", "alice", md5Hex(f.aliceKOPass), nil, "127.0.0.1:1234")
	if w.Code != http.StatusForbidden {
		t.Fatalf("PUT /users/password status = %d, want 403", w.Code)
	}

	// All 4 canonical Crockford spellings authenticate on /kosync/users/auth and /kosync//users/auth.
	ungrouped := strings.ReplaceAll(f.aliceKOPass, "-", "")
	for _, spelling := range []string{
		strings.ToLower(ungrouped),
		f.aliceKOPass,
		ungrouped,
		strings.ToLower(f.aliceKOPass),
	} {
		for _, p := range []string{"/kosync/users/auth", "/kosync//users/auth"} {
			w := f.doKosync(http.MethodGet, p, "alice", md5Hex(spelling), nil, "127.0.0.1:1234")
			if w.Code != http.StatusOK {
				t.Fatalf("GET %s (%q) status = %d, want 200 (%s)", p, spelling, w.Code, w.Body.String())
			}
			got := testkit.DecodeJSON[map[string]string](t, w)
			if got["authorized"] != "OK" {
				t.Fatalf("GET %s body = %+v", p, got)
			}
		}
	}

	// Scope isolation: OPDS-only rejected on kosync; kosync-only rejected on OPDS;
	// combined books:opds,books:koreader accepted on both.
	w = f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", md5Hex(f.aliceOPDSOnly), nil, "127.0.0.1:1234")
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("OPDS-only on kosync status = %d, want 401", w.Code)
	}
	w = f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", md5Hex(f.aliceCombined), nil, "127.0.0.1:1234")
	if w.Code != http.StatusOK {
		t.Fatalf("combined on kosync status = %d, want 200", w.Code)
	}
	opdsReq := httptest.NewRequest(http.MethodGet, "/opds", nil)
	opdsReq.RemoteAddr = "127.0.0.1:1234"
	opdsReq.Header.Set("Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte("alice:"+f.aliceKOPass)))
	if rec := testkit.Serve(f.engine, opdsReq); rec.Code != http.StatusUnauthorized {
		t.Fatalf("kosync-only on /opds status = %d, want 401", rec.Code)
	}
	opdsReq2 := httptest.NewRequest(http.MethodGet, "/opds", nil)
	opdsReq2.RemoteAddr = "127.0.0.1:1234"
	opdsReq2.Header.Set("Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte("alice:"+f.aliceCombined)))
	if rec := testkit.Serve(f.engine, opdsReq2); rec.Code != http.StatusOK {
		t.Fatalf("combined on /opds status = %d, want 200 (%s)", rec.Code, rec.Body.String())
	}

	// Account password, authKey, and missing headers are refused with 401.
	for _, key := range []string{"", md5Hex("alice-pw"), md5Hex(dbtest.AuthKey("alice-pw"))} {
		w := f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", key, nil, "127.0.0.1:1234")
		if w.Code != http.StatusUnauthorized {
			t.Fatalf("key %q status = %d, want 401", key, w.Code)
		}
	}

	// Invalid PUT/GET progress payloads return 403 Invalid request.
	koKey := md5Hex(f.aliceKOPass)
	for _, bad := range []map[string]any{
		{"document": "../bad", "progress": "1", "percentage": 0.5},
		{"document": "abc123", "progress": "1", "percentage": 1.5},
		{"document": "abc123", "progress": "1", "percentage": -0.1},
		{"document": "abc123", "progress": "1"},
		{"document": "abc123", "progress": strings.Repeat("x", 1025), "percentage": 0.5},
	} {
		w := f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, bad, "127.0.0.1:1234")
		if w.Code != http.StatusForbidden {
			t.Fatalf("bad PUT %+v status = %d, want 403 (%s)", bad, w.Code, w.Body.String())
		}
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/bad-doc-id!", "alice", koKey, nil, "127.0.0.1:1234")
	if w.Code != http.StatusForbidden {
		t.Fatalf("bad GET doc status = %d, want 403", w.Code)
	}
}

func TestKosyncSecurityPerimeterAndSetupInfo(t *testing.T) {
	f := newKosyncFixture(t)
	ctx := context.Background()
	koKey := md5Hex(f.aliceKOPass)

	// Public internet IP is blocked with 403 on every /kosync route (including healthcheck).
	for _, p := range []string{"/kosync/healthcheck", "/kosync/users/auth", "/kosync/syncs/progress/abc"} {
		w := f.doKosync(http.MethodGet, p, "alice", koKey, nil, "203.0.113.10:5555")
		if w.Code != http.StatusForbidden {
			t.Fatalf("public IP GET %s status = %d, want 403", p, w.Code)
		}
	}

	// Tailscale CGNAT and IPv6 ULA are allowed.
	for _, addr := range []string{"100.64.0.5:4321", "[fd7a:115c:a1e0::1]:4321"} {
		w := f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", koKey, nil, addr)
		if w.Code != http.StatusOK {
			t.Fatalf("private addr %s status = %d, want 200", addr, w.Code)
		}
	}

	// Isolated KosyncLoginGuard: 5 bad attempts lock out kosync (429) without
	// locking out /api/v1/auth/login.
	badKey := md5Hex("0000-0000-0000-0000-0000")
	for range 5 {
		w := f.doKosync(http.MethodGet, "/kosync/users/auth", "bob", badKey, nil, "192.168.1.99:4444")
		if w.Code != http.StatusUnauthorized {
			t.Fatalf("failed kosync attempt status = %d, want 401", w.Code)
		}
	}
	locked := f.doKosync(http.MethodGet, "/kosync/users/auth", "bob", md5Hex(f.bobKOPass), nil, "192.168.1.99:4444")
	if locked.Code != http.StatusTooManyRequests || locked.Header().Get("Retry-After") == "" {
		t.Fatalf("locked kosync status = %d Retry-After=%q, want 429", locked.Code, locked.Header().Get("Retry-After"))
	}
	// Main Quark login for bob from the exact same IP still succeeds!
	loginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(
		fmt.Sprintf(`{"username":"bob","authKey":%q}`, dbtest.AuthKey("bob-pw")),
	))
	loginReq.Header.Set("Content-Type", "application/json")
	loginReq.RemoteAddr = "192.168.1.99:4444"
	if rec := testkit.Serve(f.engine, loginReq); rec.Code != http.StatusOK {
		t.Fatalf("main login after kosync lockout status = %d, want 200 (%s)", rec.Code, rec.Body.String())
	}

	// Revoked password returns 401 without tripping lockout even after 8 retries.
	listed, err := authutil.ListDevicePasswords(ctx, f.database.Queries, f.alice.ID, authutil.ScopeBooksKOReader)
	if err != nil || len(listed) == 0 {
		t.Fatalf("list alice passwords: %+v, %v", listed, err)
	}
	var koID int64
	for _, p := range listed {
		if p.Label == "Kobo Clara" {
			koID = p.ID
		}
	}
	if ok, err := authutil.RevokeDevicePassword(ctx, f.database.Queries, f.alice.ID, koID); err != nil || !ok {
		t.Fatalf("revoke: %v, %v", ok, err)
	}
	for i := range 8 {
		w := f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", koKey, nil, "192.168.1.77:1111")
		if w.Code != http.StatusUnauthorized {
			t.Fatalf("revoked retry %d status = %d, want 401 (must not lock out)", i, w.Code)
		}
	}
	// Combined password still works from the same IP after revoked retries.
	w := f.doKosync(http.MethodGet, "/kosync/users/auth", "alice", md5Hex(f.aliceCombined), nil, "192.168.1.77:1111")
	if w.Code != http.StatusOK {
		t.Fatalf("combined after revoked retries status = %d, want 200", w.Code)
	}

	// Setup info endpoint returns addresses, username, scopes, and plain-language guides.
	infoRec := testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/kosync/info", f.aliceToken, nil)
	if infoRec.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/kosync/info status = %d, want 200 (%s)", infoRec.Code, infoRec.Body.String())
	}
	info := testkit.DecodeJSON[kosync.SetupInfo](t, infoRec)
	if info.SyncPath != "/kosync" || info.Username != "alice" || info.Scope != authutil.ScopeBooksKOReader || info.CombinedScope != authutil.ScopeBooksOPDSAndKOReader {
		t.Fatalf("unexpected info: %+v", info)
	}
	if len(info.Addresses) != 3 || len(info.Guides) == 0 {
		t.Fatalf("unexpected addresses/guides: %+v", info)
	}

	// Removing Books app grant immediately blocks both /kosync and /api/v1/kosync/info.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: f.database,
		Username: "bob",
		Apps:     []string{authutil.AppFiles},
	}); err != nil {
		t.Fatal(err)
	}
	w = f.doKosync(http.MethodGet, "/kosync/users/auth", "bob", md5Hex(f.bobKOPass), nil, "127.0.0.1:2222")
	if w.Code != http.StatusForbidden {
		t.Fatalf("bob without Books grant /kosync/users/auth = %d, want 403", w.Code)
	}
	infoBob := testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/kosync/info", f.bobToken, nil)
	if infoBob.Code != http.StatusForbidden {
		t.Fatalf("bob without Books grant /api/v1/kosync/info = %d, want 403", infoBob.Code)
	}
}

func TestKosyncConversionAndCloseEchoGuard(t *testing.T) {
	f := newKosyncFixture(t)
	ctx := context.Background()
	koKey := md5Hex(f.aliceKOPass)

	// 1. EPUB: unread -> KOReader push -> KOReader lossless pull -> Quark save ->
	//    KOReader pull (empty progress) -> close-echo guard -> real page turn -> finished sticky.
	epubHash := f.putAndIndexBook(t, "shared/Dune.epub", buildMinimalEPUB(t, "Dune", "Fear is the mind-killer."))

	// Unread returns 200 {}.
	w := f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+epubHash, "alice", koKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "{}" {
		t.Fatalf("unread GET = %d %q, want 200 {}", w.Code, w.Body.String())
	}

	// KOReader pushes progress with XPointer + optional metadata.
	xpointer1 := "/body/DocFragment[5]/body/div[1]/p[12]/text()[1].40"
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   epubHash,
		"progress":   xpointer1,
		"percentage": 0.4235,
		"device":     "Kobo_clara_hd",
		"device_id":  "kobo-001",
		"metadata":   map[string]any{"title": "Dune"},
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("EPUB PUT = %d (%s)", w.Code, w.Body.String())
	}
	putResp := testkit.DecodeJSON[map[string]any](t, w)
	if putResp["document"] != epubHash || int64(putResp["timestamp"].(float64)) != 1766520000 {
		t.Fatalf("PUT resp = %+v", putResp)
	}

	// reading_state stores percentage locator + chapterHint + friendly device label ("Kobo Clara").
	st, err := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})
	if err != nil {
		t.Fatalf("reading.Get: %v", err)
	}
	if st.State.Locator != `{"progress":0.4235,"chapterHint":4}` || st.State.Progress != 0.4235 || st.State.DeviceName != "Kobo Clara" || st.State.Finished {
		t.Fatalf("reading_state after KOReader PUT = %+v", st.State)
	}

	// Second KOReader pulls exact XPointer and raw device/device_id (100% lossless).
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+epubHash, "alice", koKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("EPUB GET = %d (%s)", w.Code, w.Body.String())
	}
	getResp := testkit.DecodeJSON[map[string]any](t, w)
	if getResp["progress"] != xpointer1 || getResp["percentage"] != 0.4235 || getResp["device"] != "Kobo_clara_hd" || getResp["device_id"] != "kobo-001" {
		t.Fatalf("KOReader->KOReader GET = %+v", getResp)
	}

	// Quark writes a newer exact BookLocator via /api/v1/reading.
	f.clockUnix.Add(60)
	quarkSave := testkit.DoBearer(f.engine, http.MethodPut, "/api/v1/reading", f.aliceToken, map[string]any{
		"relPath":    "shared/Dune.epub",
		"locator":    `{"chapter":6,"block":18,"offset":42}`,
		"progress":   0.6120,
		"deviceName": "Dana's iPhone",
	})
	if quarkSave.Code != http.StatusOK {
		t.Fatalf("PUT /api/v1/reading = %d (%s)", quarkSave.Code, quarkSave.Body.String())
	}
	afterQuark, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})

	// KOReader pulls Quark's place: progress is "" (triggers GotoPercent), percentage is 0.612, device is Dana's iPhone, device_id is "quark".
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+epubHash, "alice", koKey, nil, "127.0.0.1:1")
	getResp = testkit.DecodeJSON[map[string]any](t, w)
	if getResp["progress"] != "" || getResp["percentage"] != 0.612 || getResp["device"] != "Dana's iPhone" || getResp["device_id"] != "quark" {
		t.Fatalf("Quark->KOReader GET = %+v", getResp)
	}

	// Close-echo guard: KOReader closes without turning pages and pushes 0.6115 (within 0.5%).
	f.clockUnix.Add(120)
	echoXPointer := "/body/DocFragment[7]/body/p[1]/text().0"
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   epubHash,
		"progress":   echoXPointer,
		"percentage": 0.6115,
		"device":     "Kobo_clara_hd",
		"device_id":  "kobo-001",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("close-echo PUT = %d", w.Code)
	}
	// Exact Quark BookLocator, progress, deviceName, and updatedAt must be preserved!
	afterEcho, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})
	if afterEcho.State.Locator != afterQuark.State.Locator ||
		afterEcho.State.Progress != afterQuark.State.Progress ||
		afterEcho.State.DeviceName != "Dana's iPhone" ||
		afterEcho.State.UpdatedAt != afterQuark.State.UpdatedAt {
		t.Fatalf("close-echo corrupted reading_state: got %+v, want %+v", afterEcho.State, afterQuark.State)
	}
	// Meanwhile, a second KOReader device gets the stored XPointer from koreader_sync_state.
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+epubHash, "alice", koKey, nil, "127.0.0.1:1")
	getResp = testkit.DecodeJSON[map[string]any](t, w)
	if getResp["progress"] != echoXPointer {
		t.Fatalf("second KOReader after close-echo got progress=%q, want %q", getResp["progress"], echoXPointer)
	}

	// Real page turn (different XPointer) DOES update reading_state.
	f.clockUnix.Add(60)
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   epubHash,
		"progress":   "/body/DocFragment[7]/body/p[15]/text().0",
		"percentage": 0.6145,
		"device":     "Kobo_clara_hd",
		"device_id":  "kobo-001",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("real page turn PUT = %d", w.Code)
	}
	afterTurn, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})
	if afterTurn.State.Progress != 0.6145 || afterTurn.State.DeviceName != "Kobo Clara" {
		t.Fatalf("after real turn reading_state = %+v", afterTurn.State)
	}

	// Pushing percentage = 1.0 marks finished = true, and it stays sticky on earlier jumps.
	f.clockUnix.Add(60)
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   epubHash,
		"progress":   "/body/DocFragment[12]/body/p[99]",
		"percentage": 1.0,
		"device":     "Kobo_clara_hd",
		"device_id":  "kobo-001",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("finish PUT = %d", w.Code)
	}
	afterFinish, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})
	if !afterFinish.State.Finished {
		t.Fatalf("expected finished=true after 1.0 push, got %+v", afterFinish.State)
	}
	f.clockUnix.Add(60)
	_ = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   epubHash,
		"progress":   "/body/DocFragment[2]/body/p[1]",
		"percentage": 0.15,
		"device":     "Kobo_clara_hd",
		"device_id":  "kobo-001",
	}, "127.0.0.1:1")
	afterRevisit, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Dune.epub",
	})
	if !afterRevisit.State.Finished || afterRevisit.State.Progress != 0.15 {
		t.Fatalf("expected sticky finished=true on revisit, got %+v", afterRevisit.State)
	}

	// 2. PDF: exact 1-based page conversion in both directions.
	pdfHash := f.putAndIndexBook(t, "shared/Manual.pdf", []byte("%PDF-1.4\n%%EOF\n"))
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   pdfHash,
		"progress":   "42",
		"percentage": 0.42,
		"device":     "KindlePaperwhite4",
		"device_id":  "pw-1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("PDF PUT = %d", w.Code)
	}
	pdfState, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Manual.pdf",
	})
	if pdfState.State.Locator != `{"page":42,"y":0}` {
		t.Fatalf("PDF locator = %q, want page 42", pdfState.State.Locator)
	}
	// Quark moves PDF to page 55 with vertical offset y=0.4.
	if _, err := reading.Save(ctx, reading.SaveParams{
		Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/Manual.pdf",
		Locator: `{"page":55,"y":0.4}`, Progress: 0.55, DeviceName: "Quark Web",
	}); err != nil {
		t.Fatal(err)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+pdfHash, "alice", koKey, nil, "127.0.0.1:1")
	getResp = testkit.DecodeJSON[map[string]any](t, w)
	if getResp["progress"] != "55" || getResp["percentage"] != 0.55 || getResp["device_id"] != "quark" {
		t.Fatalf("PDF GET after Quark save = %+v", getResp)
	}

	// 3. Comic (CBZ): exact 1-based KOReader <-> 0-based Quark page conversion.
	cbzHash := f.putAndIndexBook(t, "shared/Issue1.cbz", buildMinimalCBZ(t, 20))
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   cbzHash,
		"progress":   "12",
		"percentage": 0.6,
		"device":     "Boox_Leaf",
		"device_id":  "boox-1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("CBZ PUT = %d", w.Code)
	}
	cbzState, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, DeviceSerial: "", RelPath: "shared/Issue1.cbz",
	})
	if cbzState.State.Locator != `{"page":11}` {
		t.Fatalf("CBZ locator = %q, want {\"page\":11}", cbzState.State.Locator)
	}
	if _, err := reading.Save(ctx, reading.SaveParams{
		Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/Issue1.cbz",
		Locator: `{"page":14}`, Progress: 0.75, DeviceName: "iPad",
	}); err != nil {
		t.Fatal(err)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+cbzHash, "alice", koKey, nil, "127.0.0.1:1")
	getResp = testkit.DecodeJSON[map[string]any](t, w)
	if getResp["progress"] != "15" || getResp["percentage"] != 0.75 {
		t.Fatalf("CBZ GET after Quark save = %+v", getResp)
	}
}

func TestKosyncDuplicatesFilenameFallbackAndUnmatchedPromotion(t *testing.T) {
	f := newKosyncFixture(t)
	ctx := context.Background()
	koKey := md5Hex(f.aliceKOPass)

	// 1. Duplicate binary copies: prefers the copy that already has reading_state.
	dupBytes := buildMinimalEPUB(t, "Duplicate Book", "Identical bytes in two folders.")
	dupHash := f.putAndIndexBook(t, "shared/copyA.epub", dupBytes)
	_ = f.putAndIndexBook(t, "private/copyB.epub", dupBytes)
	// Give copyB an existing reading_state.
	if _, err := reading.Save(ctx, reading.SaveParams{
		Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "private/copyB.epub",
		Locator: `{"chapter":1,"block":0,"offset":0}`, Progress: 0.1, DeviceName: "Phone",
	}); err != nil {
		t.Fatal(err)
	}
	w := f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   dupHash,
		"progress":   "/body/DocFragment[3]/p[1]",
		"percentage": 0.35,
		"device":     "Kobo",
		"device_id":  "k1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("dup PUT = %d", w.Code)
	}
	stA, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/copyA.epub"})
	stB, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "private/copyB.epub"})
	if stA.State.UpdatedAt != "" || stB.State.Progress != 0.35 {
		t.Fatalf("duplicate copy selection wrong: copyA=%+v copyB=%+v", stA.State, stB.State)
	}

	// 2. Filename MD5 fallback works for unique filename.
	_ = f.putAndIndexBook(t, "shared/UniqueNovel.epub", buildMinimalEPUB(t, "Unique Novel", "Unique text."))
	uniqueNameHash := books.FilenameMD5("UniqueNovel.epub")
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   uniqueNameHash,
		"progress":   "/body/DocFragment[2]/p[5]",
		"percentage": 0.25,
		"device":     "Kobo",
		"device_id":  "k1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("filename PUT = %d", w.Code)
	}
	stUnique, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/UniqueNovel.epub"})
	if stUnique.State.Progress != 0.25 {
		t.Fatalf("filename fallback did not update reading_state: %+v", stUnique.State)
	}

	// 3. Filename MD5 ambiguity guard: two distinct books both named "common.epub"
	//    must NOT corrupt either book's reading_state.
	_ = f.putAndIndexBook(t, "shared/a/common.epub", buildMinimalEPUB(t, "Common A", "Book A content."))
	_ = f.putAndIndexBook(t, "shared/b/common.epub", buildMinimalEPUB(t, "Common B", "Book B content."))
	commonNameHash := books.FilenameMD5("common.epub")
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   commonNameHash,
		"progress":   "/body/DocFragment[4]/p[1]",
		"percentage": 0.4,
		"device":     "Kobo",
		"device_id":  "k1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("ambiguous filename PUT = %d", w.Code)
	}
	stCommonA, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/a/common.epub"})
	stCommonB, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/b/common.epub"})
	if stCommonA.State.UpdatedAt != "" || stCommonB.State.UpdatedAt != "" {
		t.Fatalf("ambiguous filename mutated reading_state: A=%+v B=%+v", stCommonA.State, stCommonB.State)
	}

	// 4. Unmatched sideloaded book syncs across KOReader devices and promotes to
	//    reading_state once uploaded/indexed into Quark.
	laterBytes := buildMinimalEPUB(t, "Sideloaded First", "Added to Quark later.")
	laterHash, err := books.PartialMD5(bytes.NewReader(laterBytes))
	if err != nil {
		t.Fatal(err)
	}
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   laterHash,
		"progress":   "/body/DocFragment[3]/p[7]",
		"percentage": 0.31,
		"device":     "Kobo",
		"device_id":  "k1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("unmatched PUT = %d", w.Code)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+laterHash, "alice", koKey, nil, "127.0.0.1:1")
	unmatchedGet := testkit.DecodeJSON[map[string]any](t, w)
	if unmatchedGet["progress"] != "/body/DocFragment[3]/p[7]" || unmatchedGet["percentage"] != 0.31 {
		t.Fatalf("unmatched GET = %+v", unmatchedGet)
	}
	// Now upload & index the book into Quark, then pull again: promotes into reading_state!
	f.putAndIndexBook(t, "shared/SideloadedFirst.epub", laterBytes)
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+laterHash, "alice", koKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("post-index GET = %d", w.Code)
	}
	promoted, _ := reading.Get(ctx, reading.GetParams{Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "shared/SideloadedFirst.epub"})
	if promoted.State.Progress != 0.31 || promoted.State.Locator != `{"progress":0.31,"chapterHint":2}` {
		t.Fatalf("expected unmatched progress promoted to reading_state, got %+v", promoted.State)
	}

	// 5. Moving a book moves its koreader_sync_state alongside reading_state,
	//    and deleting a book drops both.
	if err := reading.MovePath(ctx, f.database.Queries, "", "shared/SideloadedFirst.epub", "", "shared/MovedBook.epub"); err != nil {
		t.Fatalf("reading.MovePath: %v", err)
	}
	if _, err := books.MovePath(ctx, f.database.Db, "", "shared/SideloadedFirst.epub", "shared/MovedBook.epub"); err != nil {
		t.Fatalf("books.MovePath: %v", err)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+laterHash, "alice", koKey, nil, "127.0.0.1:1")
	movedGet := testkit.DecodeJSON[map[string]any](t, w)
	if movedGet["progress"] != "/body/DocFragment[3]/p[7]" {
		t.Fatalf("moved book lost XPointer in koreader_sync_state: %+v", movedGet)
	}
	if err := reading.DeleteUnder(ctx, f.database.Queries, "", "shared/MovedBook.epub"); err != nil {
		t.Fatalf("reading.DeleteUnder: %v", err)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+laterHash, "alice", koKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "{}" {
		t.Fatalf("deleted book still returned progress: %d %q", w.Code, w.Body.String())
	}

	// 6. Unmatched fallback table is LRU-capped at 500 rows per user.
	baseTime := time.Unix(1766530000, 0).UTC()
	for i := range 503 {
		doc := fmt.Sprintf("unmatched_doc_%04d", i)
		if _, err := f.database.Queries.UpsertKOReaderUnmatchedProgress(ctx, db.UpsertKOReaderUnmatchedProgressParams{
			UserID:     f.alice.ID,
			Document:   doc,
			Progress:   "1",
			Percentage: 0.1,
			Device:     "Kobo",
			DeviceID:   "k1",
			Now:        baseTime.Add(time.Duration(i) * time.Second),
		}); err != nil {
			t.Fatalf("seed unmatched %d: %v", i, err)
		}
	}
	f.clockUnix.Store(baseTime.Add(600 * time.Second).Unix())
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", koKey, map[string]any{
		"document":   "unmatched_doc_newest",
		"progress":   "2",
		"percentage": 0.2,
		"device":     "Kobo",
		"device_id":  "k1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("newest unmatched PUT = %d", w.Code)
	}
	// The oldest entries (0000..0003) were evicted past 500; newest survives.
	wOld := f.doKosync(http.MethodGet, "/kosync/syncs/progress/unmatched_doc_0000", "alice", koKey, nil, "127.0.0.1:1")
	if wOld.Code != http.StatusOK || strings.TrimSpace(wOld.Body.String()) != "{}" {
		t.Fatalf("oldest unmatched entry was not evicted: %d %q", wOld.Code, wOld.Body.String())
	}
	wNew := f.doKosync(http.MethodGet, "/kosync/syncs/progress/unmatched_doc_newest", "alice", koKey, nil, "127.0.0.1:1")
	newGot := testkit.DecodeJSON[map[string]any](t, wNew)
	if newGot["progress"] != "2" {
		t.Fatalf("newest unmatched entry missing: %+v", newGot)
	}
}

func TestKosyncPerAccountIsolation(t *testing.T) {
	f := newKosyncFixture(t)
	ctx := context.Background()
	aliceKey := md5Hex(f.aliceKOPass)
	bobKey := md5Hex(f.bobKOPass)

	// 1. Shared book: Alice and Bob keep completely separate reading progress.
	sharedHash := f.putAndIndexBook(t, "shared/SharedNovel.epub", buildMinimalEPUB(t, "Shared Novel", "Both can read this."))
	w := f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", aliceKey, map[string]any{
		"document":   sharedHash,
		"progress":   "/body/DocFragment[4]/p[2]",
		"percentage": 0.40,
		"device":     "AliceKobo",
		"device_id":  "a1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("alice PUT shared = %d", w.Code)
	}

	// Bob MUST NOT read Alice's progress on the shared book.
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+sharedHash, "bob", bobKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "{}" {
		t.Fatalf("bob saw alice's shared progress: %d %q", w.Code, w.Body.String())
	}

	// Bob pushes his own progress; Alice's stays at 0.40.
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "bob", bobKey, map[string]any{
		"document":   sharedHash,
		"progress":   "/body/DocFragment[8]/p[9]",
		"percentage": 0.75,
		"device":     "BobKindle",
		"device_id":  "b1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("bob PUT shared = %d", w.Code)
	}
	wAlice := f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+sharedHash, "alice", aliceKey, nil, "127.0.0.1:1")
	wBob := f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+sharedHash, "bob", bobKey, nil, "127.0.0.1:1")
	aliceGot := testkit.DecodeJSON[map[string]any](t, wAlice)
	bobGot := testkit.DecodeJSON[map[string]any](t, wBob)
	if aliceGot["percentage"] != 0.4 || aliceGot["device"] != "AliceKobo" {
		t.Fatalf("alice progress corrupted: %+v", aliceGot)
	}
	if bobGot["percentage"] != 0.75 || bobGot["device"] != "BobKindle" {
		t.Fatalf("bob progress wrong: %+v", bobGot)
	}

	// 2. Private book belonging only to Alice: Bob cannot read Alice's progress
	//    and pushing the same hash from Bob never touches Alice's reading_state.
	privateHash := f.putAndIndexBook(t, "alice-private/SecretDiary.epub", buildMinimalEPUB(t, "Secret Diary", "Private to Alice."))
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", aliceKey, map[string]any{
		"document":   privateHash,
		"progress":   "/body/DocFragment[2]/p[3]",
		"percentage": 0.22,
		"device":     "AliceKobo",
		"device_id":  "a1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("alice PUT private = %d", w.Code)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+privateHash, "bob", bobKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "{}" {
		t.Fatalf("bob saw alice's private book progress: %d %q", w.Code, w.Body.String())
	}
	// If Bob pushes the same hash (sideloaded on Bob's device), it stays in
	// Bob's unmatched table and leaves Alice's reading_state untouched.
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "bob", bobKey, map[string]any{
		"document":   privateHash,
		"progress":   "/body/DocFragment[9]/p[1]",
		"percentage": 0.88,
		"device":     "BobKindle",
		"device_id":  "b1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("bob PUT private hash = %d", w.Code)
	}
	bobPrivateReadingState, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.bob.ID, RelPath: "alice-private/SecretDiary.epub",
	})
	if bobPrivateReadingState.State.UpdatedAt != "" {
		t.Fatalf("bob created reading_state on unreadable private book: %+v", bobPrivateReadingState.State)
	}
	alicePrivateState, _ := reading.Get(ctx, reading.GetParams{
		Queries: f.database.Queries, UserID: f.alice.ID, RelPath: "alice-private/SecretDiary.epub",
	})
	if alicePrivateState.State.Progress != 0.22 {
		t.Fatalf("alice private state changed: %+v", alicePrivateState.State)
	}

	// 3. Unmatched sideloaded document: Bob cannot read Alice's unmatched progress.
	sideloadHash := "0123456789abcdef0123456789abcdef"
	w = f.doKosync(http.MethodPut, "/kosync/syncs/progress", "alice", aliceKey, map[string]any{
		"document":   sideloadHash,
		"progress":   "/body/DocFragment[1]/p[1]",
		"percentage": 0.5,
		"device":     "AliceKobo",
		"device_id":  "a1",
	}, "127.0.0.1:1")
	if w.Code != http.StatusOK {
		t.Fatalf("alice unmatched PUT = %d", w.Code)
	}
	w = f.doKosync(http.MethodGet, "/kosync/syncs/progress/"+sideloadHash, "bob", bobKey, nil, "127.0.0.1:1")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "{}" {
		t.Fatalf("bob saw alice's unmatched progress: %d %q", w.Code, w.Body.String())
	}
}
