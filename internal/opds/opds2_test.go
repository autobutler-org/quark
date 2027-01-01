package opds_test

// cspell:ignore Earthsea earthsea epubs Readium

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/opds"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

type parsedOPDS2Feed struct {
	Metadata     parsedOPDS2FeedMetadata `json:"metadata"`
	Links        []parsedOPDS2Link       `json:"links"`
	Navigation   []parsedOPDS2Link       `json:"navigation"`
	Publications []parsedOPDS2Pub        `json:"publications"`
}

type parsedOPDS2FeedMetadata struct {
	Title         string `json:"title"`
	Subtitle      string `json:"subtitle"`
	Modified      string `json:"modified"`
	NumberOfItems *int   `json:"numberOfItems"`
	ItemsPerPage  int    `json:"itemsPerPage"`
	CurrentPage   int    `json:"currentPage"`
}

type parsedOPDS2Link struct {
	Rel        string            `json:"rel"`
	Href       string            `json:"href"`
	Type       string            `json:"type"`
	Title      string            `json:"title"`
	Templated  bool              `json:"templated"`
	Properties *parsedOPDS2Props `json:"properties"`
}

type parsedOPDS2Props struct {
	NumberOfItems *int `json:"numberOfItems"`
}

type parsedOPDS2Pub struct {
	Metadata parsedOPDS2PubMetadata `json:"metadata"`
	Links    []parsedOPDS2Link      `json:"links"`
	Images   []parsedOPDS2Link      `json:"images"`
}

type parsedOPDS2PubMetadata struct {
	Type          string                `json:"@type"`
	Title         string                `json:"title"`
	Identifier    string                `json:"identifier"`
	Modified      string                `json:"modified"`
	Author        []string              `json:"author"`
	Publisher     string                `json:"publisher"`
	Language      string                `json:"language"`
	NumberOfPages int                   `json:"numberOfPages"`
	BelongsTo     *parsedOPDS2BelongsTo `json:"belongsTo"`
	Description   string                `json:"description"`
}

type parsedOPDS2BelongsTo struct {
	Series *parsedOPDS2Series `json:"series"`
}

type parsedOPDS2Series struct {
	Name     string   `json:"name"`
	Position *float64 `json:"position"`
}

func decodeOPDS2Feed(t *testing.T, w *httptest.ResponseRecorder) parsedOPDS2Feed {
	t.Helper()
	if ct := w.Header().Get("Content-Type"); ct != "application/opds+json; charset=utf-8" {
		t.Fatalf("Content-Type = %q, want application/opds+json; charset=utf-8", ct)
	}
	if cc := w.Header().Get("Cache-Control"); cc != "private, no-store" {
		t.Fatalf("Cache-Control = %q, want private, no-store", cc)
	}
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("X-Content-Type-Options = %q, want nosniff", got)
	}
	var feed parsedOPDS2Feed
	if err := json.Unmarshal(w.Body.Bytes(), &feed); err != nil {
		t.Fatalf("invalid OPDS 2.0 JSON (%v): %s", err, w.Body.String())
	}
	if _, err := time.Parse(time.RFC3339, feed.Metadata.Modified); err != nil {
		t.Fatalf("metadata.modified %q is not RFC3339: %v", feed.Metadata.Modified, err)
	}
	// Every OPDS 2.0 feed must carry self, start (/opds/v2), and templated search.
	startLink, ok := findOPDS2Link(feed.Links, "start")
	if !ok || startLink.Href != "/opds/v2" || startLink.Type != "application/opds+json" {
		t.Fatalf("start link = %+v, ok=%v", startLink, ok)
	}
	selfLink, ok := findOPDS2Link(feed.Links, "self")
	if !ok || selfLink.Href == "" || selfLink.Type != "application/opds+json" {
		t.Fatalf("self link = %+v, ok=%v", selfLink, ok)
	}
	searchLink, ok := findOPDS2Link(feed.Links, "search")
	if !ok || searchLink.Href != "/opds/v2/search{?q}" || searchLink.Type != "application/opds+json" || !searchLink.Templated {
		t.Fatalf("search link = %+v, ok=%v", searchLink, ok)
	}
	return feed
}

func findOPDS2Link(links []parsedOPDS2Link, rel string) (parsedOPDS2Link, bool) {
	for _, l := range links {
		if l.Rel == rel {
			return l, true
		}
	}
	return parsedOPDS2Link{}, false
}

func findOPDS2NavByTitle(nav []parsedOPDS2Link, title string) (parsedOPDS2Link, bool) {
	for _, l := range nav {
		if l.Title == title {
			return l, true
		}
	}
	return parsedOPDS2Link{}, false
}

