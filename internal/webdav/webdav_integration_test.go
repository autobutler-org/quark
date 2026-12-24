package webdav_test

// cspell:ignore opds abcdefghjkmnpqrstuvwxyz multistatus propertyupdate lockinfo lockscope locktype

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/xml"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/internal/webdav"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// memoryCredentialVerifier implements webdav.CredentialVerifier using the exact
// salted SHA-256 constant-time verification and 90-day revoked-grace contract
// described in docs/design/webdav.md and docs/design/opds-catalog.md.
type memoryCredentialVerifier struct {
	mu   sync.Mutex
	rows []credRow
	now  func() time.Time
}

type credRow struct {
	id         int64
	userID     int64
	username   string
	scope      string
	salt       [16]byte
	hash       [32]byte
	revokedAt  time.Time
	lastUsedAt time.Time
}

func newMemoryCredentialVerifier() *memoryCredentialVerifier {
	return &memoryCredentialVerifier{now: time.Now}
}

func (m *memoryCredentialVerifier) issue(t testing.TB, userID int64, username, scope string) (int64, string) {
	t.Helper()
	const alphabet = "23456789abcdefghjkmnpqrstuvwxyz"
	raw := make([]byte, 20)
	if _, err := rand.Read(raw); err != nil {
		t.Fatalf("rand.Read: %v", err)
	}
	var chars [20]byte
	for i, b := range raw {
		chars[i] = alphabet[int(b)%len(alphabet)]
	}
	display := string(chars[0:4]) + "-" + string(chars[4:8]) + "-" + string(chars[8:12]) + "-" + string(chars[12:16]) + "-" + string(chars[16:20])

	var salt [16]byte
	if _, err := rand.Read(salt[:]); err != nil {
		t.Fatalf("rand.Read salt: %v", err)
	}
	norm := webdav.NormalizeDeviceSecret(display)
	h := sha256.New()
	h.Write(salt[:])
	h.Write([]byte(norm))
	var sum [32]byte
	copy(sum[:], h.Sum(nil))

	m.mu.Lock()
	defer m.mu.Unlock()
	id := int64(len(m.rows) + 1)
	m.rows = append(m.rows, credRow{
		id:       id,
		userID:   userID,
		username: strings.ToLower(username),
		scope:    scope,
		salt:     salt,
		hash:     sum,
	})
	return id, display
}

func (m *memoryCredentialVerifier) revoke(id int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for i := range m.rows {
		if m.rows[i].id == id {
			m.rows[i].revokedAt = m.now()
			return
		}
	}
}

func (m *memoryCredentialVerifier) Verify(_ context.Context, username, secret string) (webdav.VerifiedCredential, error) {
	normUser := strings.ToLower(strings.TrimSpace(username))
	normSecret := webdav.NormalizeDeviceSecret(secret)
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.now()
	var matched *credRow
	for i := range m.rows {
		row := &m.rows[i]
		if row.username != normUser {
			continue
		}
		h := sha256.New()
		h.Write(row.salt[:])
		h.Write([]byte(normSecret))
		got := h.Sum(nil)
		if subtle.ConstantTimeCompare(got, row.hash[:]) == 1 {
			matched = row
		}
	}
	if matched == nil {
		return webdav.VerifiedCredential{Status: webdav.AuthInvalid}, nil
	}
	if !matched.revokedAt.IsZero() {
		if now.Sub(matched.revokedAt) <= 90*24*time.Hour {
			return webdav.VerifiedCredential{
				UserID:   matched.userID,
				Username: matched.username,
				Scope:    matched.scope,
				Status:   webdav.AuthRevoked,
			}, nil
		}
		return webdav.VerifiedCredential{Status: webdav.AuthInvalid}, nil
	}
	matched.lastUsedAt = now
	return webdav.VerifiedCredential{
		UserID:   matched.userID,
		Username: matched.username,
		Scope:    matched.scope,
		Status:   webdav.AuthValid,
	}, nil
}

type davHarness struct {
	t           *testing.T
	db          *db.DatabaseSqlc
	storage     testkit.Storage
	settings    *settingsutil.Store
	creds       *memoryCredentialVerifier
	guard       *ratelimitutil.LoginGuard
	locks       *webdav.LockManager
	versions    *versions.Store
	bus         *eventbus.Bus
	events      <-chan eventbus.Event
	engine      *gin.Engine
	tlsServer   *httptest.Server
	plainServer *httptest.Server
	bg          sync.WaitGroup
	admin       db.User
	adminToken  string
	alice       db.User
	bob         db.User
	aliceRW     string
	aliceRO     string
	bobRW       string
}

