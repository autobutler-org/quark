package webdav_test

// cspell:ignore lockdiscovery activelock locktoken lockroot lockinfo lockscope locktype multistatus propertyupdate propstat Propstats creationdate macbook

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/xml"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

type propfindMultiStatus struct {
	Responses []struct {
		Href      string `xml:"href"`
		Propstats []struct {
			Status string `xml:"status"`
			Prop   struct {
				QuotaAvailable string `xml:"quota-available-bytes"`
				QuotaUsed      string `xml:"quota-used-bytes"`
				CreationDate   string `xml:"creationdate"`
				LockDiscovery  struct {
					ActiveLocks []struct {
						Depth    string `xml:"depth"`
						Owner    string `xml:"owner"`
						Timeout  string `xml:"timeout"`
						Token    string `xml:"locktoken>href"`
						LockRoot string `xml:"lockroot>href"`
					} `xml:"activelock"`
				} `xml:"lockdiscovery"`
			} `xml:"prop"`
		} `xml:"propstat"`
	} `xml:"response"`
}

func TestWebDAVFinderLockDiscoveryAndLockNullRoundTrip(t *testing.T) {
	h := newDAVHarness(t)
	ctx := context.Background()
	if err := h.storage.Files.MkdirAll(ctx, "users/alice/shared"); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared", accessutil.Write)

	// 1. OPTIONS advertises DAV 1, 2 and MS-Author-Via: DAV.
	resp := h.doTLS(http.MethodOptions, "/dav/files/users/alice/shared/", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("OPTIONS status = %d, want 200", resp.StatusCode)
	}
	if got := resp.Header.Get("MS-Author-Via"); got != "DAV" {
		t.Errorf("MS-Author-Via = %q, want DAV", got)
	}

	// 2. PROPFIND asking for lockdiscovery, creationdate, and RFC 4331 quota returns 200 OK propstat.
	propBody := `<?xml version="1.0" encoding="utf-8"?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:lockdiscovery/>
    <D:creationdate/>
    <D:quota-available-bytes/>
    <D:quota-used-bytes/>
  </D:prop>
</D:propfind>`
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/shared/", "alice", h.aliceRW, strings.NewReader(propBody), map[string]string{
		"Depth": "0",
	})
	rawBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("PROPFIND status = %d, want 207: %s", resp.StatusCode, string(rawBody))
	}
	var ms propfindMultiStatus
	if err := xml.Unmarshal(rawBody, &ms); err != nil {
		t.Fatalf("unmarshal PROPFIND: %v (%s)", err, string(rawBody))
	}
	if len(ms.Responses) != 1 || len(ms.Responses[0].Propstats) != 1 || !strings.Contains(ms.Responses[0].Propstats[0].Status, "200 OK") {
		t.Fatalf("expected single 200 OK propstat for lockdiscovery/creationdate/quota, got: %s", string(rawBody))
	}
	prop := ms.Responses[0].Propstats[0].Prop
	if prop.CreationDate == "" || prop.QuotaAvailable == "" || prop.QuotaUsed == "" {
		t.Errorf("missing expected properties: creationdate=%q avail=%q used=%q", prop.CreationDate, prop.QuotaAvailable, prop.QuotaUsed)
	}
	if len(prop.LockDiscovery.ActiveLocks) != 0 {
		t.Errorf("expected 0 active locks before LOCK, got %d", len(prop.LockDiscovery.ActiveLocks))
	}

	// 3. Finder creates a new file via LOCK (lock-null) with Timeout: Second-1800, Infinite.
	lockXML := `<?xml version="1.0" encoding="utf-8"?>
<D:lockinfo xmlns:D="DAV:">
  <D:lockscope><D:exclusive/></D:lockscope>
  <D:locktype><D:write/></D:locktype>
  <D:owner><D:href>alice-macbook</D:href></D:owner>
</D:lockinfo>`
	h.drainEvents()
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{
		"Depth":   "0",
		"Timeout": "Second-1800, Infinite",
	})
	lockRespBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("LOCK lock-null status = %d, want 201: %s", resp.StatusCode, string(lockRespBody))
	}
	lockToken := resp.Header.Get("Lock-Token")
	if lockToken == "" {
		t.Fatal("LOCK did not return Lock-Token header")
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventUpload) {
		t.Errorf("lock-null LOCK did not publish EventUpload: %+v", events)
	}

	// 4. PROPFIND lockdiscovery as Alice shows owner, token, and full /dav/files/... lockroot.
	lockDiscReq := `<?xml version="1.0" encoding="utf-8"?><D:propfind xmlns:D="DAV:"><D:prop><D:lockdiscovery/></D:prop></D:propfind>`
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, strings.NewReader(lockDiscReq), map[string]string{"Depth": "0"})
	aliceBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("alice PROPFIND lockdiscovery status = %d, want 207", resp.StatusCode)
	}
	var aliceMS propfindMultiStatus
	if err := xml.Unmarshal(aliceBody, &aliceMS); err != nil {
		t.Fatalf("unmarshal alice lockdiscovery: %v (%s)", err, string(aliceBody))
	}
	aliceLocks := aliceMS.Responses[0].Propstats[0].Prop.LockDiscovery.ActiveLocks
	if len(aliceLocks) != 1 {
		t.Fatalf("alice active locks = %d, want 1 (%s)", len(aliceLocks), string(aliceBody))
	}
	if !strings.Contains(string(aliceBody), "alice-macbook") {
		t.Errorf("alice lockdiscovery missing owner XML: %s", string(aliceBody))
	}
	rawToken := strings.TrimSuffix(strings.TrimPrefix(lockToken, "<"), ">")
	if aliceLocks[0].Token != rawToken {
		t.Errorf("alice lockdiscovery token = %q, want %q", aliceLocks[0].Token, rawToken)
	}
	if aliceLocks[0].LockRoot != "/dav/files/users/alice/shared/finder-doc.txt" {
		t.Errorf("alice lockroot = %q, want /dav/files/users/alice/shared/finder-doc.txt", aliceLocks[0].LockRoot)
	}

	// 5. PROPFIND lockdiscovery as Bob shows activelock WITHOUT owner XML and WITHOUT token.
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/shared/finder-doc.txt", "bob", h.bobRW, strings.NewReader(lockDiscReq), map[string]string{"Depth": "0"})
	bobBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("bob PROPFIND lockdiscovery status = %d, want 207", resp.StatusCode)
	}
	if strings.Contains(string(bobBody), "alice-macbook") {
		t.Errorf("bob lockdiscovery leaked Alice's owner XML: %s", string(bobBody))
	}
	if strings.Contains(string(bobBody), rawToken) {
		t.Errorf("bob lockdiscovery leaked Alice's lock token: %s", string(bobBody))
	}
	var bobMS propfindMultiStatus
	if err := xml.Unmarshal(bobBody, &bobMS); err != nil {
		t.Fatalf("unmarshal bob lockdiscovery: %v (%s)", err, string(bobBody))
	}
	bobLocks := bobMS.Responses[0].Propstats[0].Prop.LockDiscovery.ActiveLocks
	if len(bobLocks) != 1 {
		t.Fatalf("bob active locks = %d, want 1 (%s)", len(bobLocks), string(bobBody))
	}
	if bobLocks[0].Token != "" {
		t.Errorf("bob lockdiscovery exposed token %q, want empty", bobLocks[0].Token)
	}

	// 6. Finder PUTs the real content onto the 0-byte lock-null placeholder; no 0-byte snapshot created.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, strings.NewReader("real finder content"), map[string]string{
		"If": "(" + lockToken + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("Finder PUT onto lock-null status = %d, want 204", resp.StatusCode)
	}
	vers, err := h.versions.List(versions.ListParams{
		Ctx:  ctx,
		FS:   h.storage.Files,
		Path: "users/alice/shared/finder-doc.txt",
	})
	if err != nil {
		t.Fatalf("versions.List: %v", err)
	}
	if len(vers.Versions) != 0 {
		t.Errorf("lock-null PUT created %d spurious 0-byte version snapshots, want 0", len(vers.Versions))
	}

	// 7. LOCK refresh clamps Timeout to 10m (Second-600) and returns full DAV lockroot.
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, nil, map[string]string{
		"If":      "(" + lockToken + ")",
		"Timeout": "Second-99999",
	})
	refreshBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("LOCK refresh status = %d, want 200: %s", resp.StatusCode, string(refreshBody))
	}
	if !strings.Contains(string(refreshBody), "<D:timeout>Second-600</D:timeout>") {
		t.Errorf("LOCK refresh did not clamp timeout to Second-600: %s", string(refreshBody))
	}
	if !strings.Contains(string(refreshBody), "/dav/files/users/alice/shared/finder-doc.txt") {
		t.Errorf("LOCK refresh missing full DAV lockroot: %s", string(refreshBody))
	}

	// 8. UNLOCK on a mismatched path returns 409 Conflict; UNLOCK on the locked path returns 204.
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared/unrelated.txt", "alice", h.aliceRW, nil, map[string]string{
		"Lock-Token": lockToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("UNLOCK wrong path status = %d, want 409", resp.StatusCode)
	}
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, nil, map[string]string{
		"Lock-Token": lockToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("UNLOCK status = %d, want 204", resp.StatusCode)
	}
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/shared/finder-doc.txt", "alice", h.aliceRW, strings.NewReader(lockDiscReq), map[string]string{"Depth": "0"})
	afterUnlockBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	var afterUnlockMS propfindMultiStatus
	if err := xml.Unmarshal(afterUnlockBody, &afterUnlockMS); err != nil {
		t.Fatalf("unmarshal post-unlock lockdiscovery: %v", err)
	}
	if len(afterUnlockMS.Responses[0].Propstats[0].Prop.LockDiscovery.ActiveLocks) != 0 {
		t.Errorf("expected 0 active locks after UNLOCK, got %s", string(afterUnlockBody))
	}

	// 9. LOCK on missing parent or case-colliding name returns 409 Conflict (never 500).
	resp = h.doTLS("LOCK", "/dav/files/users/alice/no-such-folder/new.txt", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("LOCK missing parent status = %d, want 409", resp.StatusCode)
	}
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/Finder-Doc.txt", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Errorf("LOCK case collision status = %d, want 409", resp.StatusCode)
	}
}

