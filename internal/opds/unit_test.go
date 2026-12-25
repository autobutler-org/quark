package opds

// cspell:ignore mobipocket fictionbook comicbook Atuan Earthsea OEBPS

import (
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
)

func TestIsPrivateClientIP(t *testing.T) {
	allowed := []string{
		"127.0.0.1",
		"::1",
		"10.1.2.3",
		"172.16.5.4",
		"192.168.1.42",
		"169.254.1.2",
		"fe80::1",
		"100.64.0.1",
		"100.127.255.254",
		"fd7a:115c:a1e0::1",
		"fc00::1",
		"::ffff:192.168.1.10",
	}
	for _, ip := range allowed {
		if !isPrivateClientIP(ip) {
			t.Errorf("isPrivateClientIP(%q) = false, want true", ip)
		}
	}

	denied := []string{
		"",
		"not-an-ip",
		"8.8.8.8",
		"1.1.1.1",
		"203.0.113.10",
		"100.63.255.255",
		"100.128.0.1",
		"2001:4860:4860::8888",
	}
	for _, ip := range denied {
		if isPrivateClientIP(ip) {
			t.Errorf("isPrivateClientIP(%q) = true, want false", ip)
		}
	}
}

func TestStreamLimiterCap(t *testing.T) {
	lim := newStreamLimiter(maxStreamsPerUser)
	releases := make([]func(), 0, maxStreamsPerUser)
	for i := range maxStreamsPerUser {
		rel, ok := lim.acquire(42)
		if !ok {
			t.Fatalf("acquire %d failed, want ok", i)
		}
		releases = append(releases, rel)
	}
	// 5th concurrent stream for the same user is refused.
	if _, ok := lim.acquire(42); ok {
		t.Fatal("5th acquire for user 42 succeeded, want false")
	}
	// A different account still gets its own slots.
	otherRel, ok := lim.acquire(99)
	if !ok {
		t.Fatal("acquire for another user failed")
	}
	otherRel()

	// Releasing one slot frees capacity; double release is idempotent.
	releases[0]()
	releases[0]()
	rel, ok := lim.acquire(42)
	if !ok {
		t.Fatal("acquire after release failed")
	}
	rel()
	for _, r := range releases[1:] {
		r()
	}
}

func TestMIMETypeForBook(t *testing.T) {
	cases := []struct {
		format books.Format
		path   string
		want   string
	}{
		{books.FormatEPUB, "a.epub", "application/epub+zip"},
		{books.FormatPDF, "a.pdf", "application/pdf"},
		{books.FormatFB2, "a.fb2", "application/x-fictionbook+xml"},
		{books.FormatFB2, "a.fbz", "application/x-zip-compressed-fb2"},
		{books.FormatFB2, "a.fb2.zip", "application/x-zip-compressed-fb2"},
		{books.FormatMOBI, "a.mobi", "application/x-mobipocket-ebook"},
		{books.FormatAZW3, "a.azw3", "application/vnd.amazon.mobi8-ebook"},
		{books.FormatCBZ, "a.cbz", "application/vnd.comicbook+zip"},
		{books.FormatCBR, "a.cbr", "application/vnd.comicbook-rar"},
		{books.FormatCB7, "a.cb7", "application/x-cb7"},
		{books.FormatCBT, "a.cbt", "application/x-cbt"},
	}
	for _, tc := range cases {
		if got := MIMETypeForBook(tc.format, tc.path); got != tc.want {
			t.Errorf("MIMETypeForBook(%q, %q) = %q, want %q", tc.format, tc.path, got, tc.want)
		}
	}
}

func TestPaginateSlice(t *testing.T) {
	items := make([]int, 55)
	for i := range items {
		items[i] = i + 1
	}

	page1, next1, err := paginateSlice(items, "", 50)
	if err != nil {
		t.Fatalf("page1 err = %v", err)
	}
	if len(page1) != 50 || page1[0] != 1 || page1[49] != 50 || next1 == "" {
		t.Fatalf("page1 = len %d next=%q", len(page1), next1)
	}

	page2, next2, err := paginateSlice(items, next1, 50)
	if err != nil {
		t.Fatalf("page2 err = %v", err)
	}
	if len(page2) != 5 || page2[0] != 51 || page2[4] != 55 || next2 != "" {
		t.Fatalf("page2 = %v next=%q", page2, next2)
	}

	// Exact boundary produces no trailing next cursor.
	exact, nextExact, err := paginateSlice(items[:50], "", 50)
	if err != nil || len(exact) != 50 || nextExact != "" {
		t.Fatalf("exact page = len %d next=%q err=%v", len(exact), nextExact, err)
	}

	// Offset past the end returns an empty page rather than panicking.
	past, nextPast, err := paginateSlice(items, encodeOffsetCursor(500), 50)
	if err != nil || len(past) != 0 || nextPast != "" {
		t.Fatalf("past end = len %d next=%q err=%v", len(past), nextPast, err)
	}

	// Malformed or zero/negative cursors fail with books.ErrInvalidCursor.
	for _, bad := range []string{"!!!", "not-a-cursor", encodeOffsetCursor(0), encodeOffsetCursor(-5)} {
		if _, _, err := paginateSlice(items, bad, 50); !errors.Is(err, books.ErrInvalidCursor) {
			t.Errorf("paginateSlice(%q) err = %v, want ErrInvalidCursor", bad, err)
		}
	}
}

