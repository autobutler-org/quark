package v0_files_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// setModifiedTime calls PUT /api/v0/files/modified-time.
func setModifiedTime(engine *gin.Engine, serial, filePath string, at time.Time) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{
		"filePath": filePath, "serial": serial, "modifiedAt": at.Format(time.RFC3339),
	})
	return doRequest(engine, http.MethodPut, "/api/v0/files/modified-time", bytes.NewReader(body), "application/json")
}

// hostModTime is the host file's modification time.
func hostModTime(t *testing.T, filesDir, rel string) time.Time {
	t.Helper()
	fi, err := os.Stat(filepath.Join(filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return fi.ModTime()
}

// A file on the internal drive or a USB device takes the date it is given,
// and the listing reports it (#3973).
func TestSetModifiedTime_DatesAFileOnEachDevice(t *testing.T) {
	h := newDeviceUploadHarness(t)
	taken := time.Date(2016, 8, 14, 17, 5, 0, 0, time.UTC)

	for serial, dir := range map[string]string{"": h.internalDir, testUsbSerial: h.usbDir} {
		writeFixture(t, dir, "Camera/IMG_1.jpg")
		w := setModifiedTime(h.engine, serial, "Camera/IMG_1.jpg", taken)
		if w.Code != http.StatusOK {
			t.Fatalf("serial %q: PUT = %d %s, want 200", serial, w.Code, w.Body.String())
		}
		var got struct {
			Name       string    `json:"name"`
			ModifiedAt time.Time `json:"modifiedAt"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if got.Name != "IMG_1.jpg" || !got.ModifiedAt.Equal(taken) {
			t.Errorf("serial %q: body = %+v, want IMG_1.jpg at %v", serial, got, taken)
		}
		if mt := hostModTime(t, dir, "Camera/IMG_1.jpg"); !mt.Equal(taken) {
			t.Errorf("serial %q: host mtime = %v, want %v", serial, mt, taken)
		}
		if evt := h.nextEvent(t); evt.Kind != eventbus.EventUpload || evt.Path != "Camera/IMG_1.jpg" || evt.DeviceSerial != serial {
			t.Errorf("serial %q: event = %+v, want an upload of the file on its device", serial, evt)
		}
	}

	w := doRequest(h.engine, http.MethodGet, "/api/v0/files?rootDir=Camera", nil, "")
	var listed []struct {
		ModifiedAt time.Time `json:"modifiedAt"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil {
		t.Fatalf("listing = %d %s", w.Code, w.Body.String())
	}
	for _, entry := range listed {
		if !entry.ModifiedAt.Equal(taken) {
			t.Errorf("listed modifiedAt = %v, want %v", entry.ModifiedAt, taken)
		}
	}
}

func TestSetModifiedTime_RefusesBadRequests(t *testing.T) {
	h := newDeviceUploadHarness(t)
	writeFixture(t, h.internalDir, "a.jpg")
	if err := os.MkdirAll(filepath.Join(h.internalDir, "folder"), 0o755); err != nil {
		t.Fatal(err)
	}
	valid := time.Date(2016, 1, 1, 0, 0, 0, 0, time.UTC)

	for name, tc := range map[string]struct {
		path string
		at   time.Time
		want int
	}{
		"folder":              {"folder", valid, http.StatusBadRequest},
		"leading slash trash": {"/.trash/x/a.jpg", valid, http.StatusBadRequest},
		"versions dir":        {".quark-versions/a.jpg", valid, http.StatusBadRequest},
		"before 1970":         {"a.jpg", time.Date(1960, 1, 1, 0, 0, 0, 0, time.UTC), http.StatusBadRequest},
		"future":              {"a.jpg", time.Now().Add(72 * time.Hour), http.StatusBadRequest},
		"missing":             {"gone.jpg", valid, http.StatusNotFound},
	} {
		if w := setModifiedTime(h.engine, "", tc.path, tc.at); w.Code != tc.want {
			t.Errorf("%s: PUT = %d %s, want %d", name, w.Code, w.Body.String(), tc.want)
		}
	}
	bad := doRequest(h.engine, http.MethodPut, "/api/v0/files/modified-time",
		strings.NewReader(`{"filePath":"a.jpg","modifiedAt":"yesterday"}`), "application/json")
	if bad.Code != http.StatusBadRequest {
		t.Errorf("unparsable time: PUT = %d, want 400", bad.Code)
	}
}

// Dating a file is a change: a read share is refused and a path outside every
// share reads as missing.
func TestSetModifiedTime_NeedsWriteAccess(t *testing.T) {
	h := newAccessHarness(t, false)
	writeFixture(t, h.filesDir, "shared/f.jpg")
	writeFixture(t, h.filesDir, "other/o.jpg")
	h.grant(t, "shared", accessutil.Read)
	before := hostModTime(t, h.filesDir, "shared/f.jpg")
	at := time.Date(2016, 1, 1, 0, 0, 0, 0, time.UTC)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read share": setModifiedTime(h.engine, "", "shared/f.jpg", at),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"outside": setModifiedTime(h.engine, "", "other/o.jpg", at),
	})
	if mt := hostModTime(t, h.filesDir, "shared/f.jpg"); !mt.Equal(before) {
		t.Errorf("a refused request changed the mtime to %v", mt)
	}
}