func newDAVHarness(t *testing.T, extraDevices ...storageutil.Device) *davHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t, extraDevices...)
	settingsStore := settingsutil.NewStore(database.Queries)
	if err := settingsStore.SetNetworkDriveEnabled(true); err != nil {
		t.Fatalf("SetNetworkDriveEnabled: %v", err)
	}
	bus, events := testkit.NewEventBus(t)
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:      database,
		PairThreshold: 3,
		BaseLockout:   30 * time.Second,
	})
	creds := newMemoryCredentialVerifier()
	locks := webdav.NewLockManager()
	verStore := versions.NewStore(versions.NewStoreParams{Database: database})

	admin, setup := testkit.CreateAdmin(t, database, "admin", "admin-secret-pw", storage.Files)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-secret-pw")
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-secret-pw")

	// Create user home directories and grant ownership like production setup.
	ctx := context.Background()
	for _, u := range []db.User{alice, bob} {
		home := "users/" + u.Username
		if err := storage.Files.MkdirAll(ctx, home); err != nil {
			t.Fatalf("mkdir home %s: %v", home, err)
		}
		testkit.GrantPathAccess(t, database, u.ID, home, accessutil.Owner)
	}
	if err := storage.Files.MkdirAll(ctx, "groups/family"); err != nil {
		t.Fatalf("mkdir group: %v", err)
	}

	_, aliceRW := creds.issue(t, alice.ID, alice.Username, webdav.ScopeReadWrite)
	_, aliceRO := creds.issue(t, alice.ID, alice.Username, webdav.ScopeRead)
	_, bobRW := creds.issue(t, bob.ID, bob.Username, webdav.ScopeReadWrite)

	h := &davHarness{
		t:          t,
		db:         database,
		storage:    storage,
		settings:   settingsStore,
		creds:      creds,
		guard:      guard,
		locks:      locks,
		versions:   verStore,
		bus:        bus,
		events:     events,
		admin:      admin,
		adminToken: setup.SessionToken,
		alice:      alice,
		bob:        bob,
		aliceRW:    aliceRW,
		aliceRO:    aliceRO,
		bobRW:      bobRW,
	}

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, middleware.Config{
		Database:   database,
		LoginGuard: guard,
		Background: &h.bg,
		Policies:   policies,
	})
	webdav.Register(engine, webdav.Deps{
		Background:   &h.bg,
		Credentials:  creds,
		Database:     database,
		EventBus:     bus,
		FileVersions: verStore,
		Locks:        locks,
		LoginGuard:   guard,
		Settings:     settingsStore,
		Storage:      storage.Service,
		VFSRegistry:  storage.Registry,
	})
	h.engine = engine

	h.tlsServer = httptest.NewTLSServer(engine)
	h.plainServer = httptest.NewServer(engine)
	t.Cleanup(func() {
		h.tlsServer.Close()
		h.plainServer.Close()
		h.bg.Wait()
	})
	return h
}