func TestOPDS2_AllNavigationAndPublicationFeeds(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// Populate page_count on Alice's secret book so numberOfPages (> 0) is
	// exercised alongside books where page_count == 0.
	if _, err := f.database.Db.ExecContext(ctx, `UPDATE book_library SET page_count = 312 WHERE id = $1`, f.aliceBookID); err != nil {
		t.Fatalf("set page_count: %v", err)
	}

	// 1. Root navigation feed at /opds/v2 and /opds/v2/.
	for _, rootPath := range []string{"/opds/v2", "/opds/v2/"} {
		w := f.doOPDS(http.MethodGet, rootPath, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s status = %d, want 200", rootPath, w.Code)
		}
		root := decodeOPDS2Feed(t, w)
		if root.Metadata.Title != "Quark Books" {
			t.Fatalf("root title = %q", root.Metadata.Title)
		}
		if root.Metadata.NumberOfItems == nil || *root.Metadata.NumberOfItems != 7 {
			t.Fatalf("alice root numberOfItems = %v, want 7", root.Metadata.NumberOfItems)
		}
		wantNav := map[string]string{
			"Continue reading": "/opds/v2/continue",
			"Recently added":   "/opds/v2/recent",
			"All books":        "/opds/v2/all",
			"By author":        "/opds/v2/authors",
			"By series":        "/opds/v2/series",
			"My collections":   "/opds/v2/collections",
			"By format":        "/opds/v2/formats",
		}
		for title, wantHref := range wantNav {
			item, ok := findOPDS2NavByTitle(root.Navigation, title)
			if !ok || item.Href != wantHref || item.Type != "application/opds+json" {
				t.Errorf("root nav %q = %+v (ok=%v), want href=%q", title, item, ok, wantHref)
			}
		}
		// Navigation feeds omit publications.
		var raw map[string]json.RawMessage
		if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
			t.Fatal(err)
		}
		if _, hasPubs := raw["publications"]; hasPubs {
			t.Errorf("navigation feed %s should not emit publications field", rootPath)
		}
	}

	// Bob has 0 collections, so Bob's /opds/v2 root omits My collections.
	w := f.doOPDS(http.MethodGet, "/opds/v2", "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("bob GET /opds/v2 = %d", w.Code)
	}
	bobRoot := decodeOPDS2Feed(t, w)
	if _, ok := findOPDS2NavByTitle(bobRoot.Navigation, "My collections"); ok {
		t.Errorf("bob /opds/v2 root should omit My collections when bob has 0 collections")
	}

	// 2. Continue reading (/opds/v2/continue).
	w = f.doOPDS(http.MethodGet, "/opds/v2/continue", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/continue = %d", w.Code)
	}
	cont := decodeOPDS2Feed(t, w)
	if len(cont.Publications) != 1 || cont.Publications[0].Metadata.Title != "Shared Classic" {
		t.Fatalf("continue publications = %+v, want [Shared Classic]", cont.Publications)
	}

	// 3. Recently added (/opds/v2/recent) & All books (/opds/v2/all).
	for _, feedPath := range []string{"/opds/v2/recent", "/opds/v2/all"} {
		w = f.doOPDS(http.MethodGet, feedPath, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("alice %s = %d", feedPath, w.Code)
		}
		feed := decodeOPDS2Feed(t, w)
		if len(feed.Publications) != 4 {
			t.Fatalf("alice %s publications = %d, want 4", feedPath, len(feed.Publications))
		}
		if feed.Metadata.NumberOfItems == nil || *feed.Metadata.NumberOfItems != 4 || feed.Metadata.CurrentPage != 1 || feed.Metadata.ItemsPerPage != 50 {
			t.Fatalf("%s metadata = %+v", feedPath, feed.Metadata)
		}
	}

	// Inspect full Readium Web Publication Manifest structure on Alice Secret Novel.
	w = f.doOPDS(http.MethodGet, "/opds/v2/all", "", "alice", f.aliceOPDSPass, nil)
	aliceAll := decodeOPDS2Feed(t, w)
	var secretPub *parsedOPDS2Pub
	var sharedPub *parsedOPDS2Pub
	for i := range aliceAll.Publications {
		p := &aliceAll.Publications[i]
		if p.Metadata.Identifier == fmt.Sprintf("urn:quark:book:%d", f.audiobookID) ||
			p.Metadata.Identifier == fmt.Sprintf("urn:quark:book:%d", f.bobBookID) {
			t.Fatalf("/opds/v2/all leaked unexpected book: %+v", p.Metadata)
		}
		switch p.Metadata.Title {
		case "Alice Secret Novel":
			secretPub = p
		case "Shared Classic":
			sharedPub = p
		}
	}
	if secretPub == nil || sharedPub == nil {
		t.Fatalf("missing expected publications in /opds/v2/all: %+v", aliceAll.Publications)
	}
	if secretPub.Metadata.Type != "http://schema.org/Book" ||
		secretPub.Metadata.Identifier != fmt.Sprintf("urn:quark:book:%d", f.aliceBookID) ||
		secretPub.Metadata.Language != "en" ||
		secretPub.Metadata.Publisher != "Quark Press" ||
		secretPub.Metadata.NumberOfPages != 312 ||
		secretPub.Metadata.Description != "A private book for Alice." ||
		len(secretPub.Metadata.Author) != 1 || secretPub.Metadata.Author[0] != "Ursula K. Le Guin" {
		t.Fatalf("secretPub metadata = %+v", secretPub.Metadata)
	}
	if _, err := time.Parse(time.RFC3339, secretPub.Metadata.Modified); err != nil {
		t.Fatalf("publication modified %q not RFC3339: %v", secretPub.Metadata.Modified, err)
	}
	if secretPub.Metadata.BelongsTo == nil || secretPub.Metadata.BelongsTo.Series == nil ||
		secretPub.Metadata.BelongsTo.Series.Name != "Earthsea" ||
		secretPub.Metadata.BelongsTo.Series.Position == nil || *secretPub.Metadata.BelongsTo.Series.Position != 2 {
		t.Fatalf("secretPub belongsTo = %+v", secretPub.Metadata.BelongsTo)
	}
	// Shared Classic has page_count == 0, no series, and no cover.
	if sharedPub.Metadata.NumberOfPages != 0 || sharedPub.Metadata.BelongsTo != nil || len(sharedPub.Images) != 0 {
		t.Fatalf("sharedPub expected no pages/series/images, got metadata=%+v images=%+v", sharedPub.Metadata, sharedPub.Images)
	}

	// Verify cover and thumbnail images links resolve to valid JPEGs.
	if len(secretPub.Images) != 2 {
		t.Fatalf("secretPub images = %+v, want 2 (cover + thumbnail)", secretPub.Images)
	}
	wantCoverPrefix := fmt.Sprintf("/opds/books/%d/cover", f.aliceBookID)
	wantThumbPrefix := fmt.Sprintf("/opds/books/%d/thumbnail", f.aliceBookID)
	if !strings.HasPrefix(secretPub.Images[0].Href, wantCoverPrefix) || secretPub.Images[0].Type != "image/jpeg" {
		t.Fatalf("cover image = %+v, want prefix %q", secretPub.Images[0], wantCoverPrefix)
	}
	if !strings.HasPrefix(secretPub.Images[1].Href, wantThumbPrefix) || secretPub.Images[1].Type != "image/jpeg" {
		t.Fatalf("thumbnail image = %+v, want prefix %q", secretPub.Images[1], wantThumbPrefix)
	}
	for _, img := range secretPub.Images {
		imgResp := f.doOPDS(http.MethodGet, img.Href, "", "alice", f.aliceOPDSPass, nil)
		if imgResp.Code != http.StatusOK || imgResp.Header().Get("Content-Type") != "image/jpeg" || !bytes.HasPrefix(imgResp.Body.Bytes(), []byte{0xff, 0xd8, 0xff}) {
			t.Fatalf("GET %s status=%d ct=%q", img.Href, imgResp.Code, imgResp.Header().Get("Content-Type"))
		}
	}

	// Verify acquisition download link streams the exact EPUB bytes.
	acqLink, ok := findOPDS2Link(secretPub.Links, "http://opds-spec.org/acquisition")
	wantDL := fmt.Sprintf("/opds/books/%d/download/alice-secret.epub", f.aliceBookID)
	if !ok || acqLink.Href != wantDL || acqLink.Type != "application/epub+zip" {
		t.Fatalf("acquisition link = %+v (ok=%v), want href=%q", acqLink, ok, wantDL)
	}
	dlResp := f.doOPDS(http.MethodGet, acqLink.Href, "", "alice", f.aliceOPDSPass, nil)
	if dlResp.Code != http.StatusOK || !bytes.Equal(dlResp.Body.Bytes(), f.aliceBookBytes) {
		t.Fatalf("GET %s status=%d len=%d, want %d", acqLink.Href, dlResp.Code, dlResp.Body.Len(), len(f.aliceBookBytes))
	}

	// 4. Authors index (/opds/v2/authors) and author books (/opds/v2/authors/:author).
	w = f.doOPDS(http.MethodGet, "/opds/v2/authors", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/authors = %d", w.Code)
	}
	authorsFeed := decodeOPDS2Feed(t, w)
	if len(authorsFeed.Navigation) != 2 {
		t.Fatalf("alice /opds/v2/authors = %+v, want 2 authors", authorsFeed.Navigation)
	}
	leGuinNav, ok := findOPDS2NavByTitle(authorsFeed.Navigation, "Ursula K. Le Guin")
	if !ok || leGuinNav.Properties == nil || leGuinNav.Properties.NumberOfItems == nil || *leGuinNav.Properties.NumberOfItems != 2 {
		t.Fatalf("Le Guin nav = %+v", leGuinNav)
	}
	w = f.doOPDS(http.MethodGet, leGuinNav.Href, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d", leGuinNav.Href, w.Code)
	}
	if got := len(decodeOPDS2Feed(t, w).Publications); got != 2 {
		t.Fatalf("Le Guin publications = %d, want 2", got)
	}

	// 5. Series index (/opds/v2/series) and series books (/opds/v2/series/:series).
	w = f.doOPDS(http.MethodGet, "/opds/v2/series", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/series = %d", w.Code)
	}
	seriesFeed := decodeOPDS2Feed(t, w)
	if len(seriesFeed.Navigation) != 1 {
		t.Fatalf("alice /opds/v2/series = %+v, want [Earthsea]", seriesFeed.Navigation)
	}
	earthseaNav := seriesFeed.Navigation[0]
	if earthseaNav.Title != "Earthsea" || earthseaNav.Properties == nil || earthseaNav.Properties.NumberOfItems == nil || *earthseaNav.Properties.NumberOfItems != 2 {
		t.Fatalf("Earthsea nav = %+v", earthseaNav)
	}
	w = f.doOPDS(http.MethodGet, earthseaNav.Href, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d", earthseaNav.Href, w.Code)
	}
	earthseaBooks := decodeOPDS2Feed(t, w)
	if len(earthseaBooks.Publications) != 2 ||
		earthseaBooks.Publications[0].Metadata.Title != "Wizard of Earthsea" ||
		*earthseaBooks.Publications[0].Metadata.BelongsTo.Series.Position != 1 ||
		earthseaBooks.Publications[1].Metadata.Title != "Alice Secret Novel" ||
		*earthseaBooks.Publications[1].Metadata.BelongsTo.Series.Position != 2 {
		t.Fatalf("Earthsea series order = %+v", earthseaBooks.Publications)
	}

	// 6. Collections index (/opds/v2/collections) and collection books (/opds/v2/collections/:id).
	w = f.doOPDS(http.MethodGet, "/opds/v2/collections", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/collections = %d", w.Code)
	}
	colsFeed := decodeOPDS2Feed(t, w)
	if len(colsFeed.Navigation) != 1 || colsFeed.Navigation[0].Title != "Alice Favorites" ||
		colsFeed.Navigation[0].Properties == nil || colsFeed.Navigation[0].Properties.NumberOfItems == nil ||
		*colsFeed.Navigation[0].Properties.NumberOfItems != 1 {
		t.Fatalf("alice /opds/v2/collections = %+v", colsFeed.Navigation)
	}
	w = f.doOPDS(http.MethodGet, colsFeed.Navigation[0].Href, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d", colsFeed.Navigation[0].Href, w.Code)
	}
	colBooks := decodeOPDS2Feed(t, w)
	if len(colBooks.Publications) != 1 || colBooks.Publications[0].Metadata.Title != "Alice Secret Novel" {
		t.Fatalf("collection publications = %+v, want [Alice Secret Novel]", colBooks.Publications)
	}
	for _, badCol := range []string{"/opds/v2/collections/0", "/opds/v2/collections/not-an-id", "/opds/v2/collections/999999"} {
		w = f.doOPDS(http.MethodGet, badCol, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusNotFound {
			t.Errorf("GET %s = %d, want 404", badCol, w.Code)
		}
	}

	// 7. Formats index (/opds/v2/formats) and format books (/opds/v2/formats/:format).
	w = f.doOPDS(http.MethodGet, "/opds/v2/formats", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/formats = %d", w.Code)
	}
	formatsFeed := decodeOPDS2Feed(t, w)
	if len(formatsFeed.Navigation) != 2 {
		t.Fatalf("alice /opds/v2/formats = %+v, want EPUB and PDF", formatsFeed.Navigation)
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2/formats/epub", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK || len(decodeOPDS2Feed(t, w).Publications) != 3 {
		t.Fatalf("alice /opds/v2/formats/epub status=%d", w.Code)
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2/formats/pdf", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/formats/pdf = %d", w.Code)
	}
	pdfFeed := decodeOPDS2Feed(t, w)
	if len(pdfFeed.Publications) != 1 || pdfFeed.Publications[0].Links[0].Type != "application/pdf" {
		t.Fatalf("alice pdf publications = %+v", pdfFeed.Publications)
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2/formats/audiobook", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("GET /opds/v2/formats/audiobook = %d, want 404", w.Code)
	}

	// 8. Search (/opds/v2/search?q=...).
	w = f.doOPDS(http.MethodGet, "/opds/v2/search?q=Secret", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("alice /opds/v2/search?q=Secret = %d", w.Code)
	}
	searchFeed := decodeOPDS2Feed(t, w)
	if searchFeed.Metadata.Title != "Search: Secret" || len(searchFeed.Publications) != 1 ||
		searchFeed.Publications[0].Metadata.Title != "Alice Secret Novel" {
		t.Fatalf("search feed = %+v", searchFeed)
	}

	// Empty search result emits `"publications": []` (non-null empty JSON array).
	w = f.doOPDS(http.MethodGet, "/opds/v2/search?q=NoSuchBookAnywhere", "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("empty search status = %d", w.Code)
	}
	emptySearch := decodeOPDS2Feed(t, w)
	if len(emptySearch.Publications) != 0 || !strings.Contains(w.Body.String(), `"publications":[]`) {
		t.Fatalf("empty search expected publications:[], body=%s", w.Body.String())
	}

	// Query exceeding maxSearchQueryLen (100 runes) returns 400 Bad Request.
	tooLong := strings.Repeat("a", 101)
	w = f.doOPDS(http.MethodGet, "/opds/v2/search?q="+tooLong, "", "alice", f.aliceOPDSPass, nil)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("overlong search status = %d, want 400", w.Code)
	}
}

