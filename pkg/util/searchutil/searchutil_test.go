package searchutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// --- schema setup ---

func newTestDB(t *testing.T) *sql.DB {
	t.Helper()
	return dbtest.NewDB(t).Db
}

// --- IsIndexable ---

func TestIsIndexable(t *testing.T) {
	cases := []struct {
		path     string
		expected bool
	}{
		{"readme.md", true},
		{"notes.txt", true},
		{"data.csv", true},
		{"config.yaml", true},
		{"config.yml", true},
		{"config.toml", true},
		{"data.json", true},
		{"index.html", true},
		{"style.css", true},
		{"script.js", true},
		{"script.ts", true},
		{"README.MD", true},
		{"NOTES.TXT", true},
		{"notes.qdoc", true},
		{"budget.qsheet", true},
		{"deck.qslide", true},
		{"NOTES.QDOC", true},
		{"something.txt.qdoc", true},
		{"photo.jpg", false},
		{"video.mp4", false},
		{"binary.exe", false},
		{"archive.zip", false},
		{"image.png", false},
		{"document.pdf", false}, // not yet implemented
	}
	for _, c := range cases {
		got := IsIndexable(c.path)
		if got != c.expected {
			t.Errorf("IsIndexable(%q) = %v, want %v", c.path, got, c.expected)
		}
	}
}

// --- ExtractText ---

func TestExtractText_PlainText(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "hello.txt")
	if err := os.WriteFile(path, []byte("hello world"), 0644); err != nil {
		t.Fatalf("write: %v", err)
	}
	got := extractTemp(t, path)
	if got != "hello world" {
		t.Errorf("ExtractText = %q, want %q", got, "hello world")
	}
}

func TestExtractText_NonIndexable(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "photo.jpg")
	if err := os.WriteFile(path, []byte("fake jpeg"), 0644); err != nil {
		t.Fatalf("write: %v", err)
	}
	got := extractTemp(t, path)
	if got != "" {
		t.Errorf("ExtractText of non-indexable file should return \"\", got %q", got)
	}
}

// A file of any size costs at most MaxExtractBytes of reading: the reader is
// never drained past the cap.
func TestExtractText_Truncation(t *testing.T) {
	r := &countingReader{}
	got := ExtractText("big.txt", r)
	if len(got) > MaxExtractBytes {
		t.Errorf("ExtractText returned %d bytes, want <= %d", len(got), MaxExtractBytes)
	}
	if r.n > MaxExtractBytes {
		t.Errorf("ExtractText read %d bytes, want <= %d", r.n, MaxExtractBytes)
	}
}

// countingReader is an endless stream of 'a' that counts what was read.
type countingReader struct{ n int }

func (r *countingReader) Read(p []byte) (int, error) {
	for i := range p {
		p[i] = 'a'
	}
	r.n += len(p)
	return len(p), nil
}

// --- IndexFile ---

// failOpenVFS is a namespace whose every Open fails, to prove a file is never
// opened.
type failOpenVFS struct{ vfs.VFS }

func (failOpenVFS) Open(context.Context, string) (vfs.File, error) {
	return nil, errors.New("opened")
}