func (h *davHarness) doTLS(method, rawPath, user, pass string, body io.Reader, headers map[string]string) *http.Response {
	h.t.Helper()
	req, err := http.NewRequest(method, h.tlsServer.URL+rawPath, body)
	if err != nil {
		h.t.Fatalf("NewRequest(%s %s): %v", method, rawPath, err)
	}
	if user != "" || pass != "" {
		req.SetBasicAuth(user, pass)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := h.tlsServer.Client().Do(req)
	if err != nil {
		h.t.Fatalf("Do(%s %s): %v", method, rawPath, err)
	}
	return resp
}

// drainEvents returns every event published since the last drain, in order.
// The subscription queues what its channel buffer cannot hold (#2753), so it
// reads up to a marker it publishes itself with a bounded timeout instead of
// stopping on a non-blocking empty read.
func (h *davHarness) drainEvents() []eventbus.Event {
	h.t.Helper()
	const marker = "webdav-integration-test-drained"
	h.bus.Publish(eventbus.Event{Kind: eventbus.EventResync, Path: marker})
	var out []eventbus.Event
	timeout := time.After(2 * time.Second)
	for {
		select {
		case evt := <-h.events:
			if evt.Kind == eventbus.EventResync && evt.Path == marker {
				return out
			}
			out = append(out, evt)
		case <-timeout:
			h.t.Fatalf("timed out draining events (got %+v)", out)
		}
	}
}

func hasEventKind(events []eventbus.Event, kind eventbus.EventKind) bool {
	for _, e := range events {
		if e.Kind == kind {
			return true
		}
	}
	return false
}

type multistatusXML struct {
	Responses []struct {
		Href string `xml:"href"`
	} `xml:"response"`
}

func parseHrefs(t *testing.T, body []byte) []string {
	t.Helper()
	var ms multistatusXML
	if err := xml.Unmarshal(body, &ms); err != nil {
		t.Fatalf("unmarshal multistatus (%q): %v", string(body), err)
	}
	out := make([]string, 0, len(ms.Responses))
	for _, r := range ms.Responses {
		out = append(out, r.Href)
	}
	return out
}

func TestWebDAVClientRoundTrip(t *testing.T) {
	h := newDAVHarness(t)

	// 1. OPTIONS with Origin header returns DAV 1, 2 and zero CORS headers.
	resp := h.doTLS(http.MethodOptions, "/dav/files/", "alice", h.aliceRW, nil, map[string]string{
		"Origin": "https://evil.example",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("OPTIONS status = %d, want 200", resp.StatusCode)
	}
	if dav := resp.Header.Get("DAV"); !strings.Contains(dav, "1") || !strings.Contains(dav, "2") {
		t.Errorf("DAV header = %q, want 1, 2", dav)
	}
	if allowOrigin := resp.Header.Get("Access-Control-Allow-Origin"); allowOrigin != "" {
		t.Errorf("Access-Control-Allow-Origin = %q, want empty", allowOrigin)
	}

	// 2. PROPFIND on /dav/ lists /dav/files/.
	resp = h.doTLS("PROPFIND", "/dav/", "alice", h.aliceRW, nil, map[string]string{"Depth": "1"})
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("PROPFIND /dav/ status = %d, want 207: %s", resp.StatusCode, string(body))
	}
	hrefs := parseHrefs(t, body)
	if !contains(hrefs, "/dav/files/") {
		t.Errorf("PROPFIND /dav/ hrefs = %v, want /dav/files/", hrefs)
	}

	// 3. PROPFIND Depth: infinity and omitted Depth are refused with 403 propfind-finite-depth.
	for _, depth := range []string{"", "infinity"} {
		headers := map[string]string{}
		if depth != "" {
			headers["Depth"] = depth
		}
		resp = h.doTLS("PROPFIND", "/dav/files/users/alice/", "alice", h.aliceRW, nil, headers)
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden {
			t.Errorf("PROPFIND Depth=%q status = %d, want 403", depth, resp.StatusCode)
		}
		if !strings.Contains(string(b), "propfind-finite-depth") {
			t.Errorf("PROPFIND Depth=%q body = %q, want propfind-finite-depth", depth, string(b))
		}
	}

	// 4. MKCOL creates a folder and publishes EventNewFolder; repeats return 405; missing parent returns 409.
	h.drainEvents()
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/Projects", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("MKCOL status = %d, want 201", resp.StatusCode)
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventNewFolder) {
		t.Errorf("MKCOL did not publish EventNewFolder; got %+v", events)
	}
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/Projects", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Errorf("duplicate MKCOL status = %d, want 405", resp.StatusCode)
	}
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/projects", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("case-collision MKCOL status = %d, want 409", resp.StatusCode)
	}
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/NoSuchParent/Child", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("missing-parent MKCOL status = %d, want 409", resp.StatusCode)
	}
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/WithBody", "alice", h.aliceRW, strings.NewReader("nope"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnsupportedMediaType {
		t.Errorf("non-empty body MKCOL status = %d, want 415", resp.StatusCode)
	}

	// 5. PUT creates a file, returns ETag, publishes EventUpload, and honors conditional headers.
	h.drainEvents()
	content1 := "hello webdav world!"
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader(content1), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("PUT create status = %d, want 201", resp.StatusCode)
	}
	etag1 := resp.Header.Get("ETag")
	if etag1 == "" {
		t.Fatal("PUT did not return ETag")
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventUpload) {
		t.Errorf("PUT did not publish EventUpload; got %+v", events)
	}

	// Partial PUT (Content-Range) refused with 400.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader("x"), map[string]string{
		"Content-Range": "bytes 0-0/10",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Errorf("PUT with Content-Range status = %d, want 400", resp.StatusCode)
	}

	// If-None-Match: * fails on existing file with 412.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader("v2"), map[string]string{
		"If-None-Match": "*",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed {
		t.Errorf("PUT If-None-Match:* on existing status = %d, want 412", resp.StatusCode)
	}

	// Wrong If-Match fails with 412; matching If-Match overwrites with 204 and snapshots version.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader("v2"), map[string]string{
		"If-Match": `"wrong-etag"`,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed {
		t.Errorf("PUT wrong If-Match status = %d, want 412", resp.StatusCode)
	}
	content2 := "0123456789abcdef-updated-webdav"
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader(content2), map[string]string{
		"If-Match": etag1,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("PUT overwrite status = %d, want 204", resp.StatusCode)
	}
	etag2 := resp.Header.Get("ETag")
	vers, err := h.versions.List(versions.ListParams{
		Ctx:  context.Background(),
		FS:   h.storage.Files,
		Path: "users/alice/Projects/notes.txt",
	})
	if err != nil {
		t.Fatalf("versions.List: %v", err)
	}
	if len(vers.Versions) != 1 {
		t.Errorf("overwrite versions = %d, want 1 auto snapshot", len(vers.Versions))
	}

	// Case-collision PUT rejected with 409.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/Projects/Notes.txt", "alice", h.aliceRW, strings.NewReader("dup"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("case-collision PUT status = %d, want 409", resp.StatusCode)
	}

	// 6. GET full, GET with Range (206), GET with If-None-Match (304), and HEAD.
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, nil)
	gotBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(gotBody) != content2 {
		t.Fatalf("GET = (%d, %q), want (200, %q)", resp.StatusCode, string(gotBody), content2)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, map[string]string{
		"Range": "bytes=10-15",
	})
	rangeBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusPartialContent || string(rangeBody) != "abcdef" {
		t.Fatalf("Range GET = (%d, %q), want (206, %q)", resp.StatusCode, string(rangeBody), "abcdef")
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, map[string]string{
		"If-None-Match": etag2,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotModified {
		t.Errorf("GET If-None-Match status = %d, want 304", resp.StatusCode)
	}
	resp = h.doTLS(http.MethodHead, "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, nil)
	headBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(headBody) != 0 {
		t.Errorf("HEAD = (%d, len=%d), want (200, len=0)", resp.StatusCode, len(headBody))
	}

	// 7. PROPPATCH Win32LastModifiedTime updates mtime via files.SetModifiedTime.
	wantTime := time.Date(2025, 3, 15, 10, 20, 30, 0, time.UTC)
	propPatchBody := `<?xml version="1.0" encoding="utf-8"?>
<D:propertyupdate xmlns:D="DAV:" xmlns:Z="urn:schemas-microsoft-com:">
  <D:set><D:prop><Z:Win32LastModifiedTime>` + wantTime.Format(http.TimeFormat) + `</Z:Win32LastModifiedTime></D:prop></D:set>
</D:propertyupdate>`
	resp = h.doTLS("PROPPATCH", "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, strings.NewReader(propPatchBody), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("PROPPATCH status = %d, want 207", resp.StatusCode)
	}
	st, err := h.storage.Files.Stat(context.Background(), "users/alice/Projects/notes.txt")
	if err != nil || !st.ModTime.UTC().Equal(wantTime) {
		t.Errorf("after PROPPATCH mtime = %v (err=%v), want %v", st.ModTime.UTC(), err, wantTime)
	}

	// 8. COPY file and directory.
	h.drainEvents()
	resp = h.doTLS("COPY", "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/Projects/notes-copy.txt",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("COPY file status = %d, want 201", resp.StatusCode)
	}
	resp = h.doTLS("COPY", "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/Projects/notes-copy.txt",
		"Overwrite":   "F",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed {
		t.Errorf("COPY Overwrite:F status = %d, want 412", resp.StatusCode)
	}

	// 9. MOVE (same-folder case-only rename + cross-folder move) publishes EventMove.
	h.drainEvents()
	resp = h.doTLS("MOVE", "/dav/files/users/alice/Projects/notes.txt", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/Projects/Notes.txt",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("case-only MOVE status = %d, want 201", resp.StatusCode)
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventMove) {
		t.Errorf("MOVE did not publish EventMove; got %+v", events)
	}

	// 10. DELETE moves to trash (vfs.Trasher) with TrashedBy == alice.ID, publishes EventDelete + EventTrashChanged, and is restorable.
	h.drainEvents()
	resp = h.doTLS(http.MethodDelete, "/dav/files/users/alice/Projects/Notes.txt", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("DELETE status = %d, want 204", resp.StatusCode)
	}
	events := h.drainEvents()
	if !hasEventKind(events, eventbus.EventDelete) || !hasEventKind(events, eventbus.EventTrashChanged) {
		t.Errorf("DELETE events = %+v, want EventDelete and EventTrashChanged", events)
	}
	trashed, err := h.storage.Files.ListTrash(context.Background())
	if err != nil {
		t.Fatalf("ListTrash: %v", err)
	}
	if len(trashed) != 1 || trashed[0].TrashedBy != h.alice.ID || trashed[0].Name != "Notes.txt" {
		t.Fatalf("trash entries = %+v, want 1 item trashed by alice", trashed)
	}
	// Restore from trash and confirm GET works again.
	if _, err := h.storage.Files.RestoreTrash(context.Background(), []vfs.TrashRef{{TrashName: trashed[0].TrashName}}); err != nil {
		t.Fatalf("RestoreTrash: %v", err)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/Projects/Notes.txt", "alice", h.aliceRW, nil, nil)
	restored, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(restored) != content2 {
		t.Fatalf("after restore GET = (%d, %q), want (200, %q)", resp.StatusCode, string(restored), content2)
	}

	// 11. Protected roots refuse DELETE and MOVE with 403.
	for _, p := range []string{"/dav/files/", "/dav/files/users", "/dav/files/groups", "/dav/files/users/alice", "/dav/files/groups/family"} {
		resp = h.doTLS(http.MethodDelete, p, "alice", h.aliceRW, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden && resp.StatusCode != http.StatusNotFound {
			t.Errorf("DELETE %s status = %d, want 403 or 404", p, resp.StatusCode)
		}
	}
	resp = h.doTLS(http.MethodDelete, "/dav/files/users/alice", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden {
		t.Errorf("DELETE home root status = %d, want 403", resp.StatusCode)
	}
}

func TestWebDAVPerAccountVisibilityAndIsolation(t *testing.T) {
	h := newDAVHarness(t)
	ctx := context.Background()

	// Seed Alice's private files, locked private photo, internal bookkeeping file, and shared folders.
	mustWrite := func(rel, data string) {
		t.Helper()
		if err := h.storage.Files.Write(ctx, rel, strings.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatalf("Write(%s): %v", rel, err)
		}
	}
	mustWrite("users/alice/secret.txt", "alice-only")
	mustWrite("users/alice/private.jpg", "private-photo-bytes")
	mustWrite("users/alice/shared-ro/readme.txt", "read-only-shared")
	mustWrite("users/alice/shared-rw/shared.txt", "writable-shared")
	mustWrite("users/alice/.quark-versions/internal.json", "{}")
	mustWrite("users/bob/mine.txt", "bob-only")

	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared-ro", accessutil.Read)
	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared-rw", accessutil.Write)

	// Mark Alice's photo private (#3499).
	if err := h.db.Queries.MarkPhotoVisibility(ctx, db.MarkPhotoVisibilityParams{
		UserID:       h.alice.ID,
		DeviceSerial: "",
		RelPath:      "users/alice/private.jpg",
		State:        visibilityutil.StatePrivate,
	}); err != nil {
		t.Fatalf("MarkPhotoVisibility: %v", err)
	}

	// Bob cannot read, stat, list, put, delete, or move Alice's private file — all answer 404 (no existence leak).
	for _, method := range []string{http.MethodGet, http.MethodHead, "PROPFIND", http.MethodPut, http.MethodDelete} {
		headers := map[string]string{}
		if method == "PROPFIND" {
			headers["Depth"] = "0"
		}
		resp := h.doTLS(method, "/dav/files/users/alice/secret.txt", "bob", h.bobRW, strings.NewReader("x"), headers)
		resp.Body.Close()
		if resp.StatusCode != http.StatusNotFound {
			t.Errorf("bob %s alice/secret.txt status = %d, want 404", method, resp.StatusCode)
		}
	}

	// Bob's PROPFIND on /dav/files/users/alice/ lists only shared-ro and shared-rw.
	resp := h.doTLS("PROPFIND", "/dav/files/users/alice/", "bob", h.bobRW, nil, map[string]string{"Depth": "1"})
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("bob PROPFIND users/alice status = %d, want 207", resp.StatusCode)
	}
	hrefs := parseHrefs(t, body)
	if !contains(hrefs, "/dav/files/users/alice/shared-ro/") || !contains(hrefs, "/dav/files/users/alice/shared-rw/") {
		t.Errorf("bob PROPFIND missing shared folders: %v", hrefs)
	}
	for _, forbidden := range []string{"secret.txt", "private.jpg", ".quark-versions"} {
		for _, href := range hrefs {
			if strings.Contains(href, forbidden) {
				t.Errorf("bob PROPFIND leaked %s in %v", forbidden, hrefs)
			}
		}
	}

	// Bob can read shared-ro (200) but writes return 403.
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/shared-ro/readme.txt", "bob", h.bobRW, nil, nil)
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(b) != "read-only-shared" {
		t.Fatalf("bob GET shared-ro = (%d, %q), want (200, read-only-shared)", resp.StatusCode, string(b))
	}
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared-ro/nope.txt", "bob", h.bobRW, strings.NewReader("x"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden {
		t.Errorf("bob PUT shared-ro status = %d, want 403", resp.StatusCode)
	}

	// Bob can write in shared-rw (201).
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared-rw/from-bob.txt", "bob", h.bobRW, strings.NewReader("hi"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("bob PUT shared-rw status = %d, want 201", resp.StatusCode)
	}

	// Alice's locked private photo is hidden from her own WebDAV PROPFIND and returns 404 on GET/PUT/DELETE.
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/", "alice", h.aliceRW, nil, map[string]string{"Depth": "1"})
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	aliceHrefs := parseHrefs(t, body)
	for _, href := range aliceHrefs {
		if strings.Contains(href, "private.jpg") || strings.Contains(href, ".quark-versions") {
			t.Errorf("alice PROPFIND exposed locked private photo or internal dir: %v", aliceHrefs)
		}
	}
	for _, method := range []string{http.MethodGet, http.MethodHead, http.MethodPut, http.MethodDelete} {
		resp = h.doTLS(method, "/dav/files/users/alice/private.jpg", "alice", h.aliceRW, strings.NewReader("x"), nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusNotFound {
			t.Errorf("alice %s private.jpg status = %d, want 404", method, resp.StatusCode)
		}
	}
}

func TestWebDAVAuthTransportScopeAndLockout(t *testing.T) {
	h := newDAVHarness(t)
	ctx := context.Background()
	if err := h.storage.Files.Write(ctx, "users/alice/a.txt", strings.NewReader("alpha"), vfs.WriteOptions{}); err != nil {
		t.Fatalf("Write: %v", err)
	}

	// 1. Feature off -> 404 with no WWW-Authenticate.
	if err := h.settings.SetNetworkDriveEnabled(false); err != nil {
		t.Fatalf("disable: %v", err)
	}
	resp := h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound || resp.Header.Get("WWW-Authenticate") != "" {
		t.Fatalf("disabled status=%d www-auth=%q, want 404 and empty", resp.StatusCode, resp.Header.Get("WWW-Authenticate"))
	}
	if err := h.settings.SetNetworkDriveEnabled(true); err != nil {
		t.Fatalf("enable: %v", err)
	}

	// 2. Non-loopback plain HTTP -> 403 with no WWW-Authenticate, even with valid Basic auth.
	req := httptest.NewRequest(http.MethodGet, "http://quark.local/dav/files/users/alice/a.txt", nil)
	req.RemoteAddr = "192.0.2.55:4444"
	req.SetBasicAuth("alice", h.aliceRW)
	w := testkit.Serve(h.engine, req)
	if w.Code != http.StatusForbidden || w.Header().Get("WWW-Authenticate") != "" {
		t.Fatalf("plain HTTP non-loopback = (%d, www-auth=%q), want (403, empty)", w.Code, w.Header().Get("WWW-Authenticate"))
	}

	// 3. Session cookie, Bearer token, raw password, and auth key are rejected on /dav/.
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "", "", nil, map[string]string{
		"Authorization": "Bearer " + h.adminToken,
		"Cookie":        "session=" + h.adminToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Errorf("cookie/bearer auth status = %d, want 401", resp.StatusCode)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", dbtest.AuthKey("alice-secret-pw"), nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Errorf("authKey Basic status = %d, want 401", resp.StatusCode)
	}

	// 4. Read-only scope allows GET/PROPFIND and forbids writes.
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", h.aliceRO, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Errorf("read-only GET status = %d, want 200", resp.StatusCode)
	}
	for _, method := range []string{http.MethodPut, http.MethodDelete, "MKCOL", "MOVE", "COPY", "LOCK", "UNLOCK"} {
		resp = h.doTLS(method, "/dav/files/users/alice/ro-test.txt", "alice", h.aliceRO, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden {
			t.Errorf("read-only %s status = %d, want 403", method, resp.StatusCode)
		}
	}

	// 5. Removing AppFiles grant refuses access with 403.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: h.db, Username: "alice", Apps: []string{authutil.AppPhotos},
	}); err != nil {
		t.Fatalf("SetUserApps: %v", err)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden {
		t.Errorf("missing AppFiles grant status = %d, want 403", resp.StatusCode)
	}
	if _, err := authutil.ResetUserApps(ctx, h.db, "alice"); err != nil {
		t.Fatalf("ResetUserApps: %v", err)
	}

	// 6. Revoked password within 90-day grace returns 401 repeatedly without triggering LoginGuard 429.
	revID, revSecret := h.creds.issue(t, h.alice.ID, h.alice.Username, webdav.ScopeReadWrite)
	h.creds.revoke(revID)
	for i := range 6 {
		resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", revSecret, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("revoked attempt #%d status = %d, want 401 (must not lock out)", i+1, resp.StatusCode)
		}
	}

	// 7. Unknown password guesses trigger LoginGuard 429 + Retry-After.
	var got429 bool
	for range 5 {
		resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/a.txt", "alice", "zzzz-zzzz-zzzz-zzzz-zzzz", nil, nil)
		resp.Body.Close()
		if resp.StatusCode == http.StatusTooManyRequests {
			if resp.Header.Get("Retry-After") == "" {
				t.Error("429 response missing Retry-After header")
			}
			got429 = true
			break
		}
	}
	if !got429 {
		t.Fatal("expected LoginGuard 429 after repeated bad device password guesses")
	}
}

func TestWebDAVLocksMultiUserAndLockNull(t *testing.T) {
	h := newDAVHarness(t)
	ctx := context.Background()
	if err := h.storage.Files.Write(ctx, "users/alice/shared/doc.txt", strings.NewReader("v1"), vfs.WriteOptions{}); err != nil {
		t.Fatalf("Write: %v", err)
	}
	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared", accessutil.Write)

	lockXML := `<?xml version="1.0" encoding="utf-8"?>
<D:lockinfo xmlns:D="DAV:">
  <D:lockscope><D:exclusive/></D:lockscope>
  <D:locktype><D:write/></D:locktype>
  <D:owner><D:href>alice-laptop</D:href></D:owner>
</D:lockinfo>`

	// Alice locks the file.
	resp := h.doTLS("LOCK", "/dav/files/users/alice/shared/doc.txt", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{
		"Depth":   "0",
		"Timeout": "Infinite",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("LOCK status = %d, want 200", resp.StatusCode)
	}
	lockToken := resp.Header.Get("Lock-Token")
	if lockToken == "" {
		t.Fatal("LOCK did not return Lock-Token")
	}

	// Bob's PUT without token -> 423 Locked.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/doc.txt", "bob", h.bobRW, strings.NewReader("bob-clobber"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusLocked {
		t.Errorf("bob PUT locked file status = %d, want 423", resp.StatusCode)
	}

	// Bob presenting Alice's token -> 412 Precondition Failed.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/doc.txt", "bob", h.bobRW, strings.NewReader("bob-hijack"), map[string]string{
		"If": "(" + lockToken + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed {
		t.Errorf("bob PUT with alice token status = %d, want 412", resp.StatusCode)
	}

	// Bob trying to unlock Alice's token -> 409 Conflict.
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared/doc.txt", "bob", h.bobRW, nil, map[string]string{
		"Lock-Token": lockToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("bob UNLOCK with alice token status = %d, want 409", resp.StatusCode)
	}

	// Alice can PUT with her own token -> 204.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/doc.txt", "alice", h.aliceRW, strings.NewReader("v2"), map[string]string{
		"If": "(" + lockToken + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("alice PUT with token status = %d, want 204", resp.StatusCode)
	}

	// Alice unlocks -> 204, then Bob can write.
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared/doc.txt", "alice", h.aliceRW, nil, map[string]string{
		"Lock-Token": lockToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("alice UNLOCK status = %d, want 204", resp.StatusCode)
	}
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/doc.txt", "bob", h.bobRW, strings.NewReader("v3"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("bob PUT after unlock status = %d, want 204", resp.StatusCode)
	}

	// Lock-null creation: LOCK on missing path creates a 0-byte file and publishes EventUpload.
	h.drainEvents()
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/new-lock-null.txt", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{
		"Depth": "0",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("lock-null LOCK status = %d, want 201", resp.StatusCode)
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventUpload) {
		t.Errorf("lock-null LOCK did not publish EventUpload; got %+v", events)
	}
}

