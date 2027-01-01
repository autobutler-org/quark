package webdav_test

// cspell:ignore lockinfo lockscope locktype propertyupdate

import (
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

const lockTestXML = `<?xml version="1.0" encoding="utf-8"?>
<D:lockinfo xmlns:D="DAV:">
  <D:lockscope><D:exclusive/></D:lockscope>
  <D:locktype><D:write/></D:locktype>
</D:lockinfo>`

const lockTestPatchXML = `<?xml version="1.0" encoding="utf-8"?>
<D:propertyupdate xmlns:D="DAV:" xmlns:Z="urn:schemas-microsoft-com:">
  <D:set><D:prop><Z:Win32LastModifiedTime>Mon, 01 Jun 2026 12:00:00 GMT</Z:Win32LastModifiedTime></D:prop></D:set>
</D:propertyupdate>`

// lockHarness is a folder alice and bob can both write to.
type lockHarness struct{ *davHarness }

const lockShared = "/dav/files/users/alice/shared/"

func newLockHarness(t *testing.T, names ...string) lockHarness {
	t.Helper()
	h := lockHarness{newDAVHarness(t)}
	testkit.GrantPathAccess(t, h.db, h.bob.ID, "users/alice/shared", accessutil.Write)
	h.as(t, "alice", "MKCOL", "", nil, http.StatusCreated)
	for _, name := range names {
		if strings.HasSuffix(name, "/") {
			h.as(t, "alice", "MKCOL", name, nil, http.StatusCreated)
		} else {
			h.as(t, "alice", http.MethodPut, name, nil, http.StatusCreated)
		}
	}
	return h
}

// as sends a request about a file in the shared folder and checks its status.
func (h lockHarness) as(t *testing.T, user, method, name string, headers map[string]string, want int) *http.Response {
	t.Helper()
	pass := h.aliceRW
	if user == "bob" {
		pass = h.bobRW
	}
	var body io.Reader
	switch method {
	case "LOCK":
		body = strings.NewReader(lockTestXML)
	case "PROPPATCH":
		body = strings.NewReader(lockTestPatchXML)
	case http.MethodPut:
		body = strings.NewReader("written by " + user)
	}
	resp := h.doTLS(method, lockShared+name, user, pass, body, headers)
	resp.Body.Close()
	if resp.StatusCode != want {
		t.Errorf("%s %s %s = %d, want %d", user, method, name, resp.StatusCode, want)
	}
	return resp
}

func (h lockHarness) lock(t *testing.T, user, name string) string {
	t.Helper()
	return h.as(t, user, "LOCK", name, map[string]string{"Depth": "0"}, http.StatusOK).Header.Get("Lock-Token")
}

func (h lockHarness) to(name string, extra ...string) map[string]string {
	headers := map[string]string{"Destination": h.tlsServer.URL + lockShared + name}
	if len(extra) > 0 {
		headers["If"] = extra[0]
	}
	return headers
}

func TestWebDAVCopyKeepsTheSourcesLocks(t *testing.T) {
	h := newLockHarness(t, "report.txt", "folder/", "folder/inside.txt")
	report, inside := h.lock(t, "alice", "report.txt"), h.lock(t, "alice", "folder/inside.txt")

	h.as(t, "bob", "COPY", "report.txt", h.to("report-copy.txt"), http.StatusCreated)
	h.as(t, "bob", "COPY", "folder", h.to("folder-copy"), http.StatusCreated)

	h.as(t, "bob", http.MethodPut, "report.txt", nil, http.StatusLocked)
	h.as(t, "bob", http.MethodPut, "folder/inside.txt", nil, http.StatusLocked)
	h.as(t, "alice", http.MethodPut, "report.txt", map[string]string{"If": "(" + report + ")"}, http.StatusNoContent)
	h.as(t, "alice", http.MethodPut, "folder/inside.txt", map[string]string{"If": "(" + inside + ")"}, http.StatusNoContent)
	// The copies are new files that nobody locked.
	h.as(t, "bob", http.MethodPut, "report-copy.txt", nil, http.StatusNoContent)
}

func TestWebDAVTaggedIfStillChecksWhatIsWritten(t *testing.T) {
	h := newLockHarness(t, "report.txt", "bobs.txt", "free.txt")
	report := h.lock(t, "alice", "report.txt")
	bobs := h.lock(t, "bob", "bobs.txt")
	tagged := "<" + h.tlsServer.URL + lockShared + "bobs.txt> (" + bobs + ")"
	ifTagged := map[string]string{"If": tagged}

	// Bob holds the lock the condition is about, but not the one on the file.
	h.as(t, "bob", http.MethodPut, "report.txt", ifTagged, http.StatusLocked)
	h.as(t, "bob", http.MethodDelete, "report.txt", ifTagged, http.StatusLocked)
	h.as(t, "bob", "MOVE", "report.txt", h.to("taken.txt", tagged), http.StatusLocked)
	h.as(t, "bob", "MOVE", "free.txt", h.to("report.txt", tagged), http.StatusLocked)
	h.as(t, "bob", "COPY", "free.txt", h.to("report.txt", tagged), http.StatusLocked)
	if resp := h.doTLS("PROPPATCH", lockShared+"report.txt", "bob", h.bobRW, strings.NewReader(lockTestPatchXML), ifTagged); resp.StatusCode < 400 {
		t.Errorf("bob PROPPATCH report.txt = %d, want a refusal", resp.StatusCode)
	} else {
		resp.Body.Close()
	}
	h.as(t, "alice", http.MethodPut, "report.txt", map[string]string{"If": "(" + report + ")"}, http.StatusNoContent)

	// A condition that holds does not stand in the way of a file nobody locked,
	// and one that does not hold refuses it.
	h.as(t, "bob", http.MethodPut, "free.txt", ifTagged, http.StatusNoContent)
	h.as(t, "alice", http.MethodPut, "free.txt", ifTagged, http.StatusPreconditionFailed)

	// A tagged If list naming one side of a MOVE cannot be satisfied by a lock on the other side.
	h.as(t, "alice", "MOVE", "free.txt", h.to("report.txt", "<"+h.tlsServer.URL+lockShared+"free.txt> ("+report+")"), http.StatusPreconditionFailed)
	h.as(t, "alice", "MOVE", "report.txt", h.to("free.txt", "<"+h.tlsServer.URL+lockShared+"free.txt> ("+report+")"), http.StatusPreconditionFailed)

	// Same-account PROPPATCH with a tagged If referencing another file's lock token must fail.
	freeLock := h.lock(t, "alice", "free.txt")
	aliceOtherTag := "<" + h.tlsServer.URL + lockShared + "free.txt> (" + freeLock + ")"
	h.as(t, "alice", "PROPPATCH", "report.txt", nil, http.StatusLocked)
	h.as(t, "alice", "PROPPATCH", "report.txt", map[string]string{"If": aliceOtherTag}, http.StatusPreconditionFailed)
	h.as(t, "alice", "PROPPATCH", "report.txt", map[string]string{
		"If": "<" + h.tlsServer.URL + lockShared + "report.txt> (" + report + ")",
	}, http.StatusMultiStatus)

	// Each locked side of a move requires its own lock token.
	onlySrc := "<" + h.tlsServer.URL + lockShared + "report.txt> (" + report + ")"
	h.as(t, "alice", "MOVE", "report.txt", h.to("free.txt", onlySrc), http.StatusLocked)
	both := onlySrc + " <" + h.tlsServer.URL + lockShared + "free.txt> (" + freeLock + ")"
	h.as(t, "alice", "MOVE", "report.txt", h.to("free.txt", both), http.StatusNoContent)
}

func TestWebDAVFolderChangesRespectLocksInside(t *testing.T) {
	h := newLockHarness(t, "folder/", "folder/inside.txt", "other/", "unrelated.txt")
	inside := h.lock(t, "alice", "folder/inside.txt")
	unrelated := h.lock(t, "alice", "unrelated.txt")
	ifUnrelated := map[string]string{
		"If": "<" + h.tlsServer.URL + lockShared + "unrelated.txt> (" + unrelated + ")",
	}

	h.as(t, "bob", http.MethodDelete, "folder", nil, http.StatusLocked)
	h.as(t, "bob", "MOVE", "folder", h.to("moved"), http.StatusLocked)
	h.as(t, "bob", "COPY", "other", h.to("folder"), http.StatusLocked)

	// A second client on the same account cannot delete, move, or overwrite a
	// folder containing a locked file without presenting that descendant's token.
	h.as(t, "alice", http.MethodDelete, "folder", nil, http.StatusLocked)
	h.as(t, "alice", http.MethodDelete, "folder", ifUnrelated, http.StatusLocked)
	h.as(t, "alice", "MOVE", "folder", h.to("moved"), http.StatusLocked)
	h.as(t, "alice", "MOVE", "folder", h.to("moved", ifUnrelated["If"]), http.StatusLocked)
	h.as(t, "alice", "COPY", "other", h.to("folder"), http.StatusLocked)
	h.as(t, "alice", "COPY", "other", h.to("folder", ifUnrelated["If"]), http.StatusLocked)
	h.as(t, "alice", "MOVE", "other", h.to("folder"), http.StatusLocked)

	// The descendant lock remains intact.
	h.as(t, "alice", http.MethodPut, "folder/inside.txt", nil, http.StatusLocked)
	h.as(t, "alice", http.MethodPut, "folder/inside.txt", map[string]string{"If": "(" + inside + ")"}, http.StatusNoContent)

	// Presenting the descendant's lock token allows moving or deleting the folder,
	// and releases the subtree's lock.
	taggedInside := "<" + h.tlsServer.URL + lockShared + "folder/inside.txt> (" + inside + ")"
	h.as(t, "alice", "MOVE", "folder", h.to("moved", taggedInside), http.StatusCreated)
	h.as(t, "alice", http.MethodPut, "moved/inside.txt", nil, http.StatusNoContent)

	movedInside := h.lock(t, "alice", "moved/inside.txt")
	h.as(t, "alice", http.MethodDelete, "moved", nil, http.StatusLocked)
	taggedMovedInside := "<" + h.tlsServer.URL + lockShared + "moved/inside.txt> (" + movedInside + ")"
	h.as(t, "alice", http.MethodDelete, "moved", map[string]string{"If": taggedMovedInside}, http.StatusNoContent)
	h.as(t, "bob", "MKCOL", "moved", nil, http.StatusCreated)
	h.as(t, "bob", http.MethodPut, "moved/inside.txt", nil, http.StatusCreated)
}
