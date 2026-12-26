package feeds

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
	"unicode/utf16"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
	"golang.org/x/text/encoding/charmap"
)

func TestOPMLExportAndRoundTrip(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	ctx := context.Background()
	lookup := allowNames("feeds.example", "site.example")

	// Empty account exports valid OPML 2.0 and round-trips to zero items.
	var emptyBuf bytes.Buffer
	if err := ExportOPML(ExportOPMLParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		Writer:  &emptyBuf,
		Now:     func() time.Time { return time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC) },
	}); err != nil {
		t.Fatalf("empty ExportOPML: %v", err)
	}
	if !strings.Contains(emptyBuf.String(), `<?xml version="1.0" encoding="UTF-8"?>`) || !strings.Contains(emptyBuf.String(), `<opml version="2.0">`) {
		t.Fatalf("empty OPML = %s", emptyBuf.String())
	}
	emptyPrev, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: bytes.NewReader(emptyBuf.Bytes()), Lookup: lookup,
	})
	if err != nil || emptyPrev.Total != 0 || len(emptyPrev.Items) != 0 {
		t.Fatalf("empty round-trip = %+v %v", emptyPrev, err)
	}

	// Seed Bob with grouped, unfiled, and XML-special-character feeds, plus Carol's isolated feed.
	if _, err := Add(AddParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob,
		URL: "https://feeds.example/news.xml?a=1&token=bob-secret", Name: `News & "Opinion" <Daily>`, Folder: "News & Media", Lookup: lookup,
	}); err != nil {
		t.Fatal(err)
	}
	// Create a feed with SiteLink populated as well.
	if _, err := database.Queries.CreateFeedScheduled(ctx, createParamsForTest(bob, "https://feeds.example/eng.xml", "Go & Rust's <Blog>", "", "https://site.example/blog?x=1&y=2", "Engineering")); err != nil {
		t.Fatal(err)
	}
	if _, err := Add(AddParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob,
		URL: "https://feeds.example/unfiled.xml", Name: "Unfiled <Feed>", Folder: "", Lookup: lookup,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := Add(AddParams{
		Ctx: ctx, Queries: database.Queries, UserID: carol,
		URL: "https://feeds.example/carol-only.xml?token=carol-secret", Name: "Carol Private", Folder: "Secret", Lookup: lookup,
	}); err != nil {
		t.Fatal(err)
	}

	var out bytes.Buffer
	if err := ExportOPML(ExportOPMLParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		Writer:  &out,
		Now:     func() time.Time { return time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC) },
	}); err != nil {
		t.Fatalf("ExportOPML: %v", err)
	}
	xmlText := out.String()
	if strings.Contains(xmlText, "carol-only.xml") || strings.Contains(xmlText, "carol-secret") {
		t.Fatalf("export leaked Carol's feed: %s", xmlText)
	}
	if !strings.Contains(xmlText, "&amp;") || !strings.Contains(xmlText, "&lt;") {
		t.Fatalf("expected XML escaping in export: %s", xmlText)
	}

	// Parse exported XML structurally to confirm folder container and top-level unfiled feed.
	var doc opmlDocument
	if err := xml.Unmarshal(out.Bytes(), &doc); err != nil {
		t.Fatalf("invalid exported XML: %v\n%s", err, xmlText)
	}
	if doc.Version != "2.0" || len(doc.Body.Outlines) != 3 {
		t.Fatalf("unexpected exported OPML structure: %+v", doc)
	}
	if doc.Body.Outlines[0].Text != "Engineering" || len(doc.Body.Outlines[0].Outlines) != 1 || doc.Body.Outlines[0].Outlines[0].HTMLURL != "https://site.example/blog?x=1&y=2" {
		t.Fatalf("Engineering folder = %+v", doc.Body.Outlines[0])
	}
	if doc.Body.Outlines[1].Text != "News & Media" || doc.Body.Outlines[1].Outlines[0].Title != `News & "Opinion" <Daily>` {
		t.Fatalf("News folder = %+v", doc.Body.Outlines[1])
	}
	if doc.Body.Outlines[2].XMLURL != "https://feeds.example/unfiled.xml" || doc.Body.Outlines[2].Title != "Unfiled <Feed>" {
		t.Fatalf("unfiled outline = %+v", doc.Body.Outlines[2])
	}

	// Re-importing Bob's export into Bob skips all 3 as duplicates; importing into a third user creates exact round-trip copies.
	bobPreview, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: bytes.NewReader(out.Bytes()), Lookup: lookup,
	})
	if err != nil {
		t.Fatalf("bob re-import preview: %v", err)
	}
	if bobPreview.Total != 3 || bobPreview.Duplicates != 3 || bobPreview.ToAdd != 0 || bobPreview.Failed != 0 {
		t.Fatalf("bob re-import preview = %+v", bobPreview)
	}

	dave := newAccount(t, database, "dave")
	daveImport, err := ImportOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: dave, Reader: bytes.NewReader(out.Bytes()), Lookup: lookup, StaggerInterval: -1,
	})
	if err != nil {
		t.Fatalf("dave round-trip import: %v", err)
	}
	if daveImport.Total != 3 || daveImport.Added != 3 || daveImport.Duplicates != 0 || daveImport.Failed != 0 {
		t.Fatalf("dave round-trip import = %+v", daveImport)
	}
	listed, err := List(ListParams{Ctx: ctx, Queries: database.Queries, UserID: dave})
	if err != nil || len(listed.Feeds) != 3 {
		t.Fatalf("dave feeds = %+v %v", listed.Feeds, err)
	}
	var sawEng, sawNews, sawUnfiled bool
	for _, f := range listed.Feeds {
		switch f.Folder {
		case "Engineering":
			sawEng = f.Title == "Go & Rust's <Blog>" && f.SiteLink == "https://site.example/blog?x=1&y=2"
		case "News & Media":
			sawNews = f.Title == `News & "Opinion" <Daily>` && f.URL == "https://feeds.example/news.xml?a=1&token=bob-secret"
		case "":
			sawUnfiled = f.Title == "Unfiled <Feed>" && f.URL == "https://feeds.example/unfiled.xml"
		}
	}
	if !sawEng || !sawNews || !sawUnfiled {
		t.Fatalf("round-trip metadata mismatch: %+v", listed.Feeds)
	}
}