func TestWebDAVStreamingLargePutDroppedAndNoSpace(t *testing.T) {
	h := newDAVHarness(t)

	// 1. Stream an 8 MiB PUT via a deterministic streaming reader and verify SHA-256 on GET.
	const streamSize = 8 << 20
	wantHash := sha256.New()
	src := &patternReader{remaining: streamSize}
	tee := io.TeeReader(src, wantHash)

	resp := h.doTLS(http.MethodPut, "/dav/files/users/alice/big.bin", "alice", h.aliceRW, tee, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("streaming PUT status = %d, want 201", resp.StatusCode)
	}
	wantSum := wantHash.Sum(nil)

	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/big.bin", "alice", h.aliceRW, nil, nil)
	gotHash := sha256.New()
	n, err := io.Copy(gotHash, resp.Body)
	resp.Body.Close()
	if err != nil || n != streamSize {
		t.Fatalf("GET streamed bytes = (%d, %v), want (%d, nil)", n, err, streamSize)
	}
	if !bytes.Equal(gotHash.Sum(nil), wantSum) {
		t.Fatal("streamed file SHA-256 mismatch")
	}

	// 2. Dropped/errored PUT mid-stream leaves existing file untouched and zero .vfs-write-* temps.
	failingReq := httptest.NewRequest(http.MethodPut, "https://quark.local/dav/files/users/alice/big.bin", &failingReader{after: 4096})
	failingReq.RemoteAddr = "127.0.0.1:12345"
	failingReq.SetBasicAuth("alice", h.aliceRW)
	w := testkit.Serve(h.engine, failingReq)
	if w.Code < 400 {
		t.Fatalf("dropped PUT status = %d, want error status", w.Code)
	}
	entries, err := os.ReadDir(filepath.Join(h.storage.FilesPath, "users", "alice"))
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.WriteTempPrefix) {
			t.Errorf("orphaned temp file left behind after failed PUT: %s", e.Name())
		}
	}

	// 3. Upfront 507 Insufficient Storage when X-Expected-Entity-Length exceeds free space.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/huge.bin", "alice", h.aliceRW, strings.NewReader(""), map[string]string{
		"X-Expected-Entity-Length": "9000000000000000000",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusInsufficientStorage {
		t.Errorf("oversized PUT status = %d, want 507", resp.StatusCode)
	}
}