func TestOPDS2_PaginationNextAndPrevious(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// Seed 105 extra Alice books (> 2 pages of 50, so 3 pages total) plus 3
	// private Bob books so forward (next) and backward (previous) links are
	// exercised across 3 pages.
	const extraAlice = 105
	now := time.Now().UTC()
	var collectionRefs []books.BookRef
	for i := 1; i <= extraAlice; i++ {
		relPath := fmt.Sprintf("users/alice/Books/v2-paged-%03d.epub", i)
		full := filepath.Join(f.storage.FilesPath, filepath.FromSlash(relPath))
		if err := os.WriteFile(full, []byte("epub-placeholder"), 0o644); err != nil {
			t.Fatalf("write %s: %v", relPath, err)
		}
		title := fmt.Sprintf("Paged Volume %03d", i)
		author := fmt.Sprintf("Paged Author %03d", i)
		series := fmt.Sprintf("Paged Series %03d", i)
		if err := f.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial:   "",
			RelPath:        relPath,
			Format:         string(books.FormatEPUB),
			Title:          title,
			SortTitle:      strings.ToLower(title),
			Authors:        fmt.Sprintf("[%q]", author),
			AuthorSort:     strings.ToLower(author),
			Series:         series,
			SeriesIndex:    1,
			Language:       "en",
			Identifiers:    "[]",
			CoverKind:      "",
			Size:           16,
			Mtime:          now.Add(time.Duration(i) * time.Second).Unix(),
			ScannerVersion: 2,
		}); err != nil {
			t.Fatalf("upsert paged book %d: %v", i, err)
		}
		collectionRefs = append(collectionRefs, books.BookRef{RelPath: relPath})
	}
	for i := 1; i <= 3; i++ {
		relPath := fmt.Sprintf("users/bob/Books/v2-bob-%03d.epub", i)
		if err := f.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial:   "",
			RelPath:        relPath,
			Format:         string(books.FormatEPUB),
			Title:          fmt.Sprintf("Paged Secret Bob %03d", i),
			SortTitle:      fmt.Sprintf("paged secret bob %03d", i),
			Authors:        `["Bob Paged Author"]`,
			AuthorSort:     "bob paged author",
			Series:         "Bob Paged Series",
			SeriesIndex:    1,
			Language:       "en",
			Identifiers:    "[]",
			CoverKind:      "",
			Size:           16,
			Mtime:          now.Unix(),
			ScannerVersion: 2,
		}); err != nil {
			t.Fatalf("upsert bob paged book %d: %v", i, err)
		}
	}

	aliceLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  f.database,
		Storage:   f.storage.Service,
		Principal: accessutil.Principal{UserID: f.alice.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := books.AddCollectionBooks(ctx, books.AddCollectionBooksParams{
		DB:       f.database.Db,
		Access:   aliceLoaded.Access,
		Registry: f.storage.Registry,
		ID:       f.aliceColID,
		Books:    collectionRefs,
	}); err != nil {
		t.Fatalf("AddCollectionBooks: %v", err)
	}

	extractKeys := func(feed parsedOPDS2Feed, navFeed bool) []string {
		if navFeed {
			keys := make([]string, 0, len(feed.Navigation))
			for _, n := range feed.Navigation {
				keys = append(keys, n.Href)
			}
			return keys
		}
		keys := make([]string, 0, len(feed.Publications))
		for _, p := range feed.Publications {
			keys = append(keys, p.Metadata.Identifier)
		}
		return keys
	}

	walkForwardAndBack := func(startPath string, navFeed bool, wantTotal int) {
		t.Helper()
		var pageFeeds []parsedOPDS2Feed
		var pageKeys [][]string
		seen := make(map[string]bool)

		nextURL := startPath
		for nextURL != "" {
			if len(pageFeeds) > 6 {
				t.Fatalf("%s exceeded 6 pages", startPath)
			}
			w := f.doOPDS(http.MethodGet, nextURL, "", "alice", f.aliceOPDSPass, nil)
			if w.Code != http.StatusOK {
				t.Fatalf("GET %s status = %d, want 200", nextURL, w.Code)
			}
			if strings.Contains(startPath, "q=") && strings.Contains(w.Body.String(), `\u0026`) {
				t.Fatalf("%s escaped '&' as \\u0026 in JSON links: %s", nextURL, w.Body.String())
			}
			feed := decodeOPDS2Feed(t, w)
			pageNum := len(pageFeeds) + 1
			if feed.Metadata.CurrentPage != pageNum || feed.Metadata.ItemsPerPage != 50 {
				t.Fatalf("%s page %d metadata = %+v", startPath, pageNum, feed.Metadata)
			}
			_, hasPrev := findOPDS2Link(feed.Links, "previous")
			if pageNum == 1 && hasPrev {
				t.Fatalf("%s page 1 must not emit previous link", startPath)
			}
			if pageNum > 1 && !hasPrev {
				t.Fatalf("%s page %d missing previous link", startPath, pageNum)
			}

			keys := extractKeys(feed, navFeed)
			if len(keys) == 0 || len(keys) > 50 {
				t.Fatalf("%s page %d items = %d, want 1..50", startPath, pageNum, len(keys))
			}
			for _, k := range keys {
				if strings.Contains(strings.ToLower(k), "bob") {
					t.Fatalf("%s leaked Bob item %q", startPath, k)
				}
				if seen[k] {
					t.Fatalf("%s duplicated item %q across pages", startPath, k)
				}
				seen[k] = true
			}
			pageFeeds = append(pageFeeds, feed)
			pageKeys = append(pageKeys, keys)

			if nl, ok := findOPDS2Link(feed.Links, "next"); ok {
				nextURL = nl.Href
			} else {
				nextURL = ""
			}
		}

		if len(pageFeeds) != 3 {
			t.Fatalf("%s walked %d pages, want 3", startPath, len(pageFeeds))
		}
		if len(seen) != wantTotal {
			t.Fatalf("%s collected %d items, want %d", startPath, len(seen), wantTotal)
		}

		// Now walk backward from page 3 -> page 2 -> page 1 using rel="previous".
		curFeed := pageFeeds[len(pageFeeds)-1]
		for idx := len(pageFeeds) - 2; idx >= 0; idx-- {
			prevLink, ok := findOPDS2Link(curFeed.Links, "previous")
			if !ok || prevLink.Type != "application/opds+json" {
				t.Fatalf("%s page %d missing valid previous link: %+v", startPath, idx+2, prevLink)
			}
			w := f.doOPDS(http.MethodGet, prevLink.Href, "", "alice", f.aliceOPDSPass, nil)
			if w.Code != http.StatusOK {
				t.Fatalf("GET previous %s status = %d, want 200", prevLink.Href, w.Code)
			}
			backFeed := decodeOPDS2Feed(t, w)
			if backFeed.Metadata.CurrentPage != idx+1 {
				t.Fatalf("%s backward currentPage = %d, want %d", startPath, backFeed.Metadata.CurrentPage, idx+1)
			}
			gotKeys := extractKeys(backFeed, navFeed)
			wantKeys := pageKeys[idx]
			if len(gotKeys) != len(wantKeys) {
				t.Fatalf("%s backward page %d len = %d, want %d", startPath, idx+1, len(gotKeys), len(wantKeys))
			}
			for i := range wantKeys {
				if gotKeys[i] != wantKeys[i] {
					t.Fatalf("%s backward page %d item[%d] = %q, want %q", startPath, idx+1, i, gotKeys[i], wantKeys[i])
				}
			}
			curFeed = backFeed
		}
		if _, hasPrev := findOPDS2Link(curFeed.Links, "previous"); hasPrev {
			t.Fatalf("%s page 1 reached via previous must not have a previous link", startPath)
		}
	}

	// 4 original non-audiobook Alice books + 105 extra = 109 total.
	walkForwardAndBack("/opds/v2/all", false, 109)
	walkForwardAndBack("/opds/v2/recent", false, 109)
	walkForwardAndBack("/opds/v2/search?q=Paged", false, extraAlice)
	// Authors: 2 original + 105 extra = 107.
	walkForwardAndBack("/opds/v2/authors", true, 107)
	// Series: 1 original + 105 extra = 106.
	walkForwardAndBack("/opds/v2/series", true, 106)
	// Collection books: 1 original non-audiobook + 105 extra = 106.
	walkForwardAndBack(fmt.Sprintf("/opds/v2/collections/%d", f.aliceColID), false, 106)

	// Invalid cursors return 400 Bad Request across all paginated v2 feeds.
	for _, bad := range []string{
		"/opds/v2/all?cursor=not-valid!!!",
		"/opds/v2/search?q=Paged&cursor=not-valid!!!",
		"/opds/v2/authors?cursor=not-valid!!!",
		"/opds/v2/series?cursor=not-valid!!!",
		"/opds/v2/collections?cursor=not-valid!!!",
		fmt.Sprintf("/opds/v2/collections/%d?cursor=not-valid!!!", f.aliceColID),
	} {
		w := f.doOPDS(http.MethodGet, bad, "", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusBadRequest {
			t.Errorf("GET %s status = %d, want 400", bad, w.Code)
		}
	}
}

func TestOPDS2_ContentNegotiationOnV1AndV2(t *testing.T) {
	f := newOPDSFixture(t)

	// 1. Existing /opds routes return OPDS 2.0 JSON when Accept explicitly
	// prefers application/opds+json.
	for _, accept := range []string{
		"application/opds+json",
		"application/opds+json; charset=utf-8",
		"application/opds+json, application/atom+xml;q=0.9, */*;q=0.8",
	} {
		for _, p := range []string{"/opds", "/opds/", "/opds/all", "/opds/authors", "/opds/search?q=Secret"} {
			w := f.doOPDS(http.MethodGet, p, "", "alice", f.aliceOPDSPass, map[string]string{"Accept": accept})
			if w.Code != http.StatusOK {
				t.Fatalf("GET %s (Accept: %s) status = %d", p, accept, w.Code)
			}
			_ = decodeOPDS2Feed(t, w)
		}
	}

	// 2. Existing /opds routes keep Atom 1.2 XML as the default for empty Accept,
	// */*, application/atom+xml, browser Accept headers, and lower-q opds+json.
	for _, accept := range []string{
		"",
		"*/*",
		"application/*",
		"application/atom+xml",
		"application/atom+xml;profile=opds-catalog;kind=navigation",
		"text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
		"application/atom+xml, application/opds+json;q=0.8",
	} {
		headers := map[string]string{}
		if accept != "" {
			headers["Accept"] = accept
		}
		w := f.doOPDS(http.MethodGet, "/opds", "", "alice", f.aliceOPDSPass, headers)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /opds (Accept: %q) status = %d", accept, w.Code)
		}
		if ct := w.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/atom+xml") {
			t.Fatalf("GET /opds (Accept: %q) Content-Type = %q, want Atom XML", accept, ct)
		}
		_ = decodeFeed(t, w)

		w = f.doOPDS(http.MethodGet, "/opds/all", "", "alice", f.aliceOPDSPass, headers)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /opds/all (Accept: %q) status = %d", accept, w.Code)
		}
		if ct := w.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/atom+xml") {
			t.Fatalf("GET /opds/all (Accept: %q) Content-Type = %q, want Atom XML", accept, ct)
		}
		_ = decodeFeed(t, w)
	}

	// 3. Dedicated /opds/v2 routes always serve OPDS 2.0 JSON regardless of Accept.
	for _, accept := range []string{"", "*/*", "application/atom+xml"} {
		headers := map[string]string{}
		if accept != "" {
			headers["Accept"] = accept
		}
		w := f.doOPDS(http.MethodGet, "/opds/v2/all", "", "alice", f.aliceOPDSPass, headers)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /opds/v2/all (Accept: %q) status = %d", accept, w.Code)
		}
		_ = decodeOPDS2Feed(t, w)
	}
}

