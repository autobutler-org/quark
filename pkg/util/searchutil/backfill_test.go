package searchutil

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// --- .qdoc / .qsheet / .qslide extraction ---

func TestIsIndexable_QuarkFormats(t *testing.T) {
	for _, path := range []string{"notes.qdoc", "budget.qsheet", "deck.qslide", "NOTES.QDOC"} {
		if !IsIndexable(path) {
			t.Errorf("IsIndexable(%q) = false, want true", path)
		}
	}
}

// A doc named "something.txt.qdoc" must be treated as a doc, not as text:
// filepath.Ext only sees the final extension.
func TestIsIndexable_DoubleExtensionUsesLast(t *testing.T) {
	if !IsIndexable("something.txt.qdoc") {
		t.Error("IsIndexable(\"something.txt.qdoc\") = false, want true")
	}
}

func TestExtractText_Qdoc(t *testing.T) {
	const delta = `{"ops":[{"insert":"hello world"},{"insert":"\nsecond line\n"}]}`
	path := writeTemp(t, "notes.qdoc", delta)

	got := extractTemp(t, path)
	const want = "hello world\nsecond line"
	if got != want {
		t.Errorf("ExtractText = %q, want %q", got, want)
	}
	// The JSON envelope must not leak into the index.
	if containsAny(got, `{"ops"`, `"insert"`) {
		t.Errorf("ExtractText leaked JSON syntax: %q", got)
	}
}

// An op's insert is an object for embeds (images and the like). Those carry no
// indexable text and must not break extraction of the surrounding prose.
func TestExtractText_QdocSkipsEmbeds(t *testing.T) {
	const delta = `{"ops":[{"insert":"before "},{"insert":{"image":"a.png"}},{"insert":"after"}]}`
	path := writeTemp(t, "embed.qdoc", delta)

	if got, want := extractTemp(t, path), "before after"; got != want {
		t.Errorf("ExtractText = %q, want %q", got, want)
	}
}

func TestExtractText_Qsheet(t *testing.T) {
	const sheet = `{"tabs":[{"name":"Budget","data":{"rows":[["=B1+B2","rent"],["",42]]}}]}`
	path := writeTemp(t, "budget.qsheet", sheet)

	got := extractTemp(t, path)
	for _, want := range []string{"Budget", "=B1+B2", "rent", "42"} {
		if !containsAny(got, want) {
			t.Errorf("ExtractText = %q, missing %q", got, want)
		}
	}
	// Empty cells must not become stray tokens.
	if containsAny(got, `"rows"`, `"tabs"`) {
		t.Errorf("ExtractText leaked JSON syntax: %q", got)
	}
}

func TestExtractText_Qslide(t *testing.T) {
	const deck = `{"schemaVersion":1,"title":"Quarterly review","slides":[` +
		`{"id":"s1","elements":[{"id":"e1","type":"text","frame":{"x":0,"y":0,"width":1,"height":1},` +
		`"paragraphs":[{"runs":[{"text":"Revenue "},{"text":"grew"}]},{"runs":[{"text":"second"}]}]},` +
		`{"id":"e2","type":"shape","kind":"rect","frame":{"x":0,"y":0,"width":1,"height":1}}],` +
		`"notes":"say thanks"}]}`
	path := writeTemp(t, "review.qslide", deck)

	got := extractTemp(t, path)
	for _, want := range []string{"Quarterly review", "Revenue grew", "second", "say thanks"} {
		if !containsAny(got, want) {
			t.Errorf("ExtractText = %q, missing %q", got, want)
		}
	}
	if containsAny(got, `"slides"`, `"runs"`, "rect") {
		t.Errorf("ExtractText leaked JSON syntax: %q", got)
	}
}

// Malformed JSON still gets indexed verbatim rather than dropped — a truncated
// or hand-edited document should stay searchable.
func TestExtractText_MalformedQdocFallsBackToRaw(t *testing.T) {
	const broken = `{"ops":[{"insert":"unterminated`
	path := writeTemp(t, "broken.qdoc", broken)

	if got := extractTemp(t, path); got != broken {
		t.Errorf("ExtractText = %q, want raw fallback %q", got, broken)
	}
}

