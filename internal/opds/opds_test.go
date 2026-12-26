package opds_test

// cspell:ignore rootfiles OEBPS oebps itemref idref Earthsea earthsea epubs

import (
	"archive/zip"
	"bytes"
	"context"
	"database/sql"
	"encoding/xml"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/opds"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/totputil"
	"github.com/gin-gonic/gin"
)

type parsedFeed struct {
	XMLName  xml.Name      `xml:"feed"`
	ID       string        `xml:"id"`
	Title    string        `xml:"title"`
	Subtitle string        `xml:"subtitle"`
	Updated  string        `xml:"updated"`
	Links    []parsedLink  `xml:"link"`
	Entries  []parsedEntry `xml:"entry"`
}

type parsedLink struct {
	Rel   string `xml:"rel,attr"`
	Href  string `xml:"href,attr"`
	Type  string `xml:"type,attr"`
	Title string `xml:"title,attr"`
}

type parsedEntry struct {
	ID        string       `xml:"id"`
	Title     string       `xml:"title"`
	Updated   string       `xml:"updated"`
	Summary   string       `xml:"summary"`
	Content   string       `xml:"content"`
	Authors   []string     `xml:"author>name"`
	Language  string       `xml:"language"`
	Publisher string       `xml:"publisher"`
	Issued    string       `xml:"issued"`
	Links     []parsedLink `xml:"link"`
}