func TestIndexFile(t *testing.T) {
	ctx := context.Background()
	db := newTestDB(t)
	mem := vfstest.NewMemVFS("files")
	if err := mem.Write(ctx, "docs/plan.md", strings.NewReader("echo"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := IndexFile(ctx, db, mem, "", "docs/plan.md"); err != nil {
		t.Fatalf("IndexFile: %v", err)
	}
	hits, err := Search(ctx, db, "echo", 10)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(hits) != 1 || hits[0].RelPath != "docs/plan.md" {
		t.Errorf("hits = %+v, want docs/plan.md", hits)
	}

	if err := IndexFile(ctx, db, mem, "", "docs/missing.md"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("IndexFile(missing) = %v, want ErrNotFound", err)
	}
	// Neither a binary file nor anything in the trash is opened.
	for _, p := range []string{"photo.jpg", ".trash/20240101T000000Z_ab_x.md"} {
		if err := IndexFile(ctx, db, failOpenVFS{mem}, "", p); err != nil {
			t.Errorf("IndexFile(%s) = %v, want a no-op", p, err)
		}
	}
}

// --- UpsertContent / Search / DeleteContent ---

// searchCorpus is the files indexed for the content search tests. The last two
// are for ranking: one says "keyword" four times in a few words, the other once
// among many.
var searchCorpus = []struct{ serial, relPath, text string }{
	{"sda1", "notes/hello.txt", "The quick brown fox jumps"},
	{"sda1", "a.txt", "golang programming language"},
	{"sda1", "b.txt", "python programming language"},
	{"sda1", "c.txt", "unrelated document"},
	{"sdb1", "notes.txt", "the servers were running fast"},
	{"sdc1", "dense.txt", "keyword keyword keyword keyword report"},
	{"sdc1", "sparse.txt", "keyword " + strings.Repeat("garden river mountain lantern harbor ", 10)},
}

// searchCases are a query each and the files it finds, best ranked first
// where order is part of the expectation.
var searchCases = []struct {
	query   string
	want    []string
	ordered bool
}{
	{query: "quick", want: []string{"notes/hello.txt"}},
	{query: "zzznomatch", want: []string{}},
	{query: "programming", want: []string{"a.txt", "b.txt"}},
	// Stemming: "run" finds "running".
	{query: "run", want: []string{"notes.txt"}},
	// Plain text is one phrase: in order, side by side.
	{query: "brown fox", want: []string{"notes/hello.txt"}},
	{query: "language programming", want: []string{}},
	{query: `"programming language"`, want: []string{"a.txt", "b.txt"}},
	{query: "golang OR python", want: []string{"a.txt", "b.txt"}},
	{query: "programming NOT python", want: []string{"a.txt"}},
	{query: "fox AND jumps", want: []string{"notes/hello.txt"}},
	{query: "keyword", want: []string{"dense.txt", "sparse.txt"}, ordered: true},
	{query: "", want: []string{}},
}

// indexCorpus writes searchCorpus into sqlDB's content index.
func indexCorpus(t *testing.T, sqlDB *sql.DB) {
	t.Helper()
	for _, f := range searchCorpus {
		if err := UpsertContent(context.Background(), sqlDB, f.serial, f.relPath, f.text); err != nil {
			t.Fatalf("UpsertContent %s: %v", f.relPath, err)
		}
	}
}

func TestSearch_CorpusCases(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()
	indexCorpus(t, db)

	for _, c := range searchCases {
		t.Run("query="+c.query, func(t *testing.T) {
			results, err := Search(ctx, db, c.query, 10)
			if err != nil {
				t.Fatalf("Search(%q): %v", c.query, err)
			}
			if results == nil {
				t.Fatal("Search returned nil, want non-nil slice")
			}
			got := make([]string, 0, len(results))
			for _, r := range results {
				got = append(got, r.RelPath)
			}
			if !c.ordered {
				slices.Sort(got)
			}
			if !slices.Equal(got, c.want) {
				t.Errorf("Search(%q) = %v, want %v", c.query, got, c.want)
			}
			if c.query == "quick" && len(results) == 1 && results[0].Serial != "sda1" {
				t.Errorf("quick hit serial = %q, want sda1", results[0].Serial)
			}
			if c.query == "run" && len(results) == 1 && !strings.Contains(results[0].Snippet, "running") {
				t.Errorf("stemmed snippet = %q, want substring running", results[0].Snippet)
			}
		})
	}

	results, err := Search(ctx, db, "running", 10)
	if err != nil || len(results) != 1 || !strings.Contains(results[0].Snippet, "<b>running</b>") {
		t.Errorf("Search(running) = %+v, %v; want one hit with the match in bold", results, err)
	}
}

func TestUpsertContent_UpdatesExisting(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	if err := UpsertContent(ctx, db, "sda1", "doc.txt", "original content here"); err != nil {
		t.Fatalf("first upsert: %v", err)
	}
	if err := UpsertContent(ctx, db, "sda1", "doc.txt", "completely updated content"); err != nil {
		t.Fatalf("second upsert: %v", err)
	}

	res, _ := Search(ctx, db, "original", 10)
	if len(res) != 0 {
		t.Error("old content should not be searchable after update")
	}
	res, _ = Search(ctx, db, "updated", 10)
	if len(res) != 1 {
		t.Errorf("expected 1 result for updated content, got %d", len(res))
	}
}

func TestDeleteContent(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	if err := UpsertContent(ctx, db, "sda1", "todelete.txt", "delete me please"); err != nil {
		t.Fatalf("UpsertContent: %v", err)
	}
	if err := DeleteContent(ctx, db, "sda1", "todelete.txt"); err != nil {
		t.Fatalf("DeleteContent: %v", err)
	}

	results, _ := Search(ctx, db, "delete", 10)
	if len(results) != 0 {
		t.Errorf("expected 0 results after delete, got %d", len(results))
	}
}

func TestDeleteContentBySerial(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	if err := UpsertContent(ctx, db, "sda1", "a.txt", "device alpha content"); err != nil {
		t.Fatalf("UpsertContent sda1/a: %v", err)
	}
	if err := UpsertContent(ctx, db, "sda1", "b.txt", "device alpha second file"); err != nil {
		t.Fatalf("UpsertContent sda1/b: %v", err)
	}
	if err := UpsertContent(ctx, db, "sdb1", "c.txt", "device beta content"); err != nil {
		t.Fatalf("UpsertContent sdb1/c: %v", err)
	}

	if err := DeleteContentBySerial(ctx, db, "sda1"); err != nil {
		t.Fatalf("DeleteContentBySerial: %v", err)
	}

	// sda1 files gone
	res, _ := Search(ctx, db, "alpha", 10)
	if len(res) != 0 {
		t.Errorf("expected no results for sda1 after DeleteContentBySerial, got %d", len(res))
	}
	// sdb1 file still present
	res, _ = Search(ctx, db, "beta", 10)
	if len(res) != 1 {
		t.Errorf("expected sdb1 file to survive, got %d results", len(res))
	}
}

func TestSearch_LimitRespected(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	for i := 0; i < 10; i++ {
		if err := UpsertContent(ctx, db, "dev", strings.Repeat("x", i+1)+".txt",
			"common keyword here"); err != nil {
			t.Fatalf("UpsertContent %d: %v", i, err)
		}
	}

	results, err := Search(ctx, db, "keyword", 3)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(results) > 3 {
		t.Errorf("expected <= 3 results, got %d", len(results))
	}
}

func TestSearch_LimitClampedToMax(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	for i := 0; i < MaxLimit+5; i++ {
		if err := UpsertContent(ctx, db, "dev", fmt.Sprintf("f%d.txt", i),
			"common keyword here"); err != nil {
			t.Fatalf("UpsertContent %d: %v", i, err)
		}
	}

	results, err := Search(ctx, db, "keyword", math.MaxInt)
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(results) != MaxLimit {
		t.Errorf("expected %d results, got %d", MaxLimit, len(results))
	}
}

func TestParseLimit(t *testing.T) {
	cases := []struct {
		raw  string
		want int
	}{
		{"", DefaultLimit},
		{"25", 25},
		{"200", MaxLimit},
		{"1000", MaxLimit},
		{"0", DefaultLimit},
		{"-1", DefaultLimit},
		{"abc", DefaultLimit},
	}
	for _, tc := range cases {
		if got := ParseLimit(tc.raw); got != tc.want {
			t.Errorf("ParseLimit(%q) = %d, want %d", tc.raw, got, tc.want)
		}
	}
}

func TestSearchReadable_AllowedFilterAndAdminPagination(t *testing.T) {
	sqlDB := newTestDB(t)
	ctx := context.Background()

	for i := range 6 {
		if err := UpsertContent(ctx, sqlDB, "", fmt.Sprintf("note-%02d.txt", i), "quarterly alpha alpha alpha report"); err != nil {
			t.Fatalf("upsert txt %d: %v", i, err)
		}
	}
	for i := range 2 {
		if err := UpsertContent(ctx, sqlDB, "", fmt.Sprintf("doc-%02d.qdoc", i), "quarterly report"); err != nil {
			t.Fatalf("upsert qdoc %d: %v", i, err)
		}
	}

	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatalf("load admin access: %v", err)
	}

	res, err := SearchReadable(SearchReadableParams{
		Ctx:    ctx,
		DB:     sqlDB,
		Query:  "quarterly",
		Limit:  2,
		Access: loaded.Access,
		Allowed: func(hit SearchResult) bool {
			return strings.HasSuffix(hit.RelPath, ".qdoc")
		},
	})
	if err != nil {
		t.Fatalf("SearchReadable: %v", err)
	}
	if len(res.Results) != 2 {
		t.Fatalf("got %d results, want 2: %+v", len(res.Results), res.Results)
	}
	for _, hit := range res.Results {
		if !strings.HasSuffix(hit.RelPath, ".qdoc") {
			t.Errorf("unexpected non-qdoc hit %q", hit.RelPath)
		}
	}
}
