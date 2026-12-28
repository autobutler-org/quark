package files_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// odsParts is a one-sheet .ods holding a header and a data row. manifestEntry
// is what the manifest says inside content.xml's entry.
func odsParts(manifestEntry string) map[string]string {
	const mime = "application/vnd.oasis.opendocument.spreadsheet"
	return map[string]string{
		"mimetype": mime,
		"META-INF/manifest.xml": `<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0">` +
			`<manifest:file-entry manifest:full-path="/" manifest:media-type="` + mime + `"/>` +
			`<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml">` + manifestEntry +
			`</manifest:file-entry></manifest:manifest>`,
		"content.xml": `<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" ` +
			`xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" ` +
			`xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:spreadsheet>` +
			`<table:table table:name="Ledger">` +
			`<table:table-row><table:table-cell office:value-type="string"><text:p>Item</text:p></table:table-cell></table:table-row>` +
			`<table:table-row><table:table-cell office:value-type="string"><text:p>Coffee</text:p></table:table-cell></table:table-row>` +
			`</table:table></office:spreadsheet></office:body></office:document-content>`,
	}
}

// legacyWorkbook is the .xls LibreOffice saved for xlsutil's own tests: three
// sheets, the first a budget. Encrypted turns the record after its globals BOF
// into a FILEPASS, which is how a password-protected workbook starts.
func legacyWorkbook(t *testing.T, encrypted bool) []byte {
	t.Helper()
	raw, err := os.ReadFile("../../pkg/util/xlsutil/testdata/libreoffice.xls")
	if err != nil {
		t.Fatal(err)
	}
	if encrypted {
		bof := bytes.Index(raw, []byte{0x09, 0x08, 0x10, 0x00, 0x00, 0x06, 0x05, 0x00})
		if bof < 0 {
			t.Fatal("the fixture has no globals BOF record")
		}
		copy(raw[bof+20:], []byte{0x2F, 0x00})
	}
	return raw
}

// seedWorkbookFormats writes a readable and an encrypted workbook of each
// format beyond .xlsx into dir.
func seedWorkbookFormats(t *testing.T, filesDir, dir string) {
	t.Helper()
	seedParts(t, filesDir, dir+"/calc.ods", odsParts(""))
	seedParts(t, filesDir, dir+"/locked_calc.ods", odsParts("<manifest:encryption-data/>"))
	seedFile(t, filesDir, dir+"/legacy.xls", legacyWorkbook(t, false))
	seedFile(t, filesDir, dir+"/locked_legacy.xls", legacyWorkbook(t, true))
}

// firstTab decodes a .qsheet into its tab count and its first tab's rows.
func firstTab(t *testing.T, body []byte) (int, [][]string) {
	t.Helper()
	var doc struct {
		Tabs []struct {
			Data struct {
				Rows [][]string `json:"rows"`
			} `json:"data"`
		} `json:"tabs"`
	}
	if err := json.Unmarshal(body, &doc); err != nil || len(doc.Tabs) == 0 {
		t.Fatalf("not a .qsheet with a tab: %v: %s", err, body)
	}
	return len(doc.Tabs), doc.Tabs[0].Data.Rows
}

func TestPreviewSheet_EachFormat(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	seedParts(t, h.filesDir, "shared/budget.xlsx", workbookParts())
	seedParts(t, h.filesDir, "shared/macros.xlsm", workbookParts())
	seedWorkbookFormats(t, h.filesDir, "shared")

	for name, want := range map[string]struct {
		tabs int
		cell string
	}{
		"budget.xlsx": {1, "Coffee"},
		"macros.xlsm": {1, "Coffee"},
		"calc.ods":    {1, "Coffee"},
		"legacy.xls":  {3, "Café ☕"},
	} {
		w := h.get("sheet", map[string]string{"filePath": "shared/" + name})
		if w.Code != http.StatusOK {
			t.Errorf("%s: status = %d: %s", name, w.Code, w.Body.String())
			continue
		}
		tabs, rows := firstTab(t, w.Body.Bytes())
		if tabs != want.tabs || len(rows) < 2 || rows[0][0] != "Item" || rows[1][0] != want.cell {
			t.Errorf("%s: %d tabs, rows %v; want %d tabs and Item, %s", name, tabs, rows, want.tabs, want.cell)
		}
	}
}