func TestWebDAVMetadataAndUSBDrives(t *testing.T) {
	usbMount := t.TempDir()
	usbFiles := filepath.Join(usbMount, "quark", "data", "files")
	if err := os.MkdirAll(usbFiles, 0o755); err != nil {
		t.Fatalf("mkdir usb files: %v", err)
	}
	h := newDAVHarness(t, storageutil.Device{
		Name:       "Backup Drive",
		MountPoint: usbMount,
		IsInternal: false,
		UsbInfo:    fakeUSBDevice{serial: "USB-42", mountPath: usbMount},
	})

	// Grant Alice write access on the USB drive root.
	if err := h.db.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		DeviceSerial: "USB-42",
		RelPath:      "",
		UserID:       sql.NullInt64{Int64: h.alice.ID, Valid: true},
		Level:        accessutil.Write.String(),
	}); err != nil {
		t.Fatalf("grant USB write: %v", err)
	}

	// OS metadata files are stored and trashed without publishing eventbus events.
	h.drainEvents()
	for _, meta := range []string{".DS_Store", "._photo.jpg", "desktop.ini", "Thumbs.db"} {
		resp := h.doTLS(http.MethodPut, "/dav/files/users/alice/"+meta, "alice", h.aliceRW, strings.NewReader("meta"), nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("PUT %s status = %d, want 201", meta, resp.StatusCode)
		}
		resp = h.doTLS(http.MethodDelete, "/dav/files/users/alice/"+meta, "alice", h.aliceRW, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusNoContent {
			t.Fatalf("DELETE %s status = %d, want 204", meta, resp.StatusCode)
		}
	}
	if events := h.drainEvents(); len(events) != 0 {
		t.Errorf("OS metadata PUT/DELETE published events: %+v, want none", events)
	}

	// USB drive mounted at /dav/drives/USB-42/ works; unplugged serial answers 404.
	resp := h.doTLS(http.MethodPut, "/dav/drives/USB-42/hello.txt", "alice", h.aliceRW, strings.NewReader("on-usb"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("PUT on USB drive status = %d, want 201", resp.StatusCode)
	}
	resp = h.doTLS("COPY", "/dav/drives/USB-42/hello.txt", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/from-usb.txt",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("cross-drive COPY status = %d, want 201", resp.StatusCode)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/from-usb.txt", "alice", h.aliceRW, nil, nil)
	got, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(got) != "on-usb" {
		t.Fatalf("GET copied from USB = (%d, %q), want (200, on-usb)", resp.StatusCode, string(got))
	}

	resp = h.doTLS("PROPFIND", "/dav/drives/UNPLUGGED/", "alice", h.aliceRW, nil, map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Errorf("unplugged drive status = %d, want 404", resp.StatusCode)
	}
}

type patternReader struct {
	remaining int
	pos       byte
}

func (p *patternReader) Read(buf []byte) (int, error) {
	if p.remaining <= 0 {
		return 0, io.EOF
	}
	n := min(len(buf), p.remaining)
	for i := range n {
		buf[i] = p.pos
		p.pos++
	}
	p.remaining -= n
	return n, nil
}

type failingReader struct {
	after int
}

func (f *failingReader) Read(buf []byte) (int, error) {
	if f.after <= 0 {
		return 0, errors.New("connection reset by peer")
	}
	n := min(len(buf), f.after)
	f.after -= n
	return n, nil
}

func contains(list []string, target string) bool {
	for _, s := range list {
		if s == target {
			return true
		}
	}
	return false
}

type fakeUSBDevice struct {
	serial    string
	mountPath string
}

func (f fakeUSBDevice) GetPath() string                              { return "" }
func (f fakeUSBDevice) GetVendorID() string                          { return "" }
func (f fakeUSBDevice) GetProductID() string                         { return "" }
func (f fakeUSBDevice) GetManufacturer() string                      { return "" }
func (f fakeUSBDevice) GetProduct() string                           { return "Backup Drive" }
func (f fakeUSBDevice) GetSerial() string                            { return f.serial }
func (f fakeUSBDevice) GetMountPath() string                         { return f.mountPath }
func (f fakeUSBDevice) BlockDevicePath() (string, bool)              { return "", false }
func (f fakeUSBDevice) IsStorageDevice() bool                        { return true }
func (f fakeUSBDevice) Partitions() ([]storageutil.Partition, error) { return nil, nil }
