package books_test

// cspell:ignore reflowable

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

const sampleNovelTXT = "THE LIGHTHOUSE\n\nBy Clara Vance\n\nCHAPTER I.\n\nIt was a cold morning by the harbor.\n\nChapter 2: The Ridge\n\nThe lantern burned bright against the mist.\n"

func TestPlainTextBook_ManifestChapterSearchAndPart(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("novels/the-lighthouse.txt", []byte(sampleNovelTXT))
	h.write("notes/readme.md", []byte("# Notes\n\nNot a txt book.\n"))

	m := h.manifest("novels/the-lighthouse.txt")
	if m.Metadata.Title != "the-lighthouse" {
		t.Errorf("title = %q, want the-lighthouse", m.Metadata.Title)
	}
	if m.Layout != "reflowable" || m.HasCover || m.Cover != "" || m.Unreadable != nil {
		t.Errorf("unexpected manifest fields: layout=%q hasCover=%v cover=%q unreadable=%+v",
			m.Layout, m.HasCover, m.Cover, m.Unreadable)
	}
	if len(m.Spine) != 3 {
		t.Fatalf("len(Spine) = %d, want 3: %+v", len(m.Spine), m.Spine)
	}
	for i, s := range m.Spine {
		if s.MediaType != "text/plain" || !s.Linear || s.Size <= 0 {
			t.Errorf("spine[%d] = %+v", i, s)
		}
	}
	if len(m.Contents) != 3 || m.Contents[0].Title != "THE LIGHTHOUSE" || m.Contents[1].Title != "CHAPTER I." || m.Contents[2].Title != "Chapter 2: The Ridge" {
		t.Errorf("contents = %+v", m.Contents)
	}

	// Stream chapter 1 and verify NDJSON framing and blocks.
	w := h.get("chapter", "path", "novels/the-lighthouse.txt", "index", "1")
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "application/x-ndjson" {
		t.Fatalf("chapter 1 = %d %v", w.Code, w.Header())
	}
	type blockLine struct {
		Type   string `json:"type"`
		Format string `json:"format"`
		Runs   []struct {
			Text string `json:"text"`
		} `json:"runs"`
	}
	var lines []blockLine
	sc := bufio.NewScanner(w.Body)
	for sc.Scan() {
		var l blockLine
		if err := json.Unmarshal(sc.Bytes(), &l); err != nil {
			t.Fatalf("line %d: %v", len(lines), err)
		}
		lines = append(lines, l)
	}
	if len(lines) != 4 || lines[0].Type != "meta" || lines[0].Format != "txt" ||
		lines[1].Type != "heading" || lines[1].Runs[0].Text != "CHAPTER I." ||
		lines[2].Type != "paragraph" || lines[2].Runs[0].Text != "It was a cold morning by the harbor." ||
		lines[3].Type != "end" {
		t.Fatalf("unexpected chapter 1 stream: %+v", lines)
	}

	// Out-of-bounds chapter returns 404.
	if w := h.get("chapter", "path", "novels/the-lighthouse.txt", "index", "3"); w.Code != http.StatusNotFound {
		t.Errorf("out-of-bounds chapter = %d %s, want 404", w.Code, w.Body.String())
	}

	// Plain-text books have no embedded images.
	if w := h.get("part", "path", "novels/the-lighthouse.txt", "part", "cover.png"); w.Code != http.StatusNotFound {
		t.Errorf("part on txt = %d %s, want 404", w.Code, w.Body.String())
	}

	// Search inside the plain-text book works across chapters with chapter titles.
	res := h.search("novels/the-lighthouse.txt", "lantern", "")
	if len(res.Hits) != 1 || res.Hits[0].Locator.Spine != 2 || res.Hits[0].Chapter != "Chapter 2: The Ridge" {
		t.Fatalf("search hits = %+v, want 1 hit in spine 2 under Chapter 2: The Ridge", res.Hits)
	}

	// Non-.txt text files (like .md) are still rejected with 400.
	if w := h.get("manifest", "path", "notes/readme.md"); w.Code != http.StatusBadRequest {
		t.Errorf("manifest on .md = %d %s, want 400", w.Code, w.Body.String())
	}
}

