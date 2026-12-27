package files_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// Upload sessions opened with baseSha256 (#5576): folder backup replacing the
// copy it sent before. The old copy is kept as a version, whatever kind of
// file it is, or both copies stay, or nothing is replaced.

const backupTestDir = "users/bob/Computer backup/laptop/Documents"

// replaceBody asks to replace fileName, holding base, with content.
func replaceBody(fileName, base, content string) map[string]any {
	return map[string]any{
		"rootDir": backupTestDir, "fileName": fileName, "totalSize": len(content),
		"overwrite": true, "baseSha256": sha256Hex([]byte(base)), "sha256": sha256Hex([]byte(content)),
	}
}

func seedBackup(t *testing.T, filesDir, name, content string) string {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(backupTestDir), name)
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	return full
}

func expectContent(t *testing.T, full, want string) {
	t.Helper()
	if got, err := os.ReadFile(full); err != nil || string(got) != want {
		t.Errorf("%s holds %q (%v), want %q", filepath.Base(full), got, err, want)
	}
}

// savedVersions is what the history of the file at full holds, oldest first.
func savedVersions(t *testing.T, full string) []string {
	t.Helper()
	snaps, err := filepath.Glob(filepath.Join(filepath.Dir(full), storageutil.VersionsDirName, filepath.Base(full), "*.snap"))
	if err != nil {
		t.Fatal(err)
	}
	out := []string{}
	for _, snap := range snaps {
		b, err := os.ReadFile(snap)
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, string(b))
	}
	return out
}