func TestOPMLParserFormatsEncodingsAndBounds(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	ctx := context.Background()
	lookup := allowNames("feeds.example", "site.example")

	// OPML 1.0 with lowercase xmlurl/htmlurl, nested folders, text fallback, and unescaped &.
	opml1 := `<?xml version="1.0" encoding="UTF-8"?>
<opml version="1.0">
  <head><title>Reader Export</title></head>
  <body>
    <outline text="Tech">
      <outline title="Languages">
        <outline text="Go">
          <outline text="Go Blog" type="rss" xmlurl="https://feeds.example/go?a=1&b=2" htmlurl="https://site.example/go" />
        </outline>
      </outline>
      <outline title="Only Text Fallback" xmlUrl="https://feeds.example/fallback.xml" />
    </outline>
    <outline text="` + strings.Repeat("LongFolder", 25) + `">
      <outline title="Deep" xmlUrl="https://feeds.example/deep.xml" />
    </outline>
    <outline text="Unfiled Feed" title="Unfiled Title" xmlUrl="https://feeds.example/top.xml" />
  </body>
</opml>`

	prev, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: strings.NewReader(opml1), Lookup: lookup,
	})
	if err != nil {
		t.Fatalf("opml1 preview: %v", err)
	}
	if prev.ToAdd != 4 || prev.Failed != 0 || len(prev.Items) != 4 {
		t.Fatalf("opml1 preview = %+v", prev)
	}
	if prev.Items[0].Folder != "Tech/Languages/Go" || prev.Items[0].URL != "https://feeds.example/go?a=1&b=2" || prev.Items[0].SiteLink != "https://site.example/go" {
		t.Fatalf("nested item = %+v", prev.Items[0])
	}
	if prev.Items[1].Folder != "Tech" || prev.Items[1].Title != "Only Text Fallback" {
		t.Fatalf("text fallback item = %+v", prev.Items[1])
	}
	if len([]rune(prev.Items[2].Folder)) != maxLabelLength {
		t.Fatalf("long folder len = %d, want %d", len([]rune(prev.Items[2].Folder)), maxLabelLength)
	}
	if prev.Items[3].Folder != "" || prev.Items[3].Title != "Unfiled Title" {
		t.Fatalf("unfiled item = %+v", prev.Items[3])
	}

	// UTF-8 BOM + UTF-16LE BOM + UTF-16BE BOM + ISO-8859-1 prolog encoding.
	utf8BOM := append([]byte{0xEF, 0xBB, 0xBF}, []byte(`<opml version="2.0"><head/><body><outline text="Café" xmlUrl="https://feeds.example/utf8.xml"/></body></opml>`)...)
	utf16Doc := `<?xml version="1.0" encoding="utf-16"?><opml version="2.0"><head/><body><outline text="Café" xmlUrl="https://feeds.example/utf16.xml"/></body></opml>`
	utf16LE := encodeUTF16(utf16Doc, true)
	utf16BE := encodeUTF16(utf16Doc, false)

	isoText := `<?xml version="1.0" encoding="ISO-8859-1"?><opml version="2.0"><head/><body><outline text="Café" xmlUrl="https://feeds.example/iso.xml"/></body></opml>`
	isoBytes, err := charmap.ISO8859_1.NewEncoder().Bytes([]byte(isoText))
	if err != nil {
		t.Fatal(err)
	}

	for name, data := range map[string][]byte{
		"utf8-bom":   utf8BOM,
		"utf16-le":   utf16LE,
		"utf16-be":   utf16BE,
		"iso-8859-1": isoBytes,
	} {
		res, pErr := PreviewOPML(OPMLImportParams{
			Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: bytes.NewReader(data), Lookup: lookup,
		})
		if pErr != nil || res.ToAdd != 1 || res.Items[0].Title != "Café" {
			t.Fatalf("%s preview = %+v err=%v", name, res, pErr)
		}
	}

	// Invalid OPML payloads return ErrInvalidOPML.
	for _, bad := range []string{
		"",
		"not xml at all",
		"<html><body><p>hi</p></body></html>",
		`<opml version="2.0"><head><title>No body</title></head></opml>`,
		`<opml version="2.0"><body><outline text="unclosed"`,
	} {
		if _, err := PreviewOPML(OPMLImportParams{
			Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: strings.NewReader(bad), Lookup: lookup,
		}); !errors.Is(err, ErrInvalidOPML) {
			t.Fatalf("bad OPML %q err = %v, want ErrInvalidOPML", bad, err)
		}
	}

	// Over 2 MiB returns ErrOPMLTooLarge.
	oversized := make([]byte, maxOPMLBytes+1)
	copy(oversized, `<opml version="2.0"><body>`)
	if _, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: bytes.NewReader(oversized), Lookup: lookup,
	}); !errors.Is(err, ErrOPMLTooLarge) {
		t.Fatalf("oversized err = %v, want ErrOPMLTooLarge", err)
	}

	// Over maxOPMLOutlines returns ErrOPMLTooManyOutlines.
	var many strings.Builder
	many.WriteString(`<opml version="2.0"><body>`)
	for i := range maxOPMLOutlines + 1 {
		fmt.Fprintf(&many, `<outline text="F%d" xmlUrl="https://feeds.example/%d.xml"/>`, i, i)
	}
	many.WriteString(`</body></opml>`)
	if _, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: strings.NewReader(many.String()), Lookup: lookup,
	}); !errors.Is(err, ErrOPMLTooManyOutlines) {
		t.Fatalf("too many outlines err = %v, want ErrOPMLTooManyOutlines", err)
	}
}