// The end-to-end case behind #1339: the query string lives only inside an
// .qdoc envelope, so it is findable only if the Delta is unwrapped.
func TestBackfillThenSearch_Qdoc(t *testing.T) {
	db := newTestDB(t)
	dir := t.TempDir()
	writeAt(t, filepath.Join(dir, "something.txt.qdoc"),
		`{"ops":[{"insert":"sdfsdfsadfsdffsdfasdf\n"}]}`)

	res, err := backfill(t, db, "", dir)
	if err != nil {
		t.Fatalf("BackfillTree: %v", err)
	}
	if res.Indexed != 1 {
		t.Fatalf("Indexed = %d, want 1 (result %+v)", res.Indexed, res)
	}

	hits, err := Search(context.Background(), db, "sdfsdfsadfsdffsdfasdf", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 {
		t.Fatalf("got %d hits, want 1", len(hits))
	}
	if hits[0].RelPath != "something.txt.qdoc" {
		t.Errorf("RelPath = %q, want %q", hits[0].RelPath, "something.txt.qdoc")
	}
}

// --- BackfillTree ---

func TestBackfillTree_IndexesNestedAndSkipsBinary(t *testing.T) {
	db := newTestDB(t)
	dir := t.TempDir()
	writeAt(t, filepath.Join(dir, "top.txt"), "alpha")
	writeAt(t, filepath.Join(dir, "sub", "nested.md"), "bravo")
	writeAt(t, filepath.Join(dir, "photo.jpg"), "not indexable")

	res, err := backfill(t, db, "SERIAL1", dir)
	if err != nil {
		t.Fatalf("BackfillTree: %v", err)
	}
	if res.Scanned != 3 {
		t.Errorf("Scanned = %d, want 3", res.Scanned)
	}
	if res.Indexed != 2 {
		t.Errorf("Indexed = %d, want 2", res.Indexed)
	}

	// Nested files must be stored with a forward-slash relative path so they
	// match the paths carried on file events.
	hits, err := Search(context.Background(), db, "bravo", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 {
		t.Fatalf("got %d hits, want 1", len(hits))
	}
	if hits[0].RelPath != "sub/nested.md" {
		t.Errorf("RelPath = %q, want %q", hits[0].RelPath, "sub/nested.md")
	}
	if hits[0].Serial != "SERIAL1" {
		t.Errorf("Serial = %q, want %q", hits[0].Serial, "SERIAL1")
	}
}

// Trashed files stay on disk but must never appear in search results.
func TestBackfillTree_SkipsTrash(t *testing.T) {
	db := newTestDB(t)
	dir := t.TempDir()
	writeAt(t, filepath.Join(dir, "kept.txt"), "charlie")
	writeAt(t, filepath.Join(dir, ".trash", "deleted.txt"), "charlie")

	res, err := backfill(t, db, "", dir)
	if err != nil {
		t.Fatalf("BackfillTree: %v", err)
	}
	if res.Indexed != 1 {
		t.Errorf("Indexed = %d, want 1", res.Indexed)
	}

	hits, err := Search(context.Background(), db, "charlie", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 {
		t.Fatalf("got %d hits, want 1 (trashed copy must be skipped)", len(hits))
	}
	if hits[0].RelPath != "kept.txt" {
		t.Errorf("RelPath = %q, want %q", hits[0].RelPath, "kept.txt")
	}
}

// Files under top-level backups/ belong to backup runs and must never be
// indexed, while nested user folders named backups remain searchable.
func TestBackfillTree_SkipsBackups(t *testing.T) {
	db := newTestDB(t)
	mem := vfstest.NewMemVFS("files:USB1")
	for p, content := range map[string]string{
		"kept.txt":                "charlie",
		"docs/backups/nested.txt": "charlie",
		"backups/2026-11-09 06.38/Quark/copy.txt": "charlie",
	} {
		if err := mem.Write(context.Background(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}

	res, err := BackfillTree(context.Background(), BackfillTreeParams{DB: db, Serial: "USB1", FS: mem})
	if err != nil {
		t.Fatalf("BackfillTree: %v", err)
	}
	if res.Scanned != 2 || res.Indexed != 2 {
		t.Errorf("result = %+v, want 2 scanned and 2 indexed", res)
	}
	if err := IndexFile(context.Background(), db, mem, "USB1", "backups/2026-11-09 06.38/Quark/copy.txt"); err != nil {
		t.Fatalf("IndexFile: %v", err)
	}

	hits, err := Search(context.Background(), db, "charlie", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 2 {
		t.Fatalf("got %d hits (%+v), want 2", len(hits), hits)
	}
	for _, hit := range hits {
		if strings.HasPrefix(hit.RelPath, "backups/") {
			t.Errorf("unexpected hit from backup run: %+v", hit)
		}
	}
}

// Re-running must refresh existing entries rather than duplicate them, since
// the pass runs on every startup.
func TestBackfillTree_RerunUpdatesInPlace(t *testing.T) {
	db := newTestDB(t)
	dir := t.TempDir()
	path := filepath.Join(dir, "note.txt")
	writeAt(t, path, "original")

	if _, err := backfill(t, db, "", dir); err != nil {
		t.Fatalf("first BackfillTree: %v", err)
	}
	writeAt(t, path, "revised")
	if _, err := backfill(t, db, "", dir); err != nil {
		t.Fatalf("second BackfillTree: %v", err)
	}

	var rows int
	if err := db.QueryRow(`SELECT COUNT(*) FROM file_content`).Scan(&rows); err != nil {
		t.Fatalf("count: %v", err)
	}
	if rows != 1 {
		t.Errorf("file_content has %d rows, want 1", rows)
	}

	hits, err := Search(context.Background(), db, "revised", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 {
		t.Errorf("got %d hits for updated content, want 1", len(hits))
	}
	stale, err := Search(context.Background(), db, "original", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(stale) != 0 {
		t.Errorf("got %d hits for replaced content, want 0", len(stale))
	}
}

func TestBackfillTree_MissingDirIsNotAnError(t *testing.T) {
	db := newTestDB(t)
	dir := filepath.Join(t.TempDir(), "absent")
	fsys, err := vfstest.NewLocalVFS(dir, "files")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	res, err := BackfillTree(context.Background(), BackfillTreeParams{DB: db, FS: fsys})
	if err != nil {
		t.Errorf("BackfillTree on missing dir returned %v, want nil", err)
	}
	if res.Indexed != 0 {
		t.Errorf("Indexed = %d, want 0", res.Indexed)
	}
}

// The walk goes through the namespace it is handed, any namespace: an
// in-memory one indexes the same as the disk.
func TestBackfillTree_MemVFS(t *testing.T) {
	db := newTestDB(t)
	mem := vfstest.NewMemVFS("files:USB1")
	for p, content := range map[string]string{"a/notes.md": "delta", "b.jpg": "delta", ".trash/x.txt": "delta"} {
		if err := mem.Write(context.Background(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	res, err := BackfillTree(context.Background(), BackfillTreeParams{DB: db, Serial: "USB1", FS: mem})
	if err != nil {
		t.Fatalf("BackfillTree: %v", err)
	}
	if res.Scanned != 2 || res.Indexed != 1 {
		t.Errorf("result = %+v, want 2 scanned and 1 indexed", res)
	}
	hits, err := Search(context.Background(), db, "delta", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 || hits[0].RelPath != "a/notes.md" || hits[0].Serial != "USB1" {
		t.Errorf("hits = %+v, want a/notes.md on USB1", hits)
	}
}

// --- helpers ---

// backfill indexes dir through a namespace rooted at it.
func backfill(t *testing.T, db *sql.DB, serial, dir string) (BackfillResult, error) {
	t.Helper()
	fsys, err := vfstest.NewLocalVFS(dir, "files")
	if err != nil {
		t.Fatal(err)
	}
	return BackfillTree(context.Background(), BackfillTreeParams{DB: db, Serial: serial, FS: fsys})
}

// extractTemp extracts the text of the file at path.
func extractTemp(t *testing.T, path string) string {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	return ExtractText(filepath.Base(path), f)
}

func writeTemp(t *testing.T, name, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	writeAt(t, path, content)
	return path
}

func writeAt(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func containsAny(haystack string, needles ...string) bool {
	for _, n := range needles {
		if strings.Contains(haystack, n) {
			return true
		}
	}
	return false
}
