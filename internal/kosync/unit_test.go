package kosync

// cspell:ignore DocFragment XPointer xpointer

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/reading"
)

func TestIsPrivateClientIP(t *testing.T) {
	allowed := []string{
		"127.0.0.1",
		"::1",
		"10.0.0.5",
		"172.16.12.3",
		"192.168.1.42",
		"169.254.1.2",
		"100.64.0.12",
		"100.127.255.254",
		"fd7a:115c:a1e0::1",
		"fe80::1",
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
		"1.1.1.1",
		"8.8.8.8",
		"203.0.113.10",
		"2606:4700:4700::1111",
		"::ffff:203.0.113.10",
	}
	for _, ip := range denied {
		if isPrivateClientIP(ip) {
			t.Errorf("isPrivateClientIP(%q) = true, want false", ip)
		}
	}
}

func TestIsValidDocument(t *testing.T) {
	valid := []string{
		"a",
		"d41d8cd98f00b204e9800998ecf8427e",
		"Book_ID_123",
		strings.Repeat("a", maxDocumentLen),
	}
	for _, doc := range valid {
		if !isValidDocument(doc) {
			t.Errorf("isValidDocument(%q) = false, want true", doc)
		}
	}
	invalid := []string{
		"",
		strings.Repeat("a", maxDocumentLen+1),
		"bad-dash",
		"bad.dot",
		"bad/slash",
		"bad space",
		"../etc/passwd",
	}
	for _, doc := range invalid {
		if isValidDocument(doc) {
			t.Errorf("isValidDocument(%q) = true, want false", doc)
		}
	}
}

func TestParseEPUBChapterHint(t *testing.T) {
	cases := []struct {
		in     string
		want   int
		wantOK bool
	}{
		{"/body/DocFragment[5]/body/div[1]/p[12]/text()[1].40", 4, true},
		{"/body/DocFragment[1]/body/p[1]", 0, true},
		{"/body/DocFragment[12]", 11, true},
		{"/body/DocFragment[0]/body", 0, false},
		{"/body/DocFragment[-1]/body", 0, false},
		{"/body/DocFragment[abc]/body", 0, false},
		{"/body/DocFragment[5]extra", 0, false},
		{"/body/div[1]/p[2]", 0, false},
		{"", 0, false},
	}
	for _, tc := range cases {
		got, ok := parseEPUBChapterHint(tc.in)
		if ok != tc.wantOK || got != tc.want {
			t.Errorf("parseEPUBChapterHint(%q) = (%d, %v), want (%d, %v)", tc.in, got, ok, tc.want, tc.wantOK)
		}
	}
}

func TestToQuarkPlaceAndBack(t *testing.T) {
	// PDF: 1-based page exact match and clamping.
	loc, pct := toQuarkPlace(books.FormatPDF, 100, "42", 0.42)
	if loc != `{"page":42,"y":0}` || pct != 0.42 {
		t.Fatalf("pdf toQuarkPlace = (%s, %v)", loc, pct)
	}
	locClamped, _ := toQuarkPlace(books.FormatPDF, 50, "99", 0.99)
	if locClamped != `{"page":50,"y":0}` {
		t.Fatalf("pdf clamped = %s, want page 50", locClamped)
	}
	locFallback, _ := toQuarkPlace(books.FormatPDF, 200, "not-a-page", 0.25)
	if locFallback != `{"page":50,"y":0}` {
		t.Fatalf("pdf fallback = %s, want page 50", locFallback)
	}
	prog, gotPct, dev, devID := toKOReaderProgress(books.FormatPDF, 100, db.ReadingState{
		Locator:    `{"page":42,"y":0.35}`,
		Progress:   0.42,
		DeviceName: "Dana's iPhone",
	}, nil)
	if prog != "42" || gotPct != 0.42 || dev != "Dana's iPhone" || devID != "quark" {
		t.Fatalf("pdf toKOReaderProgress = (%q, %v, %q, %q)", prog, gotPct, dev, devID)
	}

	// Comic: 1-based KOReader <-> 0-based Quark.
	loc, pct = toQuarkPlace(books.FormatCBZ, 20, "12", 0.6)
	if loc != `{"page":11}` || pct != 0.6 {
		t.Fatalf("comic toQuarkPlace = (%s, %v)", loc, pct)
	}
	prog, gotPct, _, _ = toKOReaderProgress(books.FormatCBZ, 20, db.ReadingState{
		Locator:  `{"page":0}`,
		Progress: 0.05,
	}, nil)
	if prog != "1" || gotPct != 0.05 {
		t.Fatalf("comic page 0 toKOReaderProgress = (%q, %v)", prog, gotPct)
	}

	// EPUB: percentage + chapterHint.
	loc, pct = toQuarkPlace(books.FormatEPUB, 0, "/body/DocFragment[5]/body/p[2]/text().10", 0.42351)
	var parsed percentageLocator
	if err := json.Unmarshal([]byte(loc), &parsed); err != nil {
		t.Fatalf("unmarshal epub loc %q: %v", loc, err)
	}
	if parsed.Progress != 0.4235 || parsed.ChapterHint == nil || *parsed.ChapterHint != 4 || pct != 0.42351 {
		t.Fatalf("epub parsed = %+v, pct=%v", parsed, pct)
	}

	// FB2: percentage without chapterHint.
	loc, _ = toQuarkPlace(books.FormatFB2, 0, "/body/DocFragment[5]/body/p[2]", 0.5)
	if loc != `{"progress":0.5}` {
		t.Fatalf("fb2 loc = %s, want {\"progress\":0.5}", loc)
	}

	// Reflowable Quark -> KOReader (no syncState): empty progress triggers GotoPercent.
	prog, gotPct, dev, devID = toKOReaderProgress(books.FormatEPUB, 0, db.ReadingState{
		Locator:    `{"chapter":3,"block":12,"offset":40}`,
		Progress:   0.33333,
		DeviceName: "",
	}, nil)
	if prog != "" || gotPct != 0.3333 || dev != "Quark" || devID != "quark" {
		t.Fatalf("reflowable quark->koreader = (%q, %v, %q, %q)", prog, gotPct, dev, devID)
	}

	// Reflowable KOReader -> KOReader (with syncState): exact XPointer and raw device echoed.
	prog, gotPct, dev, devID = toKOReaderProgress(books.FormatEPUB, 0, db.ReadingState{
		Locator:    `{"progress":0.4235,"chapterHint":4}`,
		Progress:   0.4235,
		DeviceName: "Kobo Clara",
	}, &db.KoreaderSyncState{
		Xpointer:  "/body/DocFragment[5]/body/p[2]/text().10",
		RawDevice: "Kobo_clara_hd",
		DeviceID:  "abc123",
	})
	if prog != "/body/DocFragment[5]/body/p[2]/text().10" || gotPct != 0.4235 || dev != "Kobo_clara_hd" || devID != "abc123" {
		t.Fatalf("reflowable koreader->koreader = (%q, %v, %q, %q)", prog, gotPct, dev, devID)
	}
}