func TestOPML_SSRFValidationDuplicatesAndPartialFailure(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	ctx := context.Background()
	lookup := allowNames("public.example")

	const secretTok = "super-secret-feed-token"

	// Existing subscription for duplicate equivalence (:80 + uppercase host + #frag).
	if _, err := Add(AddParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob,
		URL: "http://public.example/existing.xml?token=" + secretTok, Name: "Existing", Lookup: lookup,
	}); err != nil {
		t.Fatal(err)
	}

	opml := `<opml version="2.0"><body>
		<outline text="Valid Public" xmlUrl="https://public.example/good.xml" htmlUrl="http://127.0.0.1/unsafe-site" />
		<outline text="Valid With Safe Site" xmlUrl="https://public.example/good2.xml" htmlUrl="https://public.example/blog" />
		<outline text="Existing Dup" xmlUrl="HTTP://PUBLIC.EXAMPLE:80/existing.xml?token=` + secretTok + `#frag" />
		<outline text="In-File Dup" xmlUrl="https://public.example/good.xml#section" />
		<outline text="Loopback v4" xmlUrl="http://127.0.0.1/feed?token=` + secretTok + `" />
		<outline text="Loopback v6" xmlUrl="http://[::1]/feed?token=` + secretTok + `" />
		<outline text="Private 10" xmlUrl="http://10.0.0.5/feed?token=` + secretTok + `" />
		<outline text="Private 192.168" xmlUrl="http://192.168.1.10/feed?token=` + secretTok + `" />
		<outline text="Private 172.16" xmlUrl="http://172.16.0.10/feed?token=` + secretTok + `" />
		<outline text="Link-local" xmlUrl="http://169.254.169.254/latest?token=` + secretTok + `" />
		<outline text="CGNAT" xmlUrl="http://100.64.0.1/feed?token=` + secretTok + `" />
		<outline text="Unspecified" xmlUrl="http://0.0.0.0/feed?token=` + secretTok + `" />
		<outline text="FTP Scheme" xmlUrl="ftp://public.example/feed?token=` + secretTok + `" />
		<outline text="File Scheme" xmlUrl="file:///etc/passwd?token=` + secretTok + `" />
		<outline text="JS Scheme" xmlUrl="javascript:alert(1)" />
		<outline text="Unresolved Host" xmlUrl="https://missing.invalid/feed?token=` + secretTok + `" />
		<outline text="Missing XML URL" type="rss" />
	</body></opml>`

	preview, err := PreviewOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: strings.NewReader(opml), Lookup: lookup,
	})
	if err != nil {
		t.Fatalf("PreviewOPML: %v", err)
	}
	if preview.Total != 17 || preview.ToAdd != 2 || preview.Duplicates != 2 || preview.Failed != 13 {
		t.Fatalf("preview counts = %+v", preview)
	}

	// Verify preview never modified the database (still only the 1 pre-existing feed).
	beforeImport, err := List(ListParams{Ctx: ctx, Queries: database.Queries, UserID: bob})
	if err != nil || len(beforeImport.Feeds) != 1 {
		t.Fatalf("preview mutated DB: %+v %v", beforeImport.Feeds, err)
	}

	// Verify no failed reason repeats a URL, IP, hostname, or secret token.
	for _, item := range preview.Items {
		if item.Status == OPMLStatusFailed {
			if item.Reason == "" || strings.Contains(item.Reason, secretTok) || strings.Contains(item.Reason, "://") || strings.Contains(item.Reason, "127.0.0.1") || strings.Contains(item.Reason, "missing.invalid") {
				t.Fatalf("unsafe failure reason on %q: %q", item.Title, item.Reason)
			}
		}
	}
	if preview.Items[0].SiteLink != "" || preview.Items[1].SiteLink != "https://public.example/blog" {
		t.Fatalf("htmlUrl sanitization failed: item0=%+v item1=%+v", preview.Items[0], preview.Items[1])
	}

	imported, err := ImportOPML(OPMLImportParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, Reader: strings.NewReader(opml), Lookup: lookup, StaggerInterval: -1,
	})
	if err != nil {
		t.Fatalf("ImportOPML: %v", err)
	}
	if imported.Total != 17 || imported.Added != 2 || imported.Duplicates != 2 || imported.Failed != 13 {
		t.Fatalf("import counts = %+v", imported)
	}
	if imported.Items[0].Status != OPMLStatusAdded || imported.Items[0].FeedID <= 0 {
		t.Fatalf("first imported item = %+v", imported.Items[0])
	}

	afterImport, err := List(ListParams{Ctx: ctx, Queries: database.Queries, UserID: bob})
	if err != nil || len(afterImport.Feeds) != 3 {
		t.Fatalf("afterImport feeds = %+v %v", afterImport.Feeds, err)
	}
}

