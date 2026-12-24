package opds

// cspell:ignore mobipocket fictionbook comicbook

import (
	"errors"
	"testing"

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