func TestPreviewSheet_RefusesOdsAndXls(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	seedWorkbookFormats(t, h.filesDir, "shared")
	seedWorkbookFormats(t, h.filesDir, "other")
	h.writeFile(t, "shared/fake.ods", []byte("this is plain text"))
	h.writeFile(t, "shared/fake.xls", []byte("this is plain text"))
	wide := odsParts("")
	wide["content.xml"] = strings.Replace(wide["content.xml"], "<table:table-cell ",
		`<table:table-cell table:number-columns-repeated="20000" `, 1)
	seedParts(t, h.filesDir, "shared/wide.ods", wide)

	for filePath, tc := range map[string]struct {
		status  int
		message string
	}{
		"shared/locked_calc.ods":   {http.StatusBadRequest, "encrypted"},
		"shared/locked_legacy.xls": {http.StatusBadRequest, "encrypted"},
		"shared/fake.ods":          {http.StatusBadRequest, ""},
		"shared/fake.xls":          {http.StatusBadRequest, "not an xls workbook"},
		"shared/wide.ods":          {http.StatusBadRequest, "wider than"},
		"other/calc.ods":           {http.StatusNotFound, ""},
		"other/legacy.xls":         {http.StatusNotFound, ""},
	} {
		w := h.get("sheet", map[string]string{"filePath": filePath})
		if w.Code != tc.status || !strings.Contains(w.Body.String(), tc.message) {
			t.Errorf("%s: %d %s, want %d mentioning %q", filePath, w.Code, w.Body.String(), tc.status, tc.message)
		}
	}
}

func TestConvertXlsx_AcceptsOdsAndXls(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	seedWorkbookFormats(t, h.filesDir, "books")

	for name, want := range map[string]files.ConvertXlsxJSON{
		"calc.ods":   {Path: "books/calc.qsheet", Tabs: 1, Rows: 2, Cells: 2},
		"legacy.xls": {Path: "books/legacy.qsheet", Tabs: 3, Rows: 7, Cells: 9},
	} {
		w := h.post("/api/v1/files/convert/xlsx?filePath=books/" + name)
		var got files.ConvertXlsxJSON
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil || w.Code != http.StatusOK || got != want {
			t.Errorf("%s: %d %s, want %+v", name, w.Code, w.Body.String(), want)
			continue
		}
		raw, err := os.ReadFile(h.filesDir + "/" + got.Path)
		if err != nil {
			t.Fatal(err)
		}
		if tabs, rows := firstTab(t, raw); tabs != want.Tabs || rows[0][0] != "Item" {
			t.Errorf("%s: wrote %d tabs, rows %v", name, tabs, rows)
		}
	}

	expectCodes(t, http.StatusBadRequest, map[string]*httptest.ResponseRecorder{
		"encrypted ods": h.post("/api/v1/files/convert/xlsx?filePath=books/locked_calc.ods"),
		"encrypted xls": h.post("/api/v1/files/convert/xlsx?filePath=books/locked_legacy.xls"),
	})
	want := []string{"calc.ods", "calc.qsheet", "legacy.qsheet", "legacy.xls", "locked_calc.ods", "locked_legacy.xls"}
	if names := h.names(t, "books"); !slices.Equal(names, want) {
		t.Errorf("folder = %v, want %v", names, want)
	}
}

func TestConvertXlsx_OdsNeedsAccess(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	seedWorkbookFormats(t, h.filesDir, "shared")
	seedWorkbookFormats(t, h.filesDir, "other")
	h.grant(t, "shared", accessutil.Read)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read only": h.post("/api/v1/files/convert/xlsx?filePath=shared/calc.ods"),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"no share": h.post("/api/v1/files/convert/xlsx?filePath=other/legacy.xls"),
	})
}

func TestConvertXlsxToQsheetPublishesTheNewSheetForAnOds(t *testing.T) {
	t.Parallel()
	f := newXlsxFixture(t, "budget.xlsx")
	f.params.FilePath = seedParts(t, f.root, "calc.ods", odsParts(""))
	events, cancel := f.params.EventBus.Subscribe("test")
	defer cancel()

	if _, err := files.ConvertXlsxToQsheet(f.params); err != nil {
		t.Fatal(err)
	}
	select {
	case got := <-events:
		// The staged file is announced as it moves into place.
		if got.Kind != eventbus.EventMove || got.NewPath != "calc.qsheet" {
			t.Errorf("event = %+v, want calc.qsheet moved into place", got)
		}
	default:
		t.Error("the conversion published nothing")
	}
}