func TestOPMLBulkImportStaggeringAndFirstSyncSafety(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	ctx := context.Background()

	const totalFeeds = 305
	var b strings.Builder
	b.WriteString(`<opml version="2.0"><body><outline text="Bulk">`)
	for i := range totalFeeds {
		fmt.Fprintf(&b, `<outline text="Feed %03d" xmlUrl="http://203.0.113.5/feed-%d.xml" />`, i, i)
	}
	b.WriteString(`</outline></body></opml>`)

	t0 := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	res, err := ImportOPML(OPMLImportParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		Reader:  strings.NewReader(b.String()),
		Now:     func() time.Time { return t0 },
	})
	if err != nil {
		t.Fatalf("bulk ImportOPML: %v", err)
	}
	if res.Total != totalFeeds || res.Added != totalFeeds || res.Duplicates != 0 || res.Failed != 0 {
		t.Fatalf("bulk result = %+v", res)
	}

	rows, err := database.Queries.ListFeeds(ctx, bob)
	if err != nil || len(rows) != totalFeeds {
		t.Fatalf("listed rows = %d err=%v", len(rows), err)
	}
	seenBatches := map[time.Duration]int{}
	for _, row := range rows {
		if row.LastFetchedAt.Valid {
			t.Fatalf("imported feed %d has non-nil last_fetched_at: %v", row.ID, row.LastFetchedAt.Time)
		}
		if !row.NextFetchAt.Valid {
			t.Fatalf("imported feed %d has nil next_fetch_at", row.ID)
		}
		offset := row.NextFetchAt.Time.UTC().Sub(t0)
		seenBatches[offset]++
	}
	if len(seenBatches) != 77 {
		t.Fatalf("expected 77 stagger batches for 305 feeds, got %d", len(seenBatches))
	}
	if seenBatches[0] != DefaultSyncConcurrency || seenBatches[10*time.Second] != DefaultSyncConcurrency || seenBatches[760*time.Second] != 1 {
		t.Fatalf("batch distribution mismatch: b0=%d b1=%d b76=%d", seenBatches[0], seenBatches[10*time.Second], seenBatches[760*time.Second])
	}

	// Set up SyncEngine at t0: only batch 0 (4 feeds) is due, and all record FirstSync: true.
	bus := eventbus.New()
	events, unsub := bus.Subscribe("opml-bulk-sync")
	defer unsub()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Bulk</title><item><guid>g1</guid><title>Item 1</title></item></channel></rss>`)
	}))
	t.Cleanup(srv.Close)

	now := t0
	engine := NewSyncEngine(SyncConfig{
		Database:   database,
		EventBus:   bus,
		PollJitter: -1,
		Fetcher: safeFetcher{
			dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
			},
			now: func() time.Time { return now },
		},
		Now: func() time.Time { return now },
	})

	sum0, err := engine.SyncDue(ctx)
	if err != nil {
		t.Fatalf("SyncDue at t0: %v", err)
	}
	if sum0.FeedsPolled != DefaultSyncConcurrency || sum0.NewEntries != DefaultSyncConcurrency {
		t.Fatalf("sum0 = %+v, want %d polled", sum0, DefaultSyncConcurrency)
	}
	for _, f := range sum0.Feeds {
		if !f.FirstSync {
			t.Fatalf("expected FirstSync=true on newly imported feed %+v", f)
		}
	}

	// Verify EventFeedSynced carries FirstSync: true so notifications stay suppressed (#3717).
	var syncedEvent eventbus.FeedSynced
	for _, ev := range drainBus(events) {
		if ev.Kind == eventbus.EventFeedSynced {
			syncedEvent = ev.Data.(eventbus.FeedSynced)
		}
	}
	if syncedEvent.FeedsPolled != DefaultSyncConcurrency {
		t.Fatalf("EventFeedSynced = %+v", syncedEvent)
	}
	for _, f := range syncedEvent.Feeds {
		if !f.FirstSync {
			t.Fatalf("EventFeedSynced entry missing FirstSync=true: %+v", f)
		}
	}

	// Advance clock by 10s: batch 1 (next 4 feeds) becomes due, all with FirstSync: true.
	now = t0.Add(10 * time.Second)
	sum1, err := engine.SyncDue(ctx)
	if err != nil {
		t.Fatalf("SyncDue at t0+10s: %v", err)
	}
	if sum1.FeedsPolled != DefaultSyncConcurrency {
		t.Fatalf("sum1 = %+v, want %d polled", sum1, DefaultSyncConcurrency)
	}
	for _, f := range sum1.Feeds {
		if !f.FirstSync {
			t.Fatalf("expected FirstSync=true on batch 1 feed %+v", f)
		}
	}
}

func TestOPMLRoutes_UploadModesHeadersEventsAndIsolation(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	users := map[string]int64{"bob": bob, "carol": carol}
	bus, events := testkit.NewEventBus(t)

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as]}
		}),
		testkit.WithRouter(NewRouter(Deps{
			Database: database,
			EventBus: bus,
			lookup:   allowNames("feeds.example"),
		})),
	)
	ts := testkit.NewServer(t, engine)

	sampleOPML := `<opml version="2.0"><body>
		<outline text="Tech">
			<outline title="Blog" xmlUrl="https://feeds.example/1.xml?token=bob-tok" htmlUrl="https://feeds.example/" />
			<outline title="Unsafe" xmlUrl="http://127.0.0.1/private?token=secret" />
		</outline>
		<outline title="Solo" xmlUrl="https://feeds.example/2.xml" />
	</body></opml>`

	doReq := func(method, path, as, contentType string, body io.Reader) (*http.Response, []byte) {
		req, err := http.NewRequest(method, ts.URL+"/api/v1"+path+"?as="+as, body)
		if err != nil {
			t.Fatal(err)
		}
		if contentType != "" {
			req.Header.Set("Content-Type", contentType)
		}
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = res.Body.Close() }()
		raw, _ := io.ReadAll(res.Body)
		return res, raw
	}

	// Unauthenticated requests fail with 401.
	for _, tc := range []struct {
		method, path string
	}{
		{http.MethodGet, "/feeds/opml"},
		{http.MethodPost, "/feeds/opml/preview"},
		{http.MethodPost, "/feeds/opml/import"},
	} {
		res, _ := doReq(tc.method, tc.path, "stranger", "text/x-opml", strings.NewReader(sampleOPML))
		if res.StatusCode != http.StatusUnauthorized {
			t.Fatalf("unauth %s %s = %d, want 401", tc.method, tc.path, res.StatusCode)
		}
	}

	// Preview via JSON {opml} leaves DB untouched and publishes no events.
	jsonBody, _ := json.Marshal(map[string]string{"opml": sampleOPML})
	res, raw := doReq(http.MethodPost, "/feeds/opml/preview", "bob", "application/json", bytes.NewReader(jsonBody))
	if res.StatusCode != http.StatusOK {
		t.Fatalf("JSON preview = %d %s", res.StatusCode, raw)
	}
	var prev OPMLPreviewResult
	if err := json.Unmarshal(raw, &prev); err != nil {
		t.Fatal(err)
	}
	if prev.Total != 3 || prev.ToAdd != 2 || prev.Failed != 1 {
		t.Fatalf("JSON preview result = %+v", prev)
	}
	if emitted := drainBus(events); len(emitted) != 0 {
		t.Fatalf("preview published events: %+v", emitted)
	}

	// Import via multipart/form-data adds 2 feeds, reports 1 failure, and emits ONE EventFeedChanged.
	var mpBuf bytes.Buffer
	mw := multipart.NewWriter(&mpBuf)
	fw, err := mw.CreateFormFile("file", "subs.opml")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = io.WriteString(fw, sampleOPML)
	_ = mw.Close()

	res, raw = doReq(http.MethodPost, "/feeds/opml/import", "bob", mw.FormDataContentType(), &mpBuf)
	if res.StatusCode != http.StatusOK {
		t.Fatalf("multipart import = %d %s", res.StatusCode, raw)
	}
	var imp OPMLImportResult
	if err := json.Unmarshal(raw, &imp); err != nil {
		t.Fatal(err)
	}
	if imp.Total != 3 || imp.Added != 2 || imp.Failed != 1 {
		t.Fatalf("multipart import result = %+v", imp)
	}
	var changed []eventbus.FeedChanged
	for _, ev := range drainBus(events) {
		if ev.Kind == eventbus.EventFeedChanged {
			changed = append(changed, ev.Data.(eventbus.FeedChanged))
		}
	}
	if len(changed) != 1 || changed[0].UserID != bob {
		t.Fatalf("expected 1 EventFeedChanged for bob, got %+v", changed)
	}

	// Re-import via raw XML adds 0 feeds (2 duplicates, 1 failed) and emits ZERO events.
	res, raw = doReq(http.MethodPost, "/feeds/opml/import", "bob", "text/x-opml", strings.NewReader(sampleOPML))
	if res.StatusCode != http.StatusOK {
		t.Fatalf("raw re-import = %d %s", res.StatusCode, raw)
	}
	var secondImport OPMLImportResult
	_ = json.Unmarshal(raw, &secondImport)
	if secondImport.Added != 0 || secondImport.Duplicates != 2 || secondImport.Failed != 1 {
		t.Fatalf("re-import = %+v", secondImport)
	}
	if emitted := drainBus(events); len(emitted) != 0 {
		t.Fatalf("0-add re-import published events: %+v", emitted)
	}

	// Carol can import the same URLs independently, and her export never sees Bob's secret token.
	carolOPML := `<opml version="2.0"><body><outline title="Carol Feed" xmlUrl="https://feeds.example/carol.xml?token=carol-tok" /></body></opml>`
	res, _ = doReq(http.MethodPost, "/feeds/opml/import", "carol", "application/xml", strings.NewReader(carolOPML))
	if res.StatusCode != http.StatusOK {
		t.Fatalf("carol import = %d", res.StatusCode)
	}

	res, raw = doReq(http.MethodGet, "/feeds/opml", "bob", "", nil)
	if res.StatusCode != http.StatusOK {
		t.Fatalf("bob export = %d %s", res.StatusCode, raw)
	}
	if ct := res.Header.Get("Content-Type"); ct != "text/x-opml; charset=utf-8" {
		t.Fatalf("Content-Type = %q", ct)
	}
	if cd := res.Header.Get("Content-Disposition"); cd != `attachment; filename="quark-feeds.opml"` {
		t.Fatalf("Content-Disposition = %q", cd)
	}
	if cc := res.Header.Get("Cache-Control"); cc != "private, no-store" {
		t.Fatalf("Cache-Control = %q", cc)
	}
	if !strings.Contains(string(raw), "bob-tok") || strings.Contains(string(raw), "carol-tok") {
		t.Fatalf("bob export isolation check failed: %s", raw)
	}

	// Oversized raw upload returns 413.
	tooBig := bytes.Repeat([]byte("a"), int(maxOPMLBytes)+10)
	res, _ = doReq(http.MethodPost, "/feeds/opml/preview", "bob", "text/x-opml", bytes.NewReader(tooBig))
	if res.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized raw preview = %d, want 413", res.StatusCode)
	}
}

func createParamsForTest(userID int64, rawURL, title, name, siteLink, folder string) db.CreateFeedScheduledParams {
	return db.CreateFeedScheduledParams{
		UserID:   userID,
		Url:      rawURL,
		Title:    title,
		Name:     name,
		SiteLink: siteLink,
		Folder:   folder,
	}
}

func encodeUTF16(s string, littleEndian bool) []byte {
	runes := []rune(s)
	encoded := utf16.Encode(runes)
	buf := make([]byte, 2+len(encoded)*2)
	if littleEndian {
		buf[0], buf[1] = 0xFF, 0xFE
		for i, u := range encoded {
			binary.LittleEndian.PutUint16(buf[2+i*2:], u)
		}
	} else {
		buf[0], buf[1] = 0xFE, 0xFF
		for i, u := range encoded {
			binary.BigEndian.PutUint16(buf[2+i*2:], u)
		}
	}
	return buf
}

// TestCachedLookupResolvesTheCacheKey pins that the OPML lookup cache asks
// its resolver for the same lowercased name it caches under. Hostnames are
// case-insensitive, so "PUBLIC.EXAMPLE" and "public.example" share one entry;
// passing the first caller's spelling through let whichever validation worker
// won the race decide the answer for every spelling.
func TestCachedLookupResolvesTheCacheKey(t *testing.T) {
	var asked []string
	cached := newCachedLookup(func(ctx context.Context, host string) ([]net.IP, error) {
		asked = append(asked, host)
		return allowNames("public.example")(ctx, host)
	})
	for _, host := range []string{"PUBLIC.EXAMPLE", " Public.Example ", "public.example"} {
		if _, err := cached(context.Background(), host); err != nil {
			t.Fatalf("lookup %q: %v", host, err)
		}
	}
	if len(asked) != 1 || asked[0] != "public.example" {
		t.Fatalf("resolver asked for %q, want one lookup of \"public.example\"", asked)
	}
}