func TestWebDAVWindowsClientRoundTripAndLockCleanup(t *testing.T) {
	h := newDAVHarness(t)
	ctx := context.Background()
	if err := h.storage.Files.MkdirAll(ctx, "users/alice/shared"); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared", accessutil.Write)

	// 1. Windows Explorer PUT + multi-property Win32 PROPPATCH.
	resp := h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/report.docx", "alice", h.aliceRW, strings.NewReader("v1-doc"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("PUT status = %d, want 201", resp.StatusCode)
	}

	wantMtime := time.Date(2025, 8, 20, 14, 30, 0, 0, time.UTC)
	winPatch := `<?xml version="1.0" encoding="utf-8"?>
<D:propertyupdate xmlns:D="DAV:" xmlns:Z="urn:schemas-microsoft-com:">
  <D:set><D:prop>
    <Z:Win32CreationTime>` + wantMtime.Format(http.TimeFormat) + `</Z:Win32CreationTime>
    <Z:Win32LastAccessTime>` + wantMtime.Format(http.TimeFormat) + `</Z:Win32LastAccessTime>
    <Z:Win32LastModifiedTime>` + wantMtime.Format(http.TimeFormat) + `</Z:Win32LastModifiedTime>
    <Z:Win32FileAttributes>00000020</Z:Win32FileAttributes>
  </D:prop></D:set>
</D:propertyupdate>`
	h.drainEvents()
	resp = h.doTLS("PROPPATCH", "/dav/files/users/alice/shared/report.docx", "alice", h.aliceRW, strings.NewReader(winPatch), nil)
	patchBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("Win32 PROPPATCH status = %d, want 207: %s", resp.StatusCode, string(patchBody))
	}
	if strings.Contains(string(patchBody), "403") || strings.Contains(string(patchBody), "400") {
		t.Errorf("Win32 PROPPATCH had non-200 propstat: %s", string(patchBody))
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventUpload) {
		t.Errorf("Win32 PROPPATCH mtime did not publish EventUpload: %+v", events)
	}
	st, err := h.storage.Files.Stat(ctx, "users/alice/shared/report.docx")
	if err != nil || !st.ModTime.UTC().Equal(wantMtime) {
		t.Errorf("mtime after Win32 PROPPATCH = %v (err=%v), want %v", st.ModTime.UTC(), err, wantMtime)
	}

	// 2. PROPPATCH on protected RFC 4331 quota properties returns 403 cannot-modify-protected-property.
	quotaPatch := `<?xml version="1.0" encoding="utf-8"?>
<D:propertyupdate xmlns:D="DAV:">
  <D:set><D:prop><D:quota-available-bytes>1</D:quota-available-bytes><D:quota-used-bytes>0</D:quota-used-bytes></D:prop></D:set>
</D:propertyupdate>`
	resp = h.doTLS("PROPPATCH", "/dav/files/users/alice/shared/report.docx", "alice", h.aliceRW, strings.NewReader(quotaPatch), nil)
	quotaPatchBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("quota PROPPATCH status = %d, want 207", resp.StatusCode)
	}
	if !strings.Contains(string(quotaPatchBody), "403 Forbidden") || !strings.Contains(string(quotaPatchBody), "cannot-modify-protected-property") {
		t.Errorf("quota PROPPATCH should return 403 cannot-modify-protected-property, got: %s", string(quotaPatchBody))
	}

	// 3. Depth: infinity directory LOCK blocks Bob's child writes and allows Alice with tagged If header.
	lockXML := `<?xml version="1.0" encoding="utf-8"?>
<D:lockinfo xmlns:D="DAV:">
  <D:lockscope><D:exclusive/></D:lockscope>
  <D:locktype><D:write/></D:locktype>
  <D:owner><D:href>alice-pc</D:href></D:owner>
</D:lockinfo>`
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{
		"Depth": "infinity",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("LOCK dir status = %d, want 200", resp.StatusCode)
	}
	dirToken := resp.Header.Get("Lock-Token")

	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/child.txt", "bob", h.bobRW, strings.NewReader("blocked"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusLocked {
		t.Errorf("bob PUT inside locked dir status = %d, want 423", resp.StatusCode)
	}
	resp = h.doTLS("MKCOL", "/dav/files/users/alice/shared/sub", "bob", h.bobRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusLocked {
		t.Errorf("bob MKCOL inside locked dir status = %d, want 423", resp.StatusCode)
	}

	// Alice writes inside locked directory using tagged If header with full URL.
	taggedIf := "<" + h.tlsServer.URL + "/dav/files/users/alice/shared> (" + dirToken + ")"
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/child.txt", "alice", h.aliceRW, strings.NewReader("allowed"), map[string]string{
		"If": taggedIf,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("alice PUT with tagged If status = %d, want 201", resp.StatusCode)
	}
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared", "alice", h.aliceRW, nil, map[string]string{
		"Lock-Token": dirToken,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("UNLOCK dir status = %d, want 204", resp.StatusCode)
	}

	// 4. Office-style save: LOCK temp -> PUT -> MOVE Overwrite:T over report.docx cleans up source lock.
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/temp.docx", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("LOCK temp.docx status = %d, want 201", resp.StatusCode)
	}
	tempTok := resp.Header.Get("Lock-Token")
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/temp.docx", "alice", h.aliceRW, strings.NewReader("v2-doc"), map[string]string{
		"If": "(" + tempTok + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("PUT temp.docx status = %d, want 204", resp.StatusCode)
	}
	// If Bob locks report.docx, Alice's MOVE with only tempTok must be refused (cannot clobber Bob's lock).
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/report.docx", "bob", h.bobRW, strings.NewReader(lockXML), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("bob LOCK report.docx status = %d, want 200", resp.StatusCode)
	}
	bobRepTok := resp.Header.Get("Lock-Token")
	resp = h.doTLS("MOVE", "/dav/files/users/alice/shared/temp.docx", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/shared/report.docx",
		"Overwrite":   "T",
		"If":          "(" + tempTok + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed && resp.StatusCode != http.StatusLocked {
		t.Fatalf("MOVE onto Bob-locked destination status = %d, want 412 or 423", resp.StatusCode)
	}
	resp = h.doTLS("UNLOCK", "/dav/files/users/alice/shared/report.docx", "bob", h.bobRW, nil, map[string]string{
		"Lock-Token": bobRepTok,
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("bob UNLOCK report.docx status = %d, want 204", resp.StatusCode)
	}

	h.drainEvents()
	resp = h.doTLS("MOVE", "/dav/files/users/alice/shared/temp.docx", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/files/users/alice/shared/report.docx",
		"Overwrite":   "T",
		"If":          "(" + tempTok + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("MOVE locked temp over report status = %d, want 204", resp.StatusCode)
	}
	if events := h.drainEvents(); !hasEventKind(events, eventbus.EventMove) {
		t.Errorf("MOVE did not publish EventMove: %+v", events)
	}
	// Recreating temp.docx without any lock token must succeed (no stale 423 lock left on source!).
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/temp.docx", "bob", h.bobRW, strings.NewReader("fresh"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Errorf("PUT recreating previously moved path status = %d, want 201 (stale lock?)", resp.StatusCode)
	}

	// 5. DELETE of a locked file moves to trash AND cleans up the lock so restore+edit works without 423.
	resp = h.doTLS("LOCK", "/dav/files/users/alice/shared/report.docx", "alice", h.aliceRW, strings.NewReader(lockXML), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("LOCK report.docx status = %d, want 200", resp.StatusCode)
	}
	repTok := resp.Header.Get("Lock-Token")

	h.drainEvents()
	resp = h.doTLS(http.MethodDelete, "/dav/files/users/alice/shared/report.docx", "alice", h.aliceRW, nil, map[string]string{
		"If": "(" + repTok + ")",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("DELETE locked report.docx status = %d, want 204", resp.StatusCode)
	}
	events := h.drainEvents()
	if !hasEventKind(events, eventbus.EventDelete) || !hasEventKind(events, eventbus.EventTrashChanged) {
		t.Errorf("DELETE locked file missing trash events: %+v", events)
	}
	trashed, err := h.storage.Files.ListTrash(ctx)
	if err != nil || len(trashed) == 0 {
		t.Fatalf("ListTrash = (%+v, %v), want trashed report.docx", trashed, err)
	}
	var reportTrash vfs.TrashRef
	for _, item := range trashed {
		if item.Name == "report.docx" && item.TrashedBy == h.alice.ID {
			reportTrash = vfs.TrashRef{TrashName: item.TrashName}
			break
		}
	}
	if reportTrash.TrashName == "" {
		t.Fatalf("report.docx trashed by alice not found in %+v", trashed)
	}
	if _, err := h.storage.Files.RestoreTrash(ctx, []vfs.TrashRef{reportTrash}); err != nil {
		t.Fatalf("RestoreTrash: %v", err)
	}
	// Editing restored file without old lock token must succeed (stale lock was released on DELETE).
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/shared/report.docx", "bob", h.bobRW, strings.NewReader("v3-after-restore"), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Errorf("PUT after delete+restore status = %d, want 204 (stale lock?)", resp.StatusCode)
	}
}