func TestShouldGuardCloseEcho(t *testing.T) {
	quarkState := db.ReadingState{
		Locator:  `{"chapter":5,"block":18,"offset":42}`,
		Progress: 0.4235,
	}
	// First push within 0.5% is guarded.
	if !shouldGuardCloseEcho(books.FormatEPUB, quarkState, nil, "/body/DocFragment[6]/p[1]", 0.4233) {
		t.Fatal("expected first close-echo within 0.5% to be guarded")
	}
	// Repeat push with identical XPointer within 0.5% stays guarded.
	if !shouldGuardCloseEcho(books.FormatEPUB, quarkState, &db.KoreaderSyncState{Xpointer: "/body/DocFragment[6]/p[1]"}, "/body/DocFragment[6]/p[1]", 0.4233) {
		t.Fatal("expected repeat close-echo with same XPointer to be guarded")
	}
	// Pushing a DIFFERENT XPointer (reader turned a page) is NOT guarded.
	if shouldGuardCloseEcho(books.FormatEPUB, quarkState, &db.KoreaderSyncState{Xpointer: "/body/DocFragment[6]/p[1]"}, "/body/DocFragment[6]/p[9]", 0.4250) {
		t.Fatal("expected changed XPointer not to be guarded")
	}
	// Delta > 0.5% is NOT guarded even on first push.
	if shouldGuardCloseEcho(books.FormatEPUB, quarkState, nil, "/body/DocFragment[6]/p[9]", 0.4350) {
		t.Fatal("expected >0.5% progress move not to be guarded")
	}
	// Reaching 1.0 on an unfinished book is NOT guarded even within 0.5%.
	nearEnd := db.ReadingState{Locator: `{"chapter":9,"block":20,"offset":0}`, Progress: 0.997, Finished: false}
	if shouldGuardCloseEcho(books.FormatEPUB, nearEnd, nil, "/body/DocFragment[10]/p[99]", 1.0) {
		t.Fatal("expected reaching 1.0 on unfinished book not to be guarded")
	}
	// PDF and comic are never guarded.
	if shouldGuardCloseEcho(books.FormatPDF, db.ReadingState{Locator: `{"page":42,"y":0}`, Progress: 0.42}, nil, "42", 0.42) {
		t.Fatal("PDF must not be close-echo guarded")
	}
	// Non-exact percentage locator is not guarded.
	pctState := db.ReadingState{Locator: `{"progress":0.4235}`, Progress: 0.4235}
	if shouldGuardCloseEcho(books.FormatEPUB, pctState, nil, "/body/DocFragment[6]/p[1]", 0.4233) {
		t.Fatal("percentage-only locator must not be close-echo guarded")
	}
}

func TestFriendlyDeviceName(t *testing.T) {
	if got := friendlyDeviceName("Paperwhite", "KindlePaperwhite4"); got != "Paperwhite" {
		t.Fatalf("got %q, want Paperwhite", got)
	}
	if got := friendlyDeviceName("", "Kobo_clara_hd"); got != "Kobo_clara_hd" {
		t.Fatalf("got %q, want Kobo_clara_hd", got)
	}
	longName := strings.Repeat("é", 100) // 200 UTF-8 bytes
	clipped := friendlyDeviceName(longName, "")
	if len(clipped) > reading.MaxDeviceNameBytes || len(clipped) == 0 {
		t.Fatalf("clipped len = %d, want 1..%d", len(clipped), reading.MaxDeviceNameBytes)
	}
}