func TestPlainTextBook_AccessChecks(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("shared/novel.txt", []byte(sampleNovelTXT))
	h.write("private/diary.txt", []byte(sampleNovelTXT))

	check := func(path string, want int) {
		t.Helper()
		for _, tc := range []struct {
			route string
			query []string
		}{
			{"manifest", []string{"path", path}},
			{"chapter", []string{"path", path, "index", "0"}},
			{"search", []string{"path", path, "q", "harbor"}},
		} {
			if w := h.get(tc.route, tc.query...); w.Code != want {
				t.Errorf("%s %s = %d %s, want %d", tc.route, path, w.Code, w.Body.String(), want)
			}
		}
	}

	// A Books-only account without Files must not read arbitrary .txt files.
	h.principal = h.user("books-only", "shared", authutil.AppBooks)
	check("shared/novel.txt", http.StatusNotFound)
	check("private/diary.txt", http.StatusNotFound)

	// An account with Files and read access on shared/ reads shared/novel.txt
	// but not private/diary.txt.
	h.principal = h.user("filer", "shared", authutil.AppFiles, authutil.AppBooks)
	check("shared/novel.txt", http.StatusOK)
	check("private/diary.txt", http.StatusNotFound)
}

func TestPlainTextBook_ExcludedFromLibraryAndShownInContinueReading(t *testing.T) {
	t.Parallel()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	ctx := context.Background()

	if err := store.Files.Write(ctx, "library/small.epub", strings.NewReader(string(smallEPUB(t, ""))), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := store.Files.Write(ctx, "novels/the-lighthouse.txt", strings.NewReader(sampleNovelTXT), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	founder := testkit.CreateUser(t, database, "founder")
	principal := accessutil.Principal{UserID: founder.ID, IsAdmin: true}
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:    database,
			IOSemaphore: iosemutil.New(),
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
		testkit.WithRouter(reading.NewRouter(reading.Deps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)

	listBookPaths := func() []string {
		t.Helper()
		w := testkit.DoGet(engine, "/api/v1/books")
		var listed []books.BookJSON
		if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil {
			t.Fatalf("GET /books = %d %s: %v", w.Code, w.Body.String(), err)
		}
		paths := make([]string, 0, len(listed))
		for _, b := range listed {
			paths = append(paths, b.RelPath)
		}
		return paths
	}

	// Before backfill: only the EPUB is listed, never the .txt.
	if got := listBookPaths(); len(got) != 1 || got[0] != "library/small.epub" {
		t.Fatalf("before backfill GET /books = %v, want [library/small.epub]", got)
	}

	// After backfill: still only the EPUB is listed, never the .txt.
	if _, err := books.BackfillDevice(ctx, database.Db, store.Files, ""); err != nil {
		t.Fatal(err)
	}
	if got := listBookPaths(); len(got) != 1 || got[0] != "library/small.epub" {
		t.Fatalf("after backfill GET /books = %v, want [library/small.epub]", got)
	}

	// Saving reading state for the .txt puts it on Continue reading
	// (GET /api/v1/reading/recent) while keeping it out of GET /api/v1/books.
	saveBody := `{"relPath":"novels/the-lighthouse.txt","locator":"{\"chapter\":1,\"block\":0,\"offset\":0}","progress":0.35,"deviceName":"Laptop"}`
	if w := testkit.DoJSON(engine, http.MethodPut, "/api/v1/reading", saveBody); w.Code != http.StatusOK {
		t.Fatalf("PUT /reading = %d %s, want 200", w.Code, w.Body.String())
	}

	if got := listBookPaths(); len(got) != 1 || got[0] != "library/small.epub" {
		t.Fatalf("after saving reading state GET /books = %v, want [library/small.epub]", got)
	}

	w := testkit.DoGet(engine, "/api/v1/reading/recent")
	var recent []reading.Recent
	if err := json.Unmarshal(w.Body.Bytes(), &recent); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /reading/recent = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if len(recent) != 1 || recent[0].RelPath != "novels/the-lighthouse.txt" || recent[0].Progress != 0.35 {
		t.Fatalf("recent = %+v, want novels/the-lighthouse.txt at progress 0.35", recent)
	}

	// Marking finished takes the .txt off Continue reading.
	finishBody := `{"relPath":"novels/the-lighthouse.txt","finished":true}`
	if w := testkit.DoJSON(engine, http.MethodPut, "/api/v1/reading/finished", finishBody); w.Code != http.StatusOK {
		t.Fatalf("PUT /reading/finished = %d %s, want 200", w.Code, w.Body.String())
	}
	w = testkit.DoGet(engine, "/api/v1/reading/recent")
	if err := json.Unmarshal(w.Body.Bytes(), &recent); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /reading/recent after finish = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if len(recent) != 0 {
		t.Fatalf("recent after finish = %+v, want empty", recent)
	}
}