type tightQuotaVFS struct {
	vfs.VFS
	freeBytes atomic.Uint64
	usedBytes atomic.Uint64
}

func (f *tightQuotaVFS) FreeSpace(context.Context) (uint64, error) {
	return f.freeBytes.Load(), nil
}

func (f *tightQuotaVFS) SpaceUsage(context.Context) (usedBytes, availableBytes uint64, err error) {
	return f.usedBytes.Load(), f.freeBytes.Load(), nil
}

func TestWebDAVQuotaFreeSpaceTightLimitsAndIsolation(t *testing.T) {
	usbMount := t.TempDir()
	usbFiles := filepath.Join(usbMount, "quark", "data", "files")
	if err := os.MkdirAll(usbFiles, 0o755); err != nil {
		t.Fatalf("mkdir usb files: %v", err)
	}
	// 3. Configure both Quota USB and Tight USB drives in the harness.
	tightMount := t.TempDir()
	tightFiles := filepath.Join(tightMount, "quark", "data", "files")
	if err := os.MkdirAll(tightFiles, 0o755); err != nil {
		t.Fatalf("mkdir tight files: %v", err)
	}
	h := newDAVHarness(t,
		storageutil.Device{
			Name:       "Quota USB",
			MountPoint: usbMount,
			TotalBytes: 100 << 30,
			UsedBytes:  25 << 30,
			IsInternal: false,
			UsbInfo:    fakeUSBDevice{serial: "USB-QUOTA", mountPath: usbMount},
		},
		storageutil.Device{
			Name:       "Tight USB",
			MountPoint: tightMount,
			TotalBytes: 1 << 20,
			UsedBytes:  123456,
			IsInternal: false,
			UsbInfo:    fakeUSBDevice{serial: "USB-TIGHT", mountPath: tightMount},
		},
	)
	ctx := context.Background()
	for _, serial := range []string{"USB-QUOTA", "USB-TIGHT"} {
		if err := h.db.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			DeviceSerial: serial,
			RelPath:      "",
			UserID:       sql.NullInt64{Int64: h.alice.ID, Valid: true},
			Level:        accessutil.Write.String(),
		}); err != nil {
			t.Fatalf("grant %s write: %v", serial, err)
		}
	}

	quotaReq := `<?xml version="1.0" encoding="utf-8"?>
<D:propfind xmlns:D="DAV:">
  <D:prop><D:quota-available-bytes/><D:quota-used-bytes/></D:prop>
</D:propfind>`

	// 1. USB drive reports non-zero available and used bytes.
	resp := h.doTLS("PROPFIND", "/dav/drives/USB-QUOTA/", "alice", h.aliceRW, strings.NewReader(quotaReq), map[string]string{"Depth": "0"})
	usbBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusMultiStatus {
		t.Fatalf("USB quota PROPFIND status = %d, want 207: %s", resp.StatusCode, string(usbBody))
	}
	var usbMS propfindMultiStatus
	if err := xml.Unmarshal(usbBody, &usbMS); err != nil {
		t.Fatalf("unmarshal USB quota: %v", err)
	}
	availUSB, err := strconv.ParseUint(usbMS.Responses[0].Propstats[0].Prop.QuotaAvailable, 10, 64)
	if err != nil || availUSB == 0 {
		t.Errorf("USB quota-available-bytes = %q (err=%v), want > 0", usbMS.Responses[0].Propstats[0].Prop.QuotaAvailable, err)
	}
	usedUSB, err := strconv.ParseUint(usbMS.Responses[0].Propstats[0].Prop.QuotaUsed, 10, 64)
	if err != nil || usedUSB == 0 {
		t.Errorf("USB quota-used-bytes = %q (err=%v), want > 0", usbMS.Responses[0].Propstats[0].Prop.QuotaUsed, err)
	}

	// 2. Per-account isolation: Bob cannot query quota on Alice's private folder (404).
	resp = h.doTLS("PROPFIND", "/dav/files/users/alice/", "bob", h.bobRW, strings.NewReader(quotaReq), map[string]string{"Depth": "0"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Errorf("bob PROPFIND quota on alice home status = %d, want 404", resp.StatusCode)
	}

	// 3. Wrap the USB-TIGHT VFS with deterministic 4096-byte free space.
	tightBase, ok := h.storage.Registry.Get(vfs.FilesNamespace("USB-TIGHT"))
	if !ok {
		t.Fatal("USB-TIGHT namespace not registered")
	}
	tight := &tightQuotaVFS{VFS: tightBase}
	tight.freeBytes.Store(4096)
	tight.usedBytes.Store(123456)
	h.storage.Registry.Unregister(vfs.FilesNamespace("USB-TIGHT"))
	if err := h.storage.Registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("USB-TIGHT")}, tight); err != nil {
		t.Fatalf("register tight VFS: %v", err)
	}

	// PROPFIND reports exact 4096 available and 123456 used.
	resp = h.doTLS("PROPFIND", "/dav/drives/USB-TIGHT/", "alice", h.aliceRW, strings.NewReader(quotaReq), map[string]string{"Depth": "0"})
	tightBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	var tightMS propfindMultiStatus
	if err := xml.Unmarshal(tightBody, &tightMS); err != nil {
		t.Fatalf("unmarshal tight quota: %v", err)
	}
	if got := tightMS.Responses[0].Propstats[0].Prop.QuotaAvailable; got != "4096" {
		t.Errorf("tight quota-available-bytes = %q, want 4096", got)
	}
	if got := tightMS.Responses[0].Propstats[0].Prop.QuotaUsed; got != "123456" {
		t.Errorf("tight quota-used-bytes = %q, want 123456", got)
	}

	// Exact-fit PUT (4096 bytes) succeeds.
	resp = h.doTLS(http.MethodPut, "/dav/drives/USB-TIGHT/fits.bin", "alice", h.aliceRW, bytes.NewReader(bytes.Repeat([]byte("a"), 4096)), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("exact-fit PUT status = %d, want 201", resp.StatusCode)
	}

	// Known-length PUT of 4097 bytes rejected upfront with 507.
	resp = h.doTLS(http.MethodPut, "/dav/drives/USB-TIGHT/too-big.bin", "alice", h.aliceRW, bytes.NewReader(bytes.Repeat([]byte("b"), 4097)), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusInsufficientStorage {
		t.Errorf("oversized known-length PUT status = %d, want 507", resp.StatusCode)
	}

	// Unbounded chunked PUT (Content-Length: -1, no X-Expected-Entity-Length) streaming 4097 bytes aborts mid-stream with 507 and leaves zero temps.
	chunkedReq, err := http.NewRequest(http.MethodPut, h.tlsServer.URL+"/dav/drives/USB-TIGHT/fits.bin", &patternReader{remaining: 4097})
	if err != nil {
		t.Fatalf("NewRequest chunked: %v", err)
	}
	chunkedReq.ContentLength = -1
	chunkedReq.SetBasicAuth("alice", h.aliceRW)
	resp, err = h.tlsServer.Client().Do(chunkedReq)
	if err != nil {
		t.Fatalf("chunked PUT Do: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusInsufficientStorage {
		t.Errorf("chunked oversized PUT status = %d, want 507", resp.StatusCode)
	}
	// Existing fits.bin must still hold its original 4096 'a' bytes, with zero .vfs-write-* temps.
	entries, err := os.ReadDir(tightFiles)
	if err != nil {
		t.Fatalf("ReadDir tight: %v", err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.WriteTempPrefix) {
			t.Errorf("leftover temp file after mid-stream 507: %s", e.Name())
		}
	}
	resp = h.doTLS(http.MethodGet, "/dav/drives/USB-TIGHT/fits.bin", "alice", h.aliceRW, nil, nil)
	preserved, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(preserved) != 4096 || preserved[0] != 'a' {
		t.Errorf("existing file corrupted after 507: status=%d len=%d", resp.StatusCode, len(preserved))
	}

	// COPY exceeding remaining free space fails upfront with 507.
	tight.freeBytes.Store(2048)
	resp = h.doTLS("COPY", "/dav/drives/USB-TIGHT/fits.bin", "alice", h.aliceRW, nil, map[string]string{
		"Destination": h.tlsServer.URL + "/dav/drives/USB-TIGHT/copy.bin",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusInsufficientStorage {
		t.Errorf("oversized COPY status = %d, want 507", resp.StatusCode)
	}
}

type countingSpyReader struct {
	data  []byte
	reads atomic.Int64
}

func (c *countingSpyReader) Read(p []byte) (int, error) {
	c.reads.Add(1)
	if len(c.data) == 0 {
		return 0, io.EOF
	}
	n := copy(p, c.data)
	c.data = c.data[n:]
	return n, nil
}

func TestWebDAVLargeUploadStreamingExpectContinueAndDownloadResume(t *testing.T) {
	h := newDAVHarness(t)

	// 1. Expect: 100-continue rejects oversized PUT with 507 before reading body bytes.
	spy := &countingSpyReader{data: []byte("should-never-be-read")}
	req := httptest.NewRequest(http.MethodPut, "https://quark.local/dav/files/users/alice/never.bin", spy)
	req.RemoteAddr = "127.0.0.1:23456"
	req.ContentLength = 9_000_000_000_000_000
	req.Header.Set("Expect", "100-continue")
	req.SetBasicAuth("alice", h.aliceRW)
	w := testkit.Serve(h.engine, req)
	if w.Code != http.StatusInsufficientStorage {
		t.Fatalf("Expect 100-continue oversized PUT status = %d, want 507", w.Code)
	}
	if spy.reads.Load() != 0 {
		t.Errorf("handler read %d times from body despite upfront 507 rejection", spy.reads.Load())
	}

	// 2. Large streamed PUT (24 MiB) with runtime.MemStats heap bound check.
	const streamSize = 24 << 20
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)

	wantHash := sha256.New()
	src := io.TeeReader(&patternReader{remaining: streamSize}, wantHash)
	putReq, err := http.NewRequest(http.MethodPut, h.tlsServer.URL+"/dav/files/users/alice/large-stream.bin", src)
	if err != nil {
		t.Fatalf("NewRequest large PUT: %v", err)
	}
	putReq.ContentLength = streamSize
	putReq.SetBasicAuth("alice", h.aliceRW)
	resp, err := h.tlsServer.Client().Do(putReq)
	if err != nil {
		t.Fatalf("large PUT Do: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("large PUT status = %d, want 201", resp.StatusCode)
	}
	etag := resp.Header.Get("ETag")
	wantSum := wantHash.Sum(nil)

	runtime.GC()
	runtime.ReadMemStats(&after)
	if after.HeapAlloc > before.HeapAlloc+(16<<20) {
		t.Errorf("streaming %d-byte PUT grew HeapAlloc by %d bytes (before=%d after=%d), want constant memory",
			streamSize, after.HeapAlloc-before.HeapAlloc, before.HeapAlloc, after.HeapAlloc)
	}

	// 3. Download resume round trip via http.ServeContent: HEAD + chunked Range + If-Range.
	resp = h.doTLS(http.MethodHead, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("HEAD status = %d, want 200", resp.StatusCode)
	}
	if resp.Header.Get("Accept-Ranges") != "bytes" {
		t.Errorf("HEAD Accept-Ranges = %q, want bytes", resp.Header.Get("Accept-Ranges"))
	}
	if resp.ContentLength != streamSize {
		t.Errorf("HEAD Content-Length = %d, want %d", resp.ContentLength, streamSize)
	}

	// Reassemble entire 24 MiB file across 4 resumed byte ranges using If-Range: <etag>.
	gotHash := sha256.New()
	const chunkSize = 6 << 20
	for start := 0; start < streamSize; start += chunkSize {
		end := min(start+chunkSize-1, streamSize-1)
		rangeHdr := "bytes=" + strconv.Itoa(start) + "-" + strconv.Itoa(end)
		resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, nil, map[string]string{
			"Range":    rangeHdr,
			"If-Range": etag,
		})
		if resp.StatusCode != http.StatusPartialContent {
			resp.Body.Close()
			t.Fatalf("Range %s status = %d, want 206", rangeHdr, resp.StatusCode)
		}
		n, err := io.Copy(gotHash, resp.Body)
		resp.Body.Close()
		if err != nil || int(n) != end-start+1 {
			t.Fatalf("Range %s read (%d, %v), want %d", rangeHdr, n, err, end-start+1)
		}
	}
	if !bytes.Equal(gotHash.Sum(nil), wantSum) {
		t.Fatal("resumed multi-range download SHA-256 mismatch")
	}

	// 4. Range past EOF answers 416 Range Not Satisfiable.
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, nil, map[string]string{
		"Range": "bytes=" + strconv.Itoa(streamSize+100) + "-",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		t.Errorf("past-EOF Range status = %d, want 416", resp.StatusCode)
	}

	// 5. Partial PUT (Content-Range) refused with 400 and leaves file untouched.
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, strings.NewReader("partial"), map[string]string{
		"Content-Range": "bytes 0-6/100",
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Errorf("Content-Range PUT status = %d, want 400", resp.StatusCode)
	}

	// 6. Overwriting the file invalidates If-Range, so a resumed Range GET returns 200 OK with the full new body.
	updatedBody := "fresh-replacement-payload"
	resp = h.doTLS(http.MethodPut, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, strings.NewReader(updatedBody), nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("overwrite PUT status = %d, want 204", resp.StatusCode)
	}
	resp = h.doTLS(http.MethodGet, "/dav/files/users/alice/large-stream.bin", "alice", h.aliceRW, nil, map[string]string{
		"Range":    "bytes=0-4",
		"If-Range": etag, // stale ETag from before overwrite
	})
	fullNew, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(fullNew) != updatedBody {
		t.Errorf("stale If-Range GET = (%d, %q), want (200, %q)", resp.StatusCode, string(fullNew), updatedBody)
	}
}