func expectError(t *testing.T, w *httptest.ResponseRecorder, status int, message string) {
	t.Helper()
	var body struct {
		Error string `json:"error"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	if w.Code != status || body.Error != message {
		t.Errorf("answer = %d %s, want %d %q", w.Code, w.Body.String(), status, message)
	}
}

func openReplace(t *testing.T, engine *gin.Engine, body map[string]any) string {
	t.Helper()
	w := openSession(t, engine, body)
	id := decodeSession(t, w).SessionID
	if w.Code != http.StatusOK || id == "" {
		t.Fatalf("open session = %d %s, want a session", w.Code, w.Body.String())
	}
	return id
}

const (
	baseChangedMessage = "the file was changed or removed since the copy being saved was opened"
	notKeptMessage     = "the old copy could not be kept as a version, so the file was not replaced"
)

// Two changes in a row each keep the copy they replaced: the 10-minute limit
// on automatic versions does not drop one.
func TestBaseSessionKeepsEveryReplacedCopy(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	pdf := seedBackup(t, filesDir, "tax.pdf", "one")
	for _, change := range [][2]string{{"one", "two!"}, {"two!", "three"}} {
		id := openReplace(t, engine, replaceBody("tax.pdf", change[0], change[1]))
		done := decodeSession(t, uploadInChunks(t, engine, id, []byte(change[1]), 2))
		if !done.Complete || done.Path != backupTestDir+"/tax.pdf" {
			t.Fatalf("commit = %+v, want it to replace tax.pdf", done)
		}
	}
	expectContent(t, pdf, "three")
	got := savedVersions(t, pdf)
	if len(got) != 2 || (got[0] != "one" && got[1] != "one") || (got[0] != "two!" && got[1] != "two!") {
		t.Errorf("versions = %q, want one and two!", got)
	}
}

// An ordinary overwrite of the same kind of file keeps no version, as before.
func TestSessionWithoutABaseKeepsNoVersion(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	pdf := seedBackup(t, filesDir, "tax.pdf", "one")
	body := replaceBody("tax.pdf", "one", "two")
	delete(body, "baseSha256")
	uploadInChunks(t, engine, openReplace(t, engine, body), []byte("two"), 3)
	expectContent(t, pdf, "two")
	if got := savedVersions(t, pdf); len(got) != 0 {
		t.Errorf("versions = %q, want none", got)
	}
}

func TestBaseSessionRefusesAChangedFile(t *testing.T) {
	t.Parallel()
	engine, filesDir, sessions := newUploadSessionEngine(t)
	pdf := seedBackup(t, filesDir, "tax.pdf", "edited on the Quark")
	expectError(t, openSession(t, engine, replaceBody("tax.pdf", "one", "two")), http.StatusPreconditionFailed, baseChangedMessage)
	expectError(t, openSession(t, engine, replaceBody("gone.pdf", "one", "two")), http.StatusPreconditionFailed, baseChangedMessage)

	// Changed, or removed, while the bytes were on their way.
	for name, meanwhile := range map[string]func() error{
		"changed": func() error { return os.WriteFile(pdf, []byte("again"), 0o644) },
		"removed": func() error { return os.Remove(pdf) },
	} {
		seedBackup(t, filesDir, "tax.pdf", "one")
		id := openReplace(t, engine, replaceBody("tax.pdf", "one", "two"))
		if err := meanwhile(); err != nil {
			t.Fatal(err)
		}
		expectError(t, putSlice(t, engine, id, []byte("two"), 0, 3), http.StatusPreconditionFailed, baseChangedMessage)
		if w := getSession(t, engine, id); w.Code != http.StatusNotFound {
			t.Errorf("%s: the refused session answers %d, want it ended", name, w.Code)
		}
		if name == "changed" {
			expectContent(t, pdf, "again")
		} else if _, err := os.Stat(pdf); !os.IsNotExist(err) {
			t.Errorf("the removed file came back: %v", err)
		}
	}
	if got := savedVersions(t, pdf); len(got) != 0 {
		t.Errorf("a refused upload left versions %q", got)
	}
	if left := stagedCount(t, sessions.StagingDir()); left != 0 {
		t.Errorf("%d staged files left behind", left)
	}
}

// A replacement whose answer was lost is asked for again with the old base.
// The new bytes are already in place, so it is done rather than refused.
func TestBaseSessionRetriedAfterItLandedAnswersExisting(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	seedBackup(t, filesDir, "tax.pdf", "two")
	got := decodeSession(t, openSession(t, engine, replaceBody("tax.pdf", "one", "two")))
	if !got.Existing || got.Path != backupTestDir+"/tax.pdf" || got.SessionID != "" {
		t.Errorf("answer = %+v, want the file already there", got)
	}
}

func TestBaseSessionReplacesNothingWhenTheVersionFails(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	pdf := seedBackup(t, filesDir, "tax.pdf", "one")
	// A file where the folder's version store goes.
	blocker := filepath.Join(filepath.Dir(pdf), storageutil.VersionsDirName)
	if err := os.WriteFile(blocker, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	id := openReplace(t, engine, replaceBody("tax.pdf", "one", "two"))
	expectError(t, putSlice(t, engine, id, []byte("two"), 0, 3), http.StatusInternalServerError, notKeptMessage)
	expectContent(t, pdf, "one")

	// The session is still there: the last chunk sent again finishes it.
	if err := os.Remove(blocker); err != nil {
		t.Fatal(err)
	}
	if w := putSlice(t, engine, id, []byte("two"), 0, 3); w.Code != http.StatusOK {
		t.Fatalf("retry = %d %s", w.Code, w.Body.String())
	}
	expectContent(t, pdf, "two")
	if got := savedVersions(t, pdf); len(got) != 1 || got[0] != "one" {
		t.Errorf("versions = %q, want one", got)
	}
}

func TestBaseSessionKeepsBothOnAnExternalDrive(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	pdf := seedBackup(t, h.usbDir, "tax.pdf", "one")
	body := replaceBody("tax.pdf", "one", "two")
	body["serial"] = testUsbSerial
	done := decodeSession(t, uploadInChunks(t, h.engine, openReplace(t, h.engine, body), []byte("two"), 3))
	if done.Path != backupTestDir+"/tax_(1).pdf" {
		t.Errorf("landed at %q, want beside the old copy", done.Path)
	}
	expectContent(t, pdf, "one")
	expectContent(t, filepath.Join(filepath.Dir(pdf), "tax_(1).pdf"), "two")
}

func TestBaseSessionKeepsBothOverTheVersionLimit(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	disk := seedBackup(t, filesDir, "disk.img", "one")
	// Sparse, so it costs no space.
	if err := os.Truncate(disk, versions.MaxStoreBytes+1); err != nil {
		t.Fatal(err)
	}
	done := decodeSession(t, uploadInChunks(t, engine, openReplace(t, engine, replaceBody("disk.img", "one", "two")), []byte("two"), 3))
	if done.Path != backupTestDir+"/disk_(1).img" {
		t.Errorf("landed at %q, want beside the old copy", done.Path)
	}
	if info, err := os.Stat(disk); err != nil || info.Size() != versions.MaxStoreBytes+1 {
		t.Errorf("the old copy changed: %v, %v", info, err)
	}
	expectContent(t, filepath.Join(filepath.Dir(disk), "disk_(1).img"), "two")
}

// The folder's own retention decides how many old copies stay.
func TestBaseSessionHonorsTheFolderRetention(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	pdf := seedBackup(t, filesDir, "tax.pdf", "one")
	policy := filepath.Join(filepath.Dir(pdf), storageutil.VersionsDirName, ".quark-version-policy.json")
	if err := os.MkdirAll(filepath.Dir(policy), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(policy, []byte(`{"maxVersions":1,"maxAgeDays":30}`), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, change := range [][2]string{{"one", "two"}, {"two", "three"}} {
		uploadInChunks(t, engine, openReplace(t, engine, replaceBody("tax.pdf", change[0], change[1])), []byte(change[1]), 8)
	}
	if got := savedVersions(t, pdf); len(got) != 1 || got[0] != "two" {
		t.Errorf("versions = %q, want only two", got)
	}
}

func TestBaseSessionRejectsABadBase(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	seedBackup(t, filesDir, "tax.pdf", "one")
	for name, change := range map[string]func(map[string]any){
		"not a hash":        func(b map[string]any) { b["baseSha256"] = "abc" },
		"without overwrite": func(b map[string]any) { delete(b, "overwrite") },
		"with keepBoth":     func(b map[string]any) { b["overwrite"], b["keepBoth"] = false, true },
	} {
		body := replaceBody("tax.pdf", "one", "two")
		change(body)
		if w := openSession(t, engine, body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}
}

// A copy that landed under a number is itself replaced by its own name, and
// keeping both numbers from the name it is sent with (#5575).
func TestBaseSessionReplacesANumberedCopy(t *testing.T) {
	t.Parallel()
	engine, filesDir, _ := newUploadSessionEngine(t)
	other := seedBackup(t, filesDir, "tax.pdf", "not ours")
	own := seedBackup(t, filesDir, "tax_(1).pdf", "one")
	id := openReplace(t, engine, replaceBody("tax_(1).pdf", "one", "two"))
	done := decodeSession(t, uploadInChunks(t, engine, id, []byte("two"), 3))
	if done.Path != backupTestDir+"/tax_(1).pdf" {
		t.Errorf("landed at %q, want the numbered copy replaced", done.Path)
	}
	expectContent(t, other, "not ours")
	expectContent(t, own, "two")

	body := replaceBody("tax.pdf", "", "three")
	delete(body, "baseSha256")
	delete(body, "overwrite")
	body["keepBoth"] = true
	done = decodeSession(t, uploadInChunks(t, engine, openReplace(t, engine, body), []byte("three"), 5))
	if done.Path != backupTestDir+"/tax_(2).pdf" {
		t.Errorf("landed at %q, want tax_(2).pdf", done.Path)
	}
}
