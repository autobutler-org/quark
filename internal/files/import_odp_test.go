package files_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func importOdpResponse(t *testing.T, w *httptest.ResponseRecorder) files.ImportOdpJSON {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("import = %d: %s", w.Code, w.Body.String())
	}
	var got files.ImportOdpJSON
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return got
}

func TestImportOdp_WritesAQslideBesideThePresentation(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	seedOdp(t, h.filesDir, "shared/Talk.odp")

	got := importOdpResponse(t, h.post("/api/v1/files/import/odp?filePath=shared/Talk.odp"))
	if got.Path != "shared/Talk.qslide" || got.MediaDir != "shared/Talk_media" || got.Slides != 2 ||
		got.Pictures != 1 || got.Warnings == nil || len(got.Warnings) != 0 {
		t.Errorf("import = %+v", got)
	}
	if names, want := h.names(t, "shared"), []string{"Talk.odp", "Talk.qslide", "Talk_media"}; !slices.Equal(names, want) {
		t.Errorf("folder = %v, want %v", names, want)
	}
	if names := h.names(t, "shared/Talk_media"); !slices.Equal(names, []string{"image1.png"}) {
		t.Errorf("media = %v", names)
	}

	// A second import keeps the first.
	again := importOdpResponse(t, h.post("/api/v1/files/import/odp?filePath=shared/Talk.odp"))
	if again.Path != "shared/Talk_(1).qslide" {
		t.Errorf("second import = %+v", again)
	}
}

func TestImportOdp_WritesIntoTheFolderAskedForAndReportsWarnings(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	pages := `<draw:page draw:name="p1" draw:master-page-name="Default">` +
		`<draw:frame svg:width="5cm" svg:height="5cm"><draw:object xlink:href="./Object 1"/></draw:frame>` +
		`</draw:page>`
	seedFile(t, h.filesDir, "inbox/Talk.odp", buildOdpBytes(t, pages, "", nil))

	got := importOdpResponse(t, h.post("/api/v1/files/import/odp?filePath=inbox/Talk.odp&rootDir=decks"))
	if got.Path != "decks/Talk.qslide" || got.MediaDir != "" || got.Pictures != 0 ||
		len(got.Warnings) != 1 || got.Warnings[0].Slide != 1 {
		t.Errorf("import = %+v", got)
	}
	if names := h.names(t, "inbox"); !slices.Equal(names, []string{"Talk.odp"}) {
		t.Errorf("the source folder changed: %v", names)
	}

	root := importOdpResponse(t, h.post("/api/v1/files/import/odp?filePath=inbox/Talk.odp&rootDir="))
	if root.Path != "Talk.qslide" {
		t.Errorf("import to the root = %+v", root)
	}
}

func TestImportOdp_RejectsBadRequests(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeFixture(t, h.filesDir, "notes.txt")
	seedFile(t, h.filesDir, "Broken.odp", []byte("not a zip"))
	seedFile(t, h.filesDir, "Encrypted.odp", buildOdpBytes(
		t,
		`<draw:page draw:name="p1" draw:master-page-name="Default"/>`,
		`<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"><manifest:encryption-data/></manifest:file-entry>`,
		nil,
	))

	enc := h.post("/api/v1/files/import/odp?filePath=Encrypted.odp")
	expectCodes(t, http.StatusBadRequest, map[string]*httptest.ResponseRecorder{
		"no path":       h.post("/api/v1/files/import/odp"),
		"not an odp":    h.post("/api/v1/files/import/odp?filePath=notes.txt"),
		"broken odp":    h.post("/api/v1/files/import/odp?filePath=Broken.odp"),
		"encrypted odp": enc,
		"climbing out":  h.post("/api/v1/files/import/odp?filePath=Broken.odp&rootDir=../x"),
	})
	if !strings.Contains(enc.Body.String(), "encrypted") {
		t.Errorf("encrypted odp body = %q, want encrypted message", enc.Body.String())
	}
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"missing": h.post("/api/v1/files/import/odp?filePath=Missing.odp"),
	})
	if names, want := h.names(t, ""), []string{"Broken.odp", "Encrypted.odp", "notes.txt"}; !slices.Equal(names, want) {
		t.Errorf("a failed import left files behind: %v", names)
	}
}

func TestImportOdp_NeedsReadOnThePresentationAndWriteOnTheFolder(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	seedOdp(t, h.filesDir, "shared/Talk.odp")
	seedOdp(t, h.filesDir, "other/Talk.odp")
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "mine", accessutil.Write)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read-only folder": h.post("/api/v1/files/import/odp?filePath=shared/Talk.odp"),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"unreadable presentation": h.post("/api/v1/files/import/odp?filePath=other/Talk.odp&rootDir=mine"),
	})

	got := importOdpResponse(t, h.post("/api/v1/files/import/odp?filePath=shared/Talk.odp&rootDir=mine"))
	if got.Path != "mine/Talk.qslide" {
		t.Errorf("import = %+v", got)
	}
	levels := h.levels(t)
	for _, p := range []string{"mine/Talk.qslide", "mine/Talk_media"} {
		if levels[accessutil.Canonical(p)] != accessutil.Owner.String() {
			t.Errorf("%s: level %q, want owner (rows %v)", p, levels[accessutil.Canonical(p)], levels)
		}
	}
}