func TestPrefersOPDS2(t *testing.T) {
	cases := []struct {
		accept string
		want   bool
	}{
		{"", false},
		{"*/*", false},
		{"application/*", false},
		{"application/atom+xml", false},
		{"application/atom+xml;profile=opds-catalog;kind=navigation", false},
		{"text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", false},
		{"application/opds+json", true},
		{"application/opds+json; charset=utf-8", true},
		{"application/opds+json, application/atom+xml;q=0.9, */*;q=0.8", true},
		{"application/atom+xml;q=0.5, application/opds+json;q=0.9", true},
		{"application/atom+xml, application/opds+json;q=0.8", false},
		{"application/atom+xml, application/opds+json", false},
		{"application/opds+json, application/atom+xml", true},
		{"application/opds+json;q=0", false},
		{"application/opds+json;q=1.5", false},
	}
	for _, tc := range cases {
		if got := prefersOPDS2(tc.accept); got != tc.want {
			t.Errorf("prefersOPDS2(%q) = %v, want %v", tc.accept, got, tc.want)
		}
	}
}

func TestOPDS2CursorChainAndValidation(t *testing.T) {
	p1, err := decodeOPDS2Cursor("")
	if err != nil || p1.Page != 1 || p1.Cur != "" {
		t.Fatalf("page 1 cursor = %+v, err = %v", p1, err)
	}
	if _, hasPrev := p1.prevCursorParam(); hasPrev {
		t.Fatal("page 1 should have no previous cursor")
	}

	c2Raw := p1.nextCursorParam("k1")
	p2, err := decodeOPDS2Cursor(c2Raw)
	if err != nil || p2.Page != 2 || p2.Cur != "k1" {
		t.Fatalf("page 2 cursor = %+v, err = %v", p2, err)
	}
	if prevParam, hasPrev := p2.prevCursorParam(); !hasPrev || prevParam != "" {
		t.Fatalf("page 2 prev = (%q, %v), want (\"\", true)", prevParam, hasPrev)
	}

	c3Raw := p2.nextCursorParam("k2")
	p3, err := decodeOPDS2Cursor(c3Raw)
	if err != nil || p3.Page != 3 || p3.Cur != "k2" {
		t.Fatalf("page 3 cursor = %+v, err = %v", p3, err)
	}
	if prevParam, hasPrev := p3.prevCursorParam(); !hasPrev || prevParam != c2Raw {
		t.Fatalf("page 3 prev = (%q, %v), want (%q, true)", prevParam, hasPrev, c2Raw)
	}

	// History stays bounded even across 25 pages.
	cur := p1
	for i := 1; i <= 25; i++ {
		nextRaw := cur.nextCursorParam("k")
		cur, err = decodeOPDS2Cursor(nextRaw)
		if err != nil {
			t.Fatalf("step %d err = %v", i, err)
		}
		if len(cur.Prev) > maxOPDS2CursorHistory {
			t.Fatalf("history len = %d, exceeds %d", len(cur.Prev), maxOPDS2CursorHistory)
		}
	}

	// Malformed v2 cursors fail with books.ErrInvalidCursor.
	badV2 := []string{
		"not-base64!!!",
		encodeOPDS2Cursor(opds2Cursor{Cur: "", Page: 2}),
		encodeOPDS2Cursor(opds2Cursor{Cur: "k1", Page: 1}),
		encodeOPDS2Cursor(opds2Cursor{Cur: "k2", Prev: []string{"k1", ""}, Page: 3}),
	}
	for _, bad := range badV2 {
		if _, err := decodeOPDS2Cursor(bad); !errors.Is(err, books.ErrInvalidCursor) {
			t.Errorf("decodeOPDS2Cursor(%q) err = %v, want ErrInvalidCursor", bad, err)
		}
	}
}

func TestBookToOPDS2Publication(t *testing.T) {
	mod := time.Date(2026, 5, 1, 12, 30, 0, 0, time.UTC)
	pub := bookToOPDS2Publication(books.LibraryBook{
		Book: books.Book{
			ID:          42,
			RelPath:     "users/alice/Books/The Tombs of Atuan.epub",
			Format:      books.FormatEPUB,
			Title:       "The Tombs of Atuan",
			Authors:     []string{"Ursula K. Le Guin"},
			Series:      "Earthsea",
			SeriesIndex: 2,
			Language:    "en",
			Publisher:   "Quark Press",
			Description: "Second book of Earthsea.",
			PageCount:   224,
			Cover:       books.Cover{Kind: books.CoverPackage, Path: "OEBPS/cover.jpg"},
			ModTime:     mod,
		},
	})

	if pub.Metadata.Type != "http://schema.org/Book" {
		t.Errorf("@type = %q", pub.Metadata.Type)
	}
	if pub.Metadata.Identifier != "urn:quark:book:42" {
		t.Errorf("identifier = %q", pub.Metadata.Identifier)
	}
	if pub.Metadata.Title != "The Tombs of Atuan" || pub.Metadata.NumberOfPages != 224 {
		t.Errorf("metadata = %+v", pub.Metadata)
	}
	if pub.Metadata.BelongsTo == nil || pub.Metadata.BelongsTo.Series == nil ||
		pub.Metadata.BelongsTo.Series.Name != "Earthsea" ||
		pub.Metadata.BelongsTo.Series.Position == nil || *pub.Metadata.BelongsTo.Series.Position != 2 {
		t.Fatalf("belongsTo = %+v", pub.Metadata.BelongsTo)
	}
	if len(pub.Images) != 2 {
		t.Fatalf("images = %+v, want cover and thumbnail", pub.Images)
	}
	if len(pub.Links) != 1 || pub.Links[0].Rel != relAcquisition || pub.Links[0].Type != "application/epub+zip" {
		t.Fatalf("links = %+v", pub.Links)
	}
}