func TestOPDS2_SecurityMiddlewareParityAndSearchLimiter(t *testing.T) {
	f := newOPDSFixture(t)
	ctx := context.Background()

	// 1. Public IP is refused with 403 and NO WWW-Authenticate header.
	for _, p := range []string{"/opds/v2", "/opds/v2/all", "/opds/v2/search?q=Earthsea"} {
		w := f.doOPDS(http.MethodGet, p, "203.0.113.9:1234", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusForbidden {
			t.Fatalf("public IP GET %s status = %d, want 403", p, w.Code)
		}
		if got := w.Header().Get("WWW-Authenticate"); got != "" {
			t.Fatalf("public IP GET %s leaked WWW-Authenticate = %q", p, got)
		}
	}

	// 2. Missing or non-device-password credentials return 401 + Basic challenge.
	w := f.doOPDS(http.MethodGet, "/opds/v2", "192.168.1.60:1234", "", "", nil)
	if w.Code != http.StatusUnauthorized || !strings.Contains(w.Header().Get("WWW-Authenticate"), `Basic realm="Quark Books"`) {
		t.Fatalf("unauthenticated /opds/v2 status=%d WWW-Authenticate=%q", w.Code, w.Header().Get("WWW-Authenticate"))
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2", "192.168.1.61:1234", "alice", "alice-pw", nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("raw password /opds/v2 status = %d, want 401", w.Code)
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2", "192.168.1.62:1234", "alice", dbtest.AuthKey("alice-pw"), nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("authKey /opds/v2 status = %d, want 401", w.Code)
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2", "192.168.1.63:1234", "", "", map[string]string{
		"Authorization": "Bearer " + f.aliceToken,
	})
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("Bearer token /opds/v2 status = %d, want 401", w.Code)
	}
	req := httptest.NewRequest(http.MethodGet, "/opds/v2", nil)
	req.RemoteAddr = "192.168.1.64:1234"
	req.AddCookie(testkit.SessionCookie(f.aliceToken))
	w = testkit.Serve(f.engine, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("session cookie /opds/v2 status = %d, want 401", w.Code)
	}

	// 3. Cross-account isolation on /opds/v2: Bob never sees Alice's private books,
	// authors, series, collections, or search matches.
	w = f.doOPDS(http.MethodGet, "/opds/v2/all", "", "bob", f.bobOPDSPass, nil)
	bobAll := decodeOPDS2Feed(t, w)
	if len(bobAll.Publications) != 2 {
		t.Fatalf("bob /opds/v2/all publications = %d, want 2", len(bobAll.Publications))
	}
	for _, pub := range bobAll.Publications {
		if strings.Contains(pub.Metadata.Title, "Alice") || strings.Contains(pub.Metadata.Title, "Earthsea") {
			t.Fatalf("bob /opds/v2/all leaked Alice book: %+v", pub.Metadata)
		}
	}
	w = f.doOPDS(http.MethodGet, "/opds/v2/search?q=Earthsea", "", "bob", f.bobOPDSPass, nil)
	if got := len(decodeOPDS2Feed(t, w).Publications); got != 0 {
		t.Fatalf("bob /opds/v2/search?q=Earthsea leaked %d results", got)
	}
	w = f.doOPDS(http.MethodGet, fmt.Sprintf("/opds/v2/collections/%d", f.aliceColID), "", "bob", f.bobOPDSPass, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("bob GET Alice /opds/v2/collections/%d = %d, want 404", f.aliceColID, w.Code)
	}

	// 4. SearchLimiter enforcement on /opds/v2/search.
	limitedEngine := gin.New()
	opds.Register(limitedEngine, opds.Deps{
		Database:      f.database,
		Storage:       f.storage.Service,
		VFSRegistry:   f.storage.Registry,
		BrowseLimiter: ratelimitutil.NewWithRate(1000, 1000),
		ProbeLimiter:  ratelimitutil.NewWithRate(1000, 1000),
		SearchLimiter: ratelimitutil.NewWithRate(0.01, 2),
	})
	doLimited := func(target string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, target, nil)
		r.RemoteAddr = "192.168.1.70:1234"
		r.SetBasicAuth("alice", f.aliceOPDSPass)
		return testkit.Serve(limitedEngine, r)
	}
	for i := range 2 {
		w = doLimited("/opds/v2/search?q=Earthsea")
		if w.Code != http.StatusOK {
			t.Fatalf("search %d within burst status = %d, want 200", i+1, w.Code)
		}
	}
	w = doLimited("/opds/v2/search?q=Earthsea")
	if w.Code != http.StatusTooManyRequests || w.Header().Get("Retry-After") == "" {
		t.Fatalf("search past burst status = %d Retry-After = %q, want 429 + Retry-After", w.Code, w.Header().Get("Retry-After"))
	}
	// Non-search browse endpoint remains unaffected by SearchLimiter.
	w = doLimited("/opds/v2/all")
	if w.Code != http.StatusOK {
		t.Fatalf("/opds/v2/all after SearchLimiter exhaustion status = %d, want 200", w.Code)
	}

	// 5. Removing AppBooks grant immediately refuses /opds/v2 with 403 Forbidden.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: f.database,
		Username: "alice",
		Apps:     []string{authutil.AppFiles},
	}); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"/opds/v2", "/opds/v2/all"} {
		w = f.doOPDS(http.MethodGet, p, "192.168.1.65:1234", "alice", f.aliceOPDSPass, nil)
		if w.Code != http.StatusForbidden {
			t.Fatalf("removed Books grant GET %s = %d, want 403", p, w.Code)
		}
	}
}
