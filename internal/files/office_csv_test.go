package files_test

import (
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func TestExportCSV_StreamsTheChosenTabAsADownload(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeQsheet(t, h.filesDir, "money/Budget.qsheet")

	for target, want := range map[string]string{
		"/api/v1/files/export/csv?filePath=money/Budget.qsheet":       "\xef\xbb\xbfRent,1200\r\n",
		"/api/v1/files/export/csv?filePath=money/Budget.qsheet&tab=0": "\xef\xbb\xbfRent,1200\r\n",
		"/api/v1/files/export/csv?filePath=money/Budget.qsheet&tab=1": "\xef\xbb\xbf" + "hi\r\n",
	} {
		w := h.get(target)
		if w.Code != http.StatusOK {
			t.Fatalf("%s = %d: %s", target, w.Code, w.Body.String())
		}
		if got := w.Body.String(); got != want {
			t.Errorf("%s body = %q, want %q", target, got, want)
		}
		if got := w.Header().Get("Content-Type"); got != "text/csv; charset=utf-8" {
			t.Errorf("Content-Type = %q", got)
		}
		if got := w.Header().Get("Content-Disposition"); got != `attachment; filename=Budget.csv` {
			t.Errorf("Content-Disposition = %q", got)
		}
	}
	// Export only reads: the folder holds the sheet and nothing else.
	if got, want := h.names(t, "money"), []string{"Budget.qsheet"}; !slices.Equal(got, want) {
		t.Errorf("folder after export = %v, want %v", got, want)
	}
}

func TestExportCSV_RejectsBadRequests(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeFixture(t, h.filesDir, "notes.txt")
	writeFixture(t, h.filesDir, "Broken.qsheet")
	writeQsheet(t, h.filesDir, "Budget.qsheet")

	bad := map[string]*httptest.ResponseRecorder{
		"no path":          h.get("/api/v1/files/export/csv"),
		"not a qsheet":     h.get("/api/v1/files/export/csv?filePath=notes.txt"),
		"broken qsheet":    h.get("/api/v1/files/export/csv?filePath=Broken.qsheet"),
		"tab not a number": h.get("/api/v1/files/export/csv?filePath=Budget.qsheet&tab=Notes"),
		"negative tab":     h.get("/api/v1/files/export/csv?filePath=Budget.qsheet&tab=-1"),
	}
	missing := map[string]*httptest.ResponseRecorder{
		"missing":     h.get("/api/v1/files/export/csv?filePath=Missing.qsheet"),
		"no such tab": h.get("/api/v1/files/export/csv?filePath=Budget.qsheet&tab=2"),
	}
	expectCodes(t, http.StatusBadRequest, bad)
	expectCodes(t, http.StatusNotFound, missing)
	// A failure is answered as JSON, not as a CSV attachment.
	for name, w := range mergeRecorders(bad, missing) {
		if got := w.Header().Get("Content-Disposition"); got != "" {
			t.Errorf("%s: Content-Disposition = %q", name, got)
		}
		if got := w.Header().Get("Content-Type"); !strings.HasPrefix(got, "application/json") {
			t.Errorf("%s: Content-Type = %q", name, got)
		}
	}
}

func TestExportCSV_NeedsOnlyReadAccess(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeQsheet(t, h.filesDir, "shared/Budget.qsheet")
	writeQsheet(t, h.filesDir, "other/Budget.qsheet")
	h.grant(t, "shared", accessutil.Read)

	if w := h.get("/api/v1/files/export/csv?filePath=shared/Budget.qsheet"); w.Code != http.StatusOK {
		t.Fatalf("export in a read share = %d: %s", w.Code, w.Body.String())
	}
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"no share": h.get("/api/v1/files/export/csv?filePath=other/Budget.qsheet"),
	})
}

// mergeRecorders is every response of both sets, by name.
func mergeRecorders(sets ...map[string]*httptest.ResponseRecorder) map[string]*httptest.ResponseRecorder {
	all := map[string]*httptest.ResponseRecorder{}
	for _, set := range sets {
		for name, w := range set {
			all[name] = w
		}
	}
	return all
}