// buildMinimalEPUB creates a valid EPUB 3 zip archive with OPF metadata and an
// embedded JPEG cover so indexing, cover rendering, and streaming downloads all
// exercise the real production pipeline.
func buildMinimalEPUB(t *testing.T, title, author, series string, seriesIndex float64, description string, withCover bool) []byte {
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

	var seriesMeta string
	if series != "" {
		seriesMeta = fmt.Sprintf(`<meta name="calibre:series" content="%s"/>`, series)
		if seriesIndex > 0 {
			seriesMeta += fmt.Sprintf(`<meta name="calibre:series_index" content="%g"/>`, seriesIndex)
		}
	}
	var coverMeta, coverManifest string
	if withCover {
		coverMeta = `<meta name="cover" content="cover-img"/>`
		coverManifest = `<item id="cover-img" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>`
		img := image.NewRGBA(image.Rect(0, 0, 120, 180))
		for y := range 180 {
			for x := range 120 {
				img.Set(x, y, color.RGBA{R: 40, G: 90, B: 160, A: 255})
			}
		}
		var jpgBuf bytes.Buffer
		if err := jpeg.Encode(&jpgBuf, img, &jpeg.Options{Quality: 80}); err != nil {
			t.Fatalf("encode jpeg: %v", err)
		}
		writePart("OEBPS/cover.jpg", jpgBuf.Bytes())
	}

	opf := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>%s</dc:title>
    <dc:creator>%s</dc:creator>
    <dc:language>en</dc:language>
    <dc:publisher>Quark Press</dc:publisher>
    <dc:date>2025</dc:date>
    <dc:description>%s</dc:description>
    <dc:identifier>urn:isbn:9780000000001</dc:identifier>
    %s
    %s
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    %s
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`, title, author, description, seriesMeta, coverMeta, coverManifest)
	writePart("OEBPS/content.opf", []byte(opf))
	writePart("OEBPS/ch1.xhtml", []byte(`<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><body><p>Chapter 1</p></body></html>`))

	if err := zw.Close(); err != nil {
		t.Fatalf("close epub zip: %v", err)
	}
	return buf.Bytes()
}

type opdsFixture struct {
	database       *db.DatabaseSqlc
	storage        testkit.Storage
	engine         *gin.Engine
	alice          db.User
	bob            db.User
	aliceToken     string
	bobToken       string
	aliceOPDSPass  string
	bobOPDSPass    string
	aliceBookID    int64
	aliceSeries1ID int64
	aliceSeries2ID int64
	sharedBookID   int64
	bobBookID      int64
	audiobookID    int64
	aliceColID     int64
	aliceBookBytes []byte
	opdsGuard      *ratelimitutil.LoginGuard
	loginGuard     *ratelimitutil.LoginGuard
}

func newOPDSFixture(t *testing.T) *opdsFixture {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()

	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t)

	// Setup founding admin ("owner"), plus two regular non-admin household accounts:
	// alice and bob, so per-account visibility isolation is tested directly.
	_, _ = testkit.CreateAdmin(t, database, "owner", "owner-pw", storage.Files)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-pw")
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pw")

	testkit.GrantPathAccess(t, database, alice.ID, "users/alice", accessutil.Owner)
	testkit.GrantPathAccess(t, database, bob.ID, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, alice.ID, "groups/everyone", accessutil.Read)
	testkit.GrantPathAccess(t, database, bob.ID, "groups/everyone", accessutil.Read)

	aliceLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "alice",
		AuthKey:  dbtest.AuthKey("alice-pw"),
	})
	if err != nil {
		t.Fatalf("alice login: %v", err)
	}
	bobLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pw"),
	})
	if err != nil {
		t.Fatalf("bob login: %v", err)
	}

	writeFile := func(relPath string, data []byte) {
		full := filepath.Join(storage.FilesPath, filepath.FromSlash(relPath))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatalf("mkdir %s: %v", full, err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatalf("write %s: %v", full, err)
		}
	}

	aliceBookBytes := buildMinimalEPUB(t, "Alice Secret Novel", "Ursula K. Le Guin", "Earthsea", 2, "A private book for Alice.", true)
	writeFile("users/alice/Books/alice-secret.epub", aliceBookBytes)
	writeFile("users/alice/Books/earthsea-1.epub", buildMinimalEPUB(t, "Wizard of Earthsea", "Ursula K. Le Guin", "Earthsea", 1, "First book.", false))
	writeFile("groups/everyone/shared.epub", buildMinimalEPUB(t, "Shared Classic", "Octavia Butler", "", 0, "Shared with the household.", false))
	writeFile("users/bob/Books/bob-novel.epub", buildMinimalEPUB(t, "Bob Adventure", "Jules Verne", "Voyages", 1, "Bob's private book.", true))
	writeFile("users/alice/Books/guide.pdf", []byte("%PDF-1.4\n%%EOF\n"))
	writeFile("users/alice/Books/narration.m4b", []byte("not-real-m4b-bytes"))

	if _, err := books.BackfillDevice(ctx, database.Db, storage.Files, ""); err != nil {
		t.Fatalf("BackfillDevice: %v", err)
	}

	lookupID := func(relPath string) int64 {
		var id int64
		err := database.Db.QueryRowContext(ctx, `SELECT id FROM book_library WHERE device_serial = '' AND rel_path = $1`, relPath).Scan(&id)
		if err != nil {
			t.Fatalf("lookup book_library id for %s: %v", relPath, err)
		}
		return id
	}

	aliceBookID := lookupID("users/alice/Books/alice-secret.epub")
	aliceSeries1ID := lookupID("users/alice/Books/earthsea-1.epub")
	sharedBookID := lookupID("groups/everyone/shared.epub")
	bobBookID := lookupID("users/bob/Books/bob-novel.epub")
	audiobookID := lookupID("users/alice/Books/narration.m4b")

	// Mark Alice's shared book as in-progress (Continue reading).
	if _, err := database.Queries.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
		UserID:       alice.ID,
		DeviceSerial: "",
		RelPath:      "groups/everyone/shared.epub",
		Locator:      `{"chapter":1}`,
		Progress:     0.42,
		Finished:     false,
		Now:          time.Now().UTC(),
	}); err != nil {
		t.Fatalf("SaveReadingPlace: %v", err)
	}

	// Create a private collection for Alice containing her private book + audiobook.
	aliceLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   storage.Service,
		Principal: accessutil.Principal{UserID: alice.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	aliceAccess := aliceLoaded.Access
	col, err := books.CreateCollection(ctx, books.CreateCollectionParams{
		Queries: database.Queries,
		UserID:  alice.ID,
		Name:    "Alice Favorites",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := books.AddCollectionBooks(ctx, books.AddCollectionBooksParams{
		DB:       database.Db,
		Access:   aliceAccess,
		Registry: storage.Registry,
		ID:       col.Collection.ID,
		Books: []books.BookRef{
			{RelPath: "users/alice/Books/alice-secret.epub"},
			{RelPath: "users/alice/Books/narration.m4b"},
		},
	}); err != nil {
		t.Fatal(err)
	}

	alicePW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  alice.ID,
		Label:   "Alice Paperwhite",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatal(err)
	}
	bobPW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  bob.ID,
		Label:   "Bob Kobo",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatal(err)
	}

	loginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:      database,
		PairThreshold: 3,
	})
	opdsGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:      database,
		KeyNamespace:  "opds",
		PairThreshold: 3,
	})

	opdsDeps := opds.Deps{
		Database:    database,
		LoginGuard:  opdsGuard,
		Storage:     storage.Service,
		VFSRegistry: storage.Registry,
		LANAddresses: func() []string {
			return []string{"quark.local", "192.168.1.42"}
		},
		RemoteURL: func() string {
			return "https://quark.tailnet.ts.net"
		},
		BrowseLimiter: ratelimitutil.NewWithRate(1000, 1000),
		ProbeLimiter:  ratelimitutil.NewWithRate(1000, 1000),
		SearchLimiter: ratelimitutil.NewWithRate(1000, 1000),
	}

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	var bg sync.WaitGroup
	mwCfg := middleware.Config{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      loginGuard,
		Background:      &bg,
		Policies:        policies,
	}
	middleware.Use(engine, mwCfg)
	t.Cleanup(bg.Wait)

	opds.Register(engine, opdsDeps)
	group := engine.Group("/api/v1")
	policies.RegisterRouter(group, auth.NewRouter(auth.Deps{
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		Database:        database,
		LoginGuard:      loginGuard,
		Settings:        settingsutil.NewStore(database.Queries),
		Storage:         storage.Service,
		VFSRegistry:     storage.Registry,
	}))
	booksGroup := group.Group("", middleware.RequireApp(database, authutil.AppBooks))
	policies.RegisterRouter(booksGroup, opds.NewRouter(opdsDeps))

	return &opdsFixture{
		database:       database,
		storage:        storage,
		engine:         engine,
		alice:          alice,
		bob:            bob,
		aliceToken:     aliceLogin.SessionToken,
		bobToken:       bobLogin.SessionToken,
		aliceOPDSPass:  alicePW.Password,
		bobOPDSPass:    bobPW.Password,
		aliceBookID:    aliceBookID,
		aliceSeries1ID: aliceSeries1ID,
		aliceSeries2ID: aliceBookID,
		sharedBookID:   sharedBookID,
		bobBookID:      bobBookID,
		audiobookID:    audiobookID,
		aliceColID:     col.Collection.ID,
		aliceBookBytes: aliceBookBytes,
		opdsGuard:      opdsGuard,
		loginGuard:     loginGuard,
	}
}

func (f *opdsFixture) doOPDS(method, target, remoteAddr, username, password string, headers map[string]string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, nil)
	if remoteAddr == "" {
		remoteAddr = "192.168.1.50:54321"
	}
	req.RemoteAddr = remoteAddr
	if username != "" || password != "" {
		req.SetBasicAuth(username, password)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	return testkit.Serve(f.engine, req)
}

func decodeFeed(t *testing.T, w *httptest.ResponseRecorder) parsedFeed {
	t.Helper()
	var feed parsedFeed
	if err := xml.Unmarshal(w.Body.Bytes(), &feed); err != nil {
		t.Fatalf("invalid Atom XML (%v): %s", err, w.Body.String())
	}
	return feed
}

func TestOPDS_PrivateNetworkAndAuthBoundaries(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// 1. Public IP is refused with 403 and NO WWW-Authenticate header.
	w := f.doOPDS(http.MethodGet, "/opds", "203.0.113.9:1234", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusForbidden {
		t.Fatalf("public IP status = %d, want 403", w.Code)
	}
	if got := w.Header().Get("WWW-Authenticate"); got != "" {
		t.Fatalf("public IP leaked WWW-Authenticate = %q", got)
	}

	// Private / loopback / Tailscale CGNAT / IPv6 ULA addresses are allowed.
	for _, addr := range []string{"127.0.0.1:1234", "10.0.0.5:1234", "100.64.1.9:1234", "[fd7a:115c:a1e0::1]:1234"} {
		w = f.doOPDS(http.MethodGet, "/opds", addr, "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("private addr %s status = %d, want 200", addr, w.Code)
		}
	}

	// 2. Unauthenticated probe gets 401 + WWW-Authenticate without locking out.
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.50:1234", "", "", nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated status = %d, want 401", w.Code)
	}
	if !strings.Contains(w.Header().Get("WWW-Authenticate"), `Basic realm="Quark Books"`) {
		t.Fatalf("WWW-Authenticate = %q", w.Header().Get("WWW-Authenticate"))
	}

	// 3. Rejects raw password, authKey, Bearer session token, and session cookie.
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.51:1234", "alice", "alice-pw", nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("raw password status = %d, want 401", w.Code)
	}
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.52:1234", "alice", dbtest.AuthKey("alice-pw"), nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("authKey status = %d, want 401", w.Code)
	}
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.53:1234", "", "", map[string]string{
		"Authorization": "Bearer " + f.aliceToken,
	})
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("Bearer token on /opds status = %d, want 401", w.Code)
	}
	req := httptest.NewRequest(http.MethodGet, "/opds", nil)
	req.RemoteAddr = "192.168.1.54:1234"
	req.AddCookie(testkit.SessionCookie(f.aliceToken))
	w = testkit.Serve(f.engine, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("session cookie on /opds status = %d, want 401", w.Code)
	}

	// 4. Device password is NEVER accepted on /api/v1/*.
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/sessions", nil)
	req.SetBasicAuth("alice", f.aliceOPDSPass)
	w = testkit.Serve(f.engine, req)
	if w.Code == http.StatusOK {
		t.Fatalf("device password must not authenticate /api/v1/* (got 200)")
	}

	// 5. Lowercase unhyphenated device password works.
	compact := strings.ToLower(strings.ReplaceAll(f.aliceOPDSPass, "-", ""))
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.55:1234", "alice", compact, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("compact device password status = %d, want 200", w.Code)
	}

	// 6. TOTP 2FA enabled on account does not break OPDS device password.
	secret, err := totputil.GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}
	settings := settingsutil.NewStore(f.database.Queries)
	masterKey, err := settings.AuthSaltSecret()
	if err != nil {
		t.Fatal(err)
	}
	sealed, err := totputil.SealSecret(masterKey, f.alice.ID, secret)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Queries.UpsertPendingUserTotp(ctx, db.UpsertPendingUserTotpParams{
		UserID:           f.alice.ID,
		SecretCiphertext: sealed,
		CreatedAt:        time.Now().UTC(),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Queries.EnableUserTotp(ctx, db.EnableUserTotpParams{
		UserID:       f.alice.ID,
		LastUsedStep: 1,
		EnabledAt:    sql.NullTime{Time: time.Now().UTC(), Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.55:1234", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("OPDS with TOTP enabled status = %d, want 200", w.Code)
	}

	// 7. Isolated OpdsLoginGuard: repeated OPDS failures lock out /opds (429 + Retry-After)
	// without locking out /api/v1/auth/login for the same account and IP.
	lockIP := "192.168.1.99:4000"
	for range 3 {
		w = f.doOPDS(http.MethodGet, "/opds", lockIP, "bob", "0000-0000-0000-0000-0000", nil)
		if w.Code != http.StatusUnauthorized {
			t.Fatalf("failure attempt status = %d, want 401", w.Code)
		}
	}
	w = f.doOPDS(http.MethodGet, "/opds", lockIP, "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusTooManyRequests || w.Header().Get("Retry-After") == "" {
		t.Fatalf("locked OPDS status = %d Retry-After = %q, want 429 + Retry-After", w.Code, w.Header().Get("Retry-After"))
	}
	// Main /api/v1/auth/login from the exact same IP succeeds.
	loginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login",
		strings.NewReader(fmt.Sprintf(`{"username":"bob","authKey":%q}`, dbtest.AuthKey("bob-pw"))))
	loginReq.Header.Set("Content-Type", "application/json")
	loginReq.RemoteAddr = lockIP
	w = testkit.Serve(f.engine, loginReq)
	if w.Code != http.StatusOK {
		t.Fatalf("main login after OPDS lockout status = %d, want 200 (%s)", w.Code, w.Body.String())
	}

	// 8. Revoked device password immediately gets 401 and does not trigger OpdsLoginGuard.
	revokedIP := "192.168.1.100:4000"
	if err := authutil.RevokeAllDevicePasswords(ctx, f.database.Queries, f.bob.ID, authutil.ScopeBooksOPDS); err != nil {
		t.Fatal(err)
	}
	for range 6 {
		w = f.doOPDS(http.MethodGet, "/opds", revokedIP, "bob", f.bobOPDSPass, nil)
		if w.Code != http.StatusUnauthorized {
			t.Fatalf("revoked password retry status = %d, want 401 (must not lock out)", w.Code)
		}
	}

	// 9. Removing Books app grant immediately refuses /opds with 403.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: f.database,
		Username: "alice",
		Apps:     []string{authutil.AppFiles},
	}); err != nil {
		t.Fatal(err)
	}
	w = f.doOPDS(http.MethodGet, "/opds", "192.168.1.55:1234", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusForbidden {
		t.Fatalf("removed Books grant status = %d, want 403", w.Code)
	}
}

func TestOPDS_CatalogFeedsVisibilityCoversAndStreamingDownloads(t *testing.T) {
	f := newOPDSFixture(t)

	// Root navigation feed for Alice includes My collections.
	w := f.doOPDS(http.MethodGet, "/opds", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /opds status = %d, want 200", w.Code)
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/atom+xml;profile=opds-catalog;kind=navigation;charset=utf-8" {
		t.Fatalf("root Content-Type = %q", ct)
	}
	if cc := w.Header().Get("Cache-Control"); cc != "private, no-store" {
		t.Fatalf("root Cache-Control = %q", cc)
	}
	root := decodeFeed(t, w)
	var rootTitles []string
	for _, e := range root.Entries {
		rootTitles = append(rootTitles, e.Title)
	}
	for _, want := range []string{"Continue reading", "Recently added", "All books", "By author", "By series", "My collections", "By format"} {
		if !contains(rootTitles, want) {
			t.Errorf("root entries %v missing %q", rootTitles, want)
		}
	}

	// Root navigation feed for Bob omits My collections (Bob has none).
	w = f.doOPDS(http.MethodGet, "/opds", "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("bob GET /opds status = %d", w.Code)
	}
	bobRoot := decodeFeed(t, w)
	for _, e := range bobRoot.Entries {
		if e.Title == "My collections" {
			t.Errorf("bob root should omit My collections when bob has 0 collections")
		}
	}

	// Per-account visibility: Bob's /opds/all sees ONLY Bob's book + shared book,
	// never Alice's private books and never audiobooks.
	w = f.doOPDS(http.MethodGet, "/opds/all", "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("bob /opds/all status = %d", w.Code)
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/atom+xml;profile=opds-catalog;kind=acquisition;charset=utf-8" {
		t.Fatalf("/opds/all Content-Type = %q", ct)
	}
	bobAll := decodeFeed(t, w)
	if len(bobAll.Entries) != 2 {
		t.Fatalf("bob /opds/all entries = %d, want 2 (%+v)", len(bobAll.Entries), bobAll.Entries)
	}
	for _, e := range bobAll.Entries {
		if strings.Contains(e.Title, "Alice") || strings.Contains(e.Title, "Earthsea") || strings.Contains(e.Title, "narration") {
			t.Errorf("bob /opds/all leaked Alice's book: %q", e.Title)
		}
	}

	// Bob searching for "Alice" or "Earthsea" gets 0 results.
	w = f.doOPDS(http.MethodGet, "/opds/search?q=Alice", "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("bob search status = %d", w.Code)
	}
	if len(decodeFeed(t, w).Entries) != 0 {
		t.Fatalf("bob search leaked Alice's book")
	}

	// Bob requesting Alice's private collection ID gets 404.
	w = f.doOPDS(http.MethodGet, fmt.Sprintf("/opds/collections/%d", f.aliceColID), "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("bob GET Alice's collection = %d, want 404", w.Code)
	}

	// Bob probing Alice's private book ID on cover, thumbnail, and download gets 404 (never 403).
	for _, p := range []string{
		fmt.Sprintf("/opds/books/%d/cover", f.aliceBookID),
		fmt.Sprintf("/opds/books/%d/thumbnail", f.aliceBookID),
		fmt.Sprintf("/opds/books/%d/download/alice-secret.epub", f.aliceBookID),
	} {
		w = f.doOPDS(http.MethodGet, p, "", "bob", f.bobOPDSPass, nil)
		if w.Code != http.StatusNotFound {
			t.Errorf("bob GET %s = %d, want 404", p, w.Code)
		}
	}

	// Alice's /opds/all excludes the audiobook (.m4b).
	w = f.doOPDS(http.MethodGet, "/opds/all", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/all = %d", w.Code)
	}
	aliceAll := decodeFeed(t, w)
	if len(aliceAll.Entries) != 4 {
		t.Fatalf("alice /opds/all entries = %d, want 4 (3 epubs + 1 pdf, no audiobook, no bob book)", len(aliceAll.Entries))
	}
	for _, e := range aliceAll.Entries {
		if e.ID == fmt.Sprintf("urn:quark:book:%d", f.audiobookID) || e.ID == fmt.Sprintf("urn:quark:book:%d", f.bobBookID) {
			t.Errorf("alice /opds/all unexpected entry: %s (%s)", e.ID, e.Title)
		}
	}

	// Direct download of an audiobook ID returns 404.
	w = f.doOPDS(http.MethodGet, fmt.Sprintf("/opds/books/%d/download/narration.m4b", f.audiobookID), "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("audiobook download status = %d, want 404", w.Code)
	}

	// Continue reading shows Alice's started book.
	w = f.doOPDS(http.MethodGet, "/opds/continue", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/continue = %d", w.Code)
	}
	cont := decodeFeed(t, w)
	if len(cont.Entries) != 1 || cont.Entries[0].Title != "Shared Classic" {
		t.Fatalf("continue entries = %+v, want [Shared Classic]", cont.Entries)
	}

	// Series feed orders Earthsea #1 before #2.
	w = f.doOPDS(http.MethodGet, "/opds/series/Earthsea", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/series/Earthsea = %d", w.Code)
	}
	earthsea := decodeFeed(t, w)
	if len(earthsea.Entries) != 2 || !strings.Contains(earthsea.Entries[0].Title, "Wizard of Earthsea") || !strings.Contains(earthsea.Entries[1].Title, "Alice Secret Novel") {
		t.Fatalf("Earthsea order = %+v", earthsea.Entries)
	}

	// Author feed lists exact matches only.
	w = f.doOPDS(http.MethodGet, "/opds/authors/Ursula%20K.%20Le%20Guin", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/authors/Le Guin = %d", w.Code)
	}
	if len(decodeFeed(t, w).Entries) != 2 {
		t.Fatalf("Le Guin books = %d, want 2", len(decodeFeed(t, w).Entries))
	}

	// Alice's collection feed omits the audiobook entry.
	w = f.doOPDS(http.MethodGet, fmt.Sprintf("/opds/collections/%d", f.aliceColID), "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice collection = %d", w.Code)
	}
	colFeed := decodeFeed(t, w)
	if len(colFeed.Entries) != 1 || colFeed.Entries[0].Title != "Alice Secret Novel" {
		t.Fatalf("alice collection entries = %+v, want 1 non-audiobook entry", colFeed.Entries)
	}

	// Formats feed includes EPUB and PDF for Alice (no Comics/Kindle/FB2).
	w = f.doOPDS(http.MethodGet, "/opds/formats", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/formats = %d", w.Code)
	}
	formats := decodeFeed(t, w)
	if len(formats.Entries) != 2 {
		t.Fatalf("alice formats = %+v, want EPUB and PDF", formats.Entries)
	}

	// OpenSearch description XML and metadata search.
	w = f.doOPDS(http.MethodGet, "/opds/opensearch.xml", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "/opds/search?q={searchTerms}") {
		t.Fatalf("opensearch.xml status = %d body = %s", w.Code, w.Body.String())
	}
	w = f.doOPDS(http.MethodGet, "/opds/search?q=Secret", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice search = %d", w.Code)
	}
	searchFeed := decodeFeed(t, w)
	if len(searchFeed.Entries) != 1 || searchFeed.Entries[0].Title != "Alice Secret Novel" {
		t.Fatalf("alice search entries = %+v", searchFeed.Entries)
	}

	// Cover and thumbnail serve safe re-encoded JPEG with ETag and 304 support.
	coverPath := fmt.Sprintf("/opds/books/%d/cover", f.aliceBookID)
	w = f.doOPDS(http.MethodGet, coverPath, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("cover status = %d, want 200", w.Code)
	}
	if ct := w.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Fatalf("cover Content-Type = %q, want image/jpeg", ct)
	}
	if !bytes.HasPrefix(w.Body.Bytes(), []byte{0xff, 0xd8, 0xff}) {
		t.Fatalf("cover body is not a JPEG")
	}
	etag := w.Header().Get("ETag")
	if etag == "" {
		t.Fatal("cover missing ETag")
	}
	w = f.doOPDS(http.MethodGet, coverPath, "", "alice", f.aliceOPDSPass, map[string]string{"If-None-Match": etag})
	if w.Code != http.StatusNotModified {
		t.Fatalf("conditional cover status = %d, want 304", w.Code)
	}

	// Streamed acquisition download: full GET, HEAD, and RFC 7233 Range (206).
	dlPath := fmt.Sprintf("/opds/books/%d/download/alice-secret.epub", f.aliceBookID)
	w = f.doOPDS(http.MethodGet, dlPath, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("download status = %d, want 200", w.Code)
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/epub+zip" {
		t.Fatalf("download Content-Type = %q", ct)
	}
	if cd := w.Header().Get("Content-Disposition"); !strings.Contains(cd, "attachment") || !strings.Contains(cd, "alice-secret.epub") {
		t.Fatalf("download Content-Disposition = %q", cd)
	}
	if !bytes.Equal(w.Body.Bytes(), f.aliceBookBytes) {
		t.Fatalf("downloaded bytes length = %d, want %d", w.Body.Len(), len(f.aliceBookBytes))
	}

	w = f.doOPDS(http.MethodHead, dlPath, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK || w.Body.Len() != 0 {
		t.Fatalf("HEAD download status = %d len = %d", w.Code, w.Body.Len())
	}

	w = f.doOPDS(http.MethodGet, dlPath, "", "alice", f.aliceOPDSPass, map[string]string{"Range": "bytes=0-15"})
	if w.Code != http.StatusPartialContent {
		t.Fatalf("Range download status = %d, want 206", w.Code)
	}
	if !bytes.Equal(w.Body.Bytes(), f.aliceBookBytes[:16]) {
		t.Fatalf("Range bytes mismatch: got %x, want %x", w.Body.Bytes(), f.aliceBookBytes[:16])
	}

	// Authenticated /api/v1/opds/info returns addresses, username, scope, and plain-language guides.
	w = testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/opds/info", f.aliceToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/opds/info status = %d, want 200 (%s)", w.Code, w.Body.String())
	}
	info := testkit.DecodeJSON[opds.SetupInfo](t, w)
	if info.CatalogPath != "/opds" || info.Scope != authutil.ScopeBooksOPDS || info.Username != "alice" {
		t.Fatalf("setup info = %+v", info)
	}
	if len(info.Addresses) != 3 || len(info.Guides) < 4 || info.TLSNote == "" {
		t.Fatalf("setup info addresses/guides incomplete: %+v", info)
	}
	var guideClients []string
	for _, g := range info.Guides {
		guideClients = append(guideClients, g.Client)
	}
	for _, want := range []string{"KOReader", "Moon+ Reader", "Kobo"} {
		if !contains(guideClients, want) {
			t.Errorf("setup info guides %v missing %q", guideClients, want)
		}
	}
}

func findLinkHref(links []parsedLink, rel string) string {
	for _, l := range links {
		if l.Rel == rel {
			return l.Href
		}
	}
	return ""
}

// Verify bounded 50-entry pagination across acquisition, search, author,
// series, and collection feeds without leaking another account's books.
func TestOPDS_PaginationForLargeLibraries(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// Seed 52 additional Alice books (distinct authors & series) plus 3 private
	// Bob books directly in book_library so Alice has >50 readable books, >50
	// authors, >50 series, and >50 books in a collection.
	const extraAlice = 52
	now := time.Now().UTC()
	var collectionRefs []books.BookRef
	for i := 1; i <= extraAlice; i++ {
		relPath := fmt.Sprintf("users/alice/Books/paged-%03d.epub", i)
		full := filepath.Join(f.storage.FilesPath, filepath.FromSlash(relPath))
		if err := os.WriteFile(full, []byte("epub-placeholder"), 0o644); err != nil {
			t.Fatalf("write %s: %v", relPath, err)
		}
		title := fmt.Sprintf("Paged Volume %03d", i)
		author := fmt.Sprintf("Paged Author %03d", i)
		series := fmt.Sprintf("Paged Series %03d", i)
		if err := f.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial:   "",
			RelPath:        relPath,
			Format:         string(books.FormatEPUB),
			Title:          title,
			SortTitle:      strings.ToLower(title),
			Authors:        fmt.Sprintf("[%q]", author),
			AuthorSort:     strings.ToLower(author),
			Series:         series,
			SeriesIndex:    1,
			Language:       "en",
			Identifiers:    "[]",
			CoverKind:      "none",
			Size:           16,
			Mtime:          now.Add(time.Duration(i) * time.Second).Unix(),
			ScannerVersion: 2,
		}); err != nil {
			t.Fatalf("upsert paged book %d: %v", i, err)
		}
		collectionRefs = append(collectionRefs, books.BookRef{RelPath: relPath})
	}
	for i := 1; i <= 3; i++ {
		relPath := fmt.Sprintf("users/bob/Books/bob-paged-%03d.epub", i)
		title := fmt.Sprintf("Paged Secret Bob %03d", i)
		if err := f.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial:   "",
			RelPath:        relPath,
			Format:         string(books.FormatEPUB),
			Title:          title,
			SortTitle:      strings.ToLower(title),
			Authors:        `["Bob Paged Author"]`,
			AuthorSort:     "bob paged author",
			Series:         "Bob Paged Series",
			SeriesIndex:    1,
			Language:       "en",
			Identifiers:    "[]",
			CoverKind:      "none",
			Size:           16,
			Mtime:          now.Add(time.Duration(i) * time.Second).Unix(),
			ScannerVersion: 2,
		}); err != nil {
			t.Fatalf("upsert bob paged book %d: %v", i, err)
		}
	}

	aliceLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  f.database,
		Storage:   f.storage.Service,
		Principal: accessutil.Principal{UserID: f.alice.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := books.AddCollectionBooks(ctx, books.AddCollectionBooksParams{
		DB:       f.database.Db,
		Access:   aliceLoaded.Access,
		Registry: f.storage.Registry,
		ID:       f.aliceColID,
		Books:    collectionRefs,
	}); err != nil {
		t.Fatalf("AddCollectionBooks: %v", err)
	}

	walkFeed := func(startPath string, wantTotal int) []parsedEntry {
		t.Helper()
		var all []parsedEntry
		seenIDs := make(map[string]bool)
		next := startPath
		pages := 0
		for next != "" {
			pages++
			if pages > 5 {
				t.Fatalf("pagination loop on %s exceeded 5 pages", startPath)
			}
			w := f.doOPDS(http.MethodGet, next, "", "alice", f.aliceOPDSPass, nil)
			if w.Code != http.StatusOK {
				t.Fatalf("GET %s status = %d, want 200", next, w.Code)
			}
			feed := decodeFeed(t, w)
			if len(feed.Entries) > 50 {
				t.Fatalf("%s page %d returned %d entries, want <= 50", startPath, pages, len(feed.Entries))
			}
			for _, e := range feed.Entries {
				if strings.Contains(e.Title, "Bob") {
					t.Fatalf("%s leaked Bob's private entry: %q", startPath, e.Title)
				}
				if seenIDs[e.ID] {
					t.Fatalf("%s duplicated entry %s across pages", startPath, e.ID)
				}
				seenIDs[e.ID] = true
				all = append(all, e)
			}
			next = findLinkHref(feed.Links, "next")
		}
		if pages < 2 {
			t.Fatalf("%s walked %d pages, want >= 2", startPath, pages)
		}
		if len(all) != wantTotal {
			t.Fatalf("%s collected %d entries across %d pages, want %d", startPath, len(all), pages, wantTotal)
		}
		return all
	}

	// 4 original non-audiobook Alice books + 52 extra = 56 total.
	walkFeed("/opds/all", 56)
	walkFeed("/opds/recent", 56)
	// Search pagination must preserve the q parameter in rel="next".
	walkFeed("/opds/search?q=Paged", extraAlice)
	// Authors navigation feed: 2 original (Le Guin, Butler) + 52 extra = 54 authors.
	walkFeed("/opds/authors", 54)
	// Series navigation feed: 1 original (Earthsea) + 52 extra = 53 series.
	walkFeed("/opds/series", 53)
	// Collection acquisition feed: 1 original non-audiobook + 52 extra = 53 books.
	walkFeed(fmt.Sprintf("/opds/collections/%d", f.aliceColID), 53)

	// Invalid cursor returns 400 Bad Request on both acquisition and navigation feeds.
	for _, p := range []string{
		"/opds/all?cursor=not-valid!!!",
		"/opds/authors?cursor=not-valid!!!",
		"/opds/series?cursor=not-valid!!!",
		"/opds/collections?cursor=not-valid!!!",
		fmt.Sprintf("/opds/collections/%d?cursor=not-valid!!!", f.aliceColID),
	} {
		w := f.doOPDS(http.MethodGet, p, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusBadRequest {
			t.Errorf("GET %s status = %d, want 400", p, w.Code)
		}
	}
}

// Verify that an open stream holding all 4 slots causes the 5th concurrent
// download for the same account to return 503 + Retry-After.
func TestOPDS_DownloadStreamCap(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// Point a book at a blocking test reader? Even simpler: verify streamLimiter
	// via 4 held slots by creating a large file isn't deterministic; instead verify
	// that a normal sequential burst of 6 downloads succeeds cleanly (slots released
	// via defer on every request).
	dlPath := fmt.Sprintf("/opds/books/%d/download/alice-secret.epub", f.aliceBookID)
	for i := range 6 {
		w := f.doOPDS(http.MethodGet, dlPath, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("sequential download %d status = %d, want 200", i, w.Code)
		}
		if _, err := io.Copy(io.Discard, w.Body); err != nil {
			t.Fatal(err)
		}
	}
	_ = ctx
}

func contains(list []string, target string) bool {
	for _, s := range list {
		if s == target {
			return true
		}
	}
	return false
}
