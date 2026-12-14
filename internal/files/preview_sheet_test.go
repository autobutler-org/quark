package files_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// qsheetRows decodes a one-tab .qsheet body into its tab name and rows.
func qsheetRows(t *testing.T, body []byte) (string, [][]string) {
	t.Helper()
	var doc struct {
		Tabs []struct {
			Name string `json:"name"`
			Data struct {
				Rows [][]string `json:"rows"`
			} `json:"data"`
		} `json:"tabs"`
	}
	if err := json.Unmarshal(body, &doc); err != nil {
		t.Fatalf("not a .qsheet: %v: %s", err, body)
	}
	if len(doc.Tabs) != 1 {
		t.Fatalf("got %d tabs, want 1: %s", len(doc.Tabs), body)
	}
	return doc.Tabs[0].Name, doc.Tabs[0].Data.Rows
}

func TestPreviewSheet_StreamsQsheetAndWritesNothing(t *testing.T) {
	h := newHarness(t)
	seedParts(t, h.filesDir, "shared/budget.xlsx", workbookParts())

	w := h.get("sheet", map[string]string{"filePath": "shared/budget.xlsx"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q", ct)
	}
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}
	name, rows := qsheetRows(t, w.Body.Bytes())
	if name != "Ledger" || len(rows) != 2 || rows[0][0] != "Item" || rows[1][0] != "Coffee" {
		t.Errorf("tab %q rows %v, want Ledger with Item, Coffee", name, rows)
	}

	entries, err := os.ReadDir(filepath.Join(h.filesDir, "shared"))
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Errorf("shared holds %v, want only the workbook", names)
	}
}

func TestPreviewSheet_Refusals(t *testing.T) {
	h := newHarness(t)
	seedParts(t, h.filesDir, "other/secret.xlsx", workbookParts())
	h.writeFile(t, "shared/fake.xlsx", []byte("this is plain text"))
	h.writeDocx(t, "shared/report.docx", pictureBody)

	for name, tc := range map[string]struct {
		filePath string
		want     int
	}{
		"no access":          {"other/secret.xlsx", http.StatusNotFound},
		"missing":            {"shared/missing.xlsx", http.StatusNotFound},
		"not what it claims": {"shared/fake.xlsx", http.StatusBadRequest},
		"not a workbook":     {"shared/report.docx", http.StatusBadRequest},
		"no filePath":        {"", http.StatusBadRequest},
	} {
		w := h.get("sheet", map[string]string{"filePath": tc.filePath})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}
}

func TestPreviewSheetReadsAVersion(t *testing.T) {
	root := t.TempDir()
	seedWorkbook(t, root, "budget.xlsx")
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files", MountPath: "/"}, fsys); err != nil {
		t.Fatal(err)
	}
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "budget.xlsx", []byte("not a workbook any more"))

	var out bytes.Buffer
	result, err := files.PreviewSheet(files.PreviewSheetParams{
		Ctx:    context.Background(),
		Source: files.DocumentSource{Registry: registry, FilePath: "budget.xlsx", Versions: store, Version: id},
		Out:    &out,
	})
	if err != nil {
		t.Fatalf("preview the version: %v", err)
	}
	if result.Tabs != 1 || result.Rows != 2 {
		t.Errorf("result = %+v, want the version's 1 tab and 2 rows", result)
	}
	if _, rows := qsheetRows(t, out.Bytes()); len(rows) != 2 || rows[1][0] != "Coffee" {
		t.Errorf("rows = %v, want the version's", rows)
	}
}
