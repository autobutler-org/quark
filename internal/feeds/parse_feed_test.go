package feeds

import (
	"bytes"
	"encoding/binary"
	"errors"
	"strings"
	"testing"
	"time"
	"unicode/utf16"
)

func TestParseFeedDocument_RSS2(t *testing.T) {
	raw := `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Example RSS</title>
    <atom:link href="https://example.com/rss.xml" rel="self" type="application/rss+xml"/>
    <link>https://example.com/</link>
    <image><url>https://example.com/logo.png</url></image>
    <managingEditor>editor@example.com</managingEditor>
    <item>
      <guid isPermaLink="false">post-1</guid>
      <title>First Post</title>
      <link>https://example.com/posts/1</link>
      <dc:creator>Alice</dc:creator>
      <pubDate>Mon, 15 Jun 2026 10:30:00 +0000</pubDate>
      <description>Short summary</description>
      <content:encoded><![CDATA[<p>Full <strong>HTML</strong> body</p>]]></content:encoded>
    </item>
    <item>
      <guid>https://example.com/posts/2</guid>
      <title>Second Post</title>
      <dc:date>2026-06-14T08:00:00Z</dc:date>
      <description>&lt;p&gt;Escaped summary&lt;/p&gt;</description>
    </item>
  </channel>
</rss>`

	feed, err := parseFeedDocument([]byte(raw), "application/rss+xml")
	if err != nil {
		t.Fatalf("parse RSS 2.0: %v", err)
	}
	if feed.Title != "Example RSS" || feed.SiteLink != "https://example.com/" || feed.Icon != "https://example.com/logo.png" {
		t.Fatalf("feed metadata = %+v", feed)
	}
	if len(feed.Entries) != 2 {
		t.Fatalf("entries len = %d, want 2", len(feed.Entries))
	}
	first := feed.Entries[0]
	if first.GUID != "post-1" || first.URL != "https://example.com/posts/1" || first.Title != "First Post" || first.Author != "Alice" {
		t.Fatalf("first entry = %+v", first)
	}
	if first.PublishedAt == nil || !first.PublishedAt.Equal(time.Date(2026, 6, 15, 10, 30, 0, 0, time.UTC)) {
		t.Fatalf("first published = %v", first.PublishedAt)
	}
	if !first.IsHTML || first.Content != "<p>Full <strong>HTML</strong> body</p>" {
		t.Fatalf("first content = %q isHTML=%v", first.Content, first.IsHTML)
	}

	second := feed.Entries[1]
	if second.URL != "https://example.com/posts/2" || second.Author != "editor@example.com" || second.Content != "<p>Escaped summary</p>" {
		t.Fatalf("second entry = %+v", second)
	}
	if second.PublishedAt == nil || !second.PublishedAt.Equal(time.Date(2026, 6, 14, 8, 0, 0, 0, time.UTC)) {
		t.Fatalf("second published = %v", second.PublishedAt)
	}
}

func TestParseFeedDocument_Atom1(t *testing.T) {
	raw := `<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Atom Journal</title>
  <link rel="self" href="https://atom.example/feed.xml"/>
  <link rel="alternate" type="text/html" href="https://atom.example/"/>
  <icon>https://atom.example/icon.png</icon>
  <author><name>Default Author</name></author>
  <entry>
    <id>urn:uuid:1</id>
    <title>HTML Entry</title>
    <link rel="alternate" href="https://atom.example/1"/>
    <published>2026-06-15T12:00:00Z</published>
    <updated>2026-06-15T13:00:00Z</updated>
    <content type="html">&lt;p&gt;Hello &lt;em&gt;Atom&lt;/em&gt;&lt;/p&gt;</content>
    <summary type="text">Ignored summary</summary>
  </entry>
  <entry>
    <id>urn:uuid:2</id>
    <title>XHTML Entry</title>
    <link href="https://atom.example/2"/>
    <updated>2026-06-14T09:15:00-04:00</updated>
    <author><name>Bob</name></author>
    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>XHTML &amp; <b>bold</b></p></div></content>
  </entry>
  <entry>
    <id>urn:uuid:3</id>
    <title>Plain Summary</title>
    <link rel="alternate" href="https://atom.example/3"/>
    <summary type="text">2 &lt; 3 &amp; safe</summary>
  </entry>
</feed>`

	feed, err := parseFeedDocument([]byte(raw), "application/atom+xml")
	if err != nil {
		t.Fatalf("parse Atom 1.0: %v", err)
	}
	if feed.Title != "Atom Journal" || feed.SiteLink != "https://atom.example/" || feed.Icon != "https://atom.example/icon.png" {
		t.Fatalf("atom metadata = %+v", feed)
	}
	if len(feed.Entries) != 3 {
		t.Fatalf("entries len = %d, want 3", len(feed.Entries))
	}
	if e := feed.Entries[0]; e.Author != "Default Author" || !e.IsHTML || e.Content != "<p>Hello <em>Atom</em></p>" || !e.PublishedAt.Equal(time.Date(2026, 6, 15, 12, 0, 0, 0, time.UTC)) {
		t.Fatalf("entry 0 = %+v", e)
	}
	if e := feed.Entries[1]; e.Author != "Bob" || !e.IsHTML || !strings.Contains(e.Content, "<p>XHTML &amp; <b>bold</b></p>") || !e.PublishedAt.Equal(time.Date(2026, 6, 14, 13, 15, 0, 0, time.UTC)) {
		t.Fatalf("entry 1 = %+v", e)
	}
	if e := feed.Entries[2]; e.IsHTML || e.Content != "2 < 3 & safe" {
		t.Fatalf("entry 2 = %+v", e)
	}
}

func TestParseFeedDocument_RDF1(t *testing.T) {
	raw := `<?xml version="1.0" encoding="utf-8"?>
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
         xmlns="http://purl.org/rss/1.0/"
         xmlns:dc="http://purl.org/dc/elements/1.1/"
         xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel rdf:about="https://rdf.example/">
    <title>RDF Feed</title>
    <link>https://rdf.example/</link>
  </channel>
  <image rdf:about="https://rdf.example/img.png">
    <url>https://rdf.example/img.png</url>
  </image>
  <item rdf:about="https://rdf.example/item/1">
    <title>RDF Item</title>
    <link>https://rdf.example/item/1</link>
    <dc:creator>Carol</dc:creator>
    <dc:date>2026-06-10T10:00:00Z</dc:date>
    <description>Plain desc</description>
    <content:encoded><![CDATA[<p>RDF Body</p>]]></content:encoded>
  </item>
</rdf:RDF>`

	feed, err := parseFeedDocument([]byte(raw), "application/rdf+xml")
	if err != nil {
		t.Fatalf("parse RDF 1.0: %v", err)
	}
	if feed.Title != "RDF Feed" || feed.SiteLink != "https://rdf.example/" || feed.Icon != "https://rdf.example/img.png" {
		t.Fatalf("rdf metadata = %+v", feed)
	}
	if len(feed.Entries) != 1 {
		t.Fatalf("entries len = %d, want 1", len(feed.Entries))
	}
	e := feed.Entries[0]
	if e.GUID != "https://rdf.example/item/1" || e.Author != "Carol" || e.Content != "<p>RDF Body</p>" {
		t.Fatalf("rdf entry = %+v", e)
	}
}

func TestParseFeedDocument_JSONFeed(t *testing.T) {
	v10 := `{
		"version": "https://jsonfeed.org/version/1",
		"title": "JSON 1.0",
		"home_page_url": "https://json.example/",
		"favicon": "https://json.example/fav.ico",
		"author": {"name": "Feed Author"},
		"items": [
			{
				"id": "j1",
				"url": "https://json.example/1",
				"title": "First",
				"content_html": "<p>Rich</p>",
				"date_published": "2026-06-12T10:00:00Z"
			}
		]
	}`
	feed10, err := parseFeedDocument([]byte(v10), "application/json")
	if err != nil {
		t.Fatalf("parse JSON Feed 1.0: %v", err)
	}
	if feed10.Title != "JSON 1.0" || feed10.Icon != "https://json.example/fav.ico" || len(feed10.Entries) != 1 {
		t.Fatalf("json 1.0 = %+v", feed10)
	}
	if !feed10.Entries[0].IsHTML || feed10.Entries[0].Author != "Feed Author" {
		t.Fatalf("json 1.0 entry = %+v", feed10.Entries[0])
	}

	v11 := `{
		"version": "https://jsonfeed.org/version/1.1",
		"title": "JSON 1.1",
		"home_page_url": "https://json11.example/",
		"icon": "https://json11.example/icon.png",
		"authors": [{"name": "Team"}],
		"items": [
			{
				"id": "j2",
				"external_url": "https://ext.example/2",
				"title": "Text Item",
				"content_text": "Plain <text> & line",
				"date_modified": "2026-06-13T05:00:00Z"
			},
			{
				"id": "j3",
				"url": "https://json11.example/3",
				"title": "Summary Item",
				"summary": "Brief summary",
				"authors": [{"name": "Dana"}]
			}
		]
	}`
	feed11, err := parseFeedDocument([]byte(v11), "application/feed+json")
	if err != nil {
		t.Fatalf("parse JSON Feed 1.1: %v", err)
	}
	if len(feed11.Entries) != 2 {
		t.Fatalf("json 1.1 entries = %d", len(feed11.Entries))
	}
	if feed11.Entries[0].IsHTML || feed11.Entries[0].URL != "https://ext.example/2" || feed11.Entries[0].Author != "Team" {
		t.Fatalf("json 1.1 entry 0 = %+v", feed11.Entries[0])
	}
	if feed11.Entries[1].IsHTML || feed11.Entries[1].Content != "Brief summary" || feed11.Entries[1].Author != "Dana" {
		t.Fatalf("json 1.1 entry 1 = %+v", feed11.Entries[1])
	}
}

func TestParseFeedDocument_MalformedXMLAndCharsets(t *testing.T) {
	// Unescaped &, HTML entities, unclosed <br>/<p>, undeclared content namespace, stray control char, UTF-8 BOM.
	malformed := append([]byte{0xEF, 0xBB, 0xBF}, []byte("<rss version=\"2.0\"><channel><title>Caf\xc3\xa9 & News</title><link>https://mal.example/</link>"+
		"<item><guid>m1</guid><title>Tom & Jerry &mdash; Special</title>"+
		"<description>Line 1<br>Line 2 &nbsp; <p>Para 1<p>Para 2\x07</description>"+
		"<content:encoded><p>Unbound prefix &amp; ok</p></content:encoded></item></channel></rss>")...)

	feed, err := parseFeedDocument(malformed, "application/xml")
	if err != nil {
		t.Fatalf("malformed resilient XML failed: %v", err)
	}
	if feed.Title != "Café & News" || len(feed.Entries) != 1 {
		t.Fatalf("parsed malformed = %+v", feed)
	}
	if !strings.Contains(feed.Entries[0].Title, "Tom & Jerry") {
		t.Fatalf("title = %q", feed.Entries[0].Title)
	}
	if !strings.Contains(feed.Entries[0].Content, "Unbound prefix") {
		t.Fatalf("content = %q", feed.Entries[0].Content)
	}

	// ISO-8859-1 declared in XML prolog ("café" -> 0xE9).
	isoProlog := bytes.ReplaceAll(
		[]byte(`<?xml version="1.0" encoding="ISO-8859-1"?><rss version="2.0"><channel><title>Caf{e}</title><item><guid>i1</guid><title>R{e}sum{e}</title></item></channel></rss>`),
		[]byte("{e}"), []byte{0xe9},
	)
	isoFeed, err := parseFeedDocument(isoProlog, "application/rss+xml")
	if err != nil {
		t.Fatalf("iso prolog failed: %v", err)
	}
	if isoFeed.Title != "Caf\u00e9" || len(isoFeed.Entries) != 1 || isoFeed.Entries[0].Title != "R\u00e9sum\u00e9" {
		t.Fatalf("iso prolog feed = %+v", isoFeed)
	}

	// ISO-8859-1 declared only in HTTP Content-Type header (no XML prolog).
	isoHeader := []byte(`<rss version="2.0"><channel><title>Na{i}ve</title><item><guid>h1</guid><title>D{e}j{a} vu</title></item></channel></rss>`)
	isoHeader = bytes.ReplaceAll(isoHeader, []byte("{i}"), []byte{0xef})
	isoHeader = bytes.ReplaceAll(isoHeader, []byte("{e}"), []byte{0xe9})
	isoHeader = bytes.ReplaceAll(isoHeader, []byte("{a}"), []byte{0xe0})
	headerFeed, err := parseFeedDocument(isoHeader, "application/rss+xml; charset=iso-8859-1")
	if err != nil {
		t.Fatalf("iso header failed: %v", err)
	}
	if headerFeed.Title != string([]rune{'N', 'a', 0x00ef, 'v', 'e'}) || headerFeed.Entries[0].Title != "D\u00e9j\u00e0 vu" {
		t.Fatalf("iso header feed = %+v", headerFeed)
	}

	// UTF-16LE with BOM and XML encoding declaration.
	u16Src := `<?xml version="1.0" encoding="UTF-16"?><rss version="2.0"><channel><title>UTF16 Feed</title><item><guid>u1</guid><title>Hello</title></item></channel></rss>`
	var u16Buf bytes.Buffer
	u16Buf.Write([]byte{0xFF, 0xFE})
	for _, r := range utf16.Encode([]rune(u16Src)) {
		_ = binary.Write(&u16Buf, binary.LittleEndian, r)
	}
	u16Feed, err := parseFeedDocument(u16Buf.Bytes(), "application/xml")
	if err != nil {
		t.Fatalf("utf-16 feed failed: %v", err)
	}
	if u16Feed.Title != "UTF16 Feed" || len(u16Feed.Entries) != 1 {
		t.Fatalf("utf-16 feed = %+v", u16Feed)
	}

	// Hard parse failures must return ErrParseFailed.
	for _, tc := range []struct {
		name string
		body string
		ct   string
	}{
		{name: "empty", body: "   ", ct: "application/xml"},
		{name: "html page", body: "<!DOCTYPE html><html><body>Not a feed</body></html>", ct: "text/html"},
		{name: "truncated xml", body: `<rss version="2.0"><channel><title>Cut off`, ct: "application/rss+xml"},
		{name: "rss missing channel", body: `<rss version="2.0"><item><title>x</title></item></rss>`, ct: "application/rss+xml"},
		{name: "bad json", body: `{broken`, ct: "application/feed+json"},
		{name: "non-feed json", body: `{"hello":"world"}`, ct: "application/json"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := parseFeedDocument([]byte(tc.body), tc.ct); !errors.Is(err, ErrParseFailed) {
				t.Fatalf("err = %v, want ErrParseFailed", err)
			}
		})
	}
}

func TestParseFeedTime(t *testing.T) {
	for _, tc := range []struct {
		raw  string
		want time.Time
		ok   bool
	}{
		{raw: "2026-06-15T10:20:30Z", want: time.Date(2026, 6, 15, 10, 20, 30, 0, time.UTC), ok: true},
		{raw: "2026-06-15T10:20:30.123456-04:00", want: time.Date(2026, 6, 15, 14, 20, 30, 123456000, time.UTC), ok: true},
		{raw: "Mon, 15 Jun 2026 10:20:30 +0200", want: time.Date(2026, 6, 15, 8, 20, 30, 0, time.UTC), ok: true},
		{raw: "Mon, 5 Jun 2026 10:20:30 GMT", want: time.Date(2026, 6, 5, 10, 20, 30, 0, time.UTC), ok: true},
		{raw: "15 Jun 26 10:20 UT", want: time.Date(2026, 6, 15, 10, 20, 0, 0, time.UTC), ok: true},
		{raw: "Mon, 15 Jun 2026 10:20:30 +0000 (UTC)", want: time.Date(2026, 6, 15, 10, 20, 30, 0, time.UTC), ok: true},
		{raw: "2026-06-15 10:20:30", want: time.Date(2026, 6, 15, 10, 20, 30, 0, time.UTC), ok: true},
		{raw: "2026-06-15", want: time.Date(2026, 6, 15, 0, 0, 0, 0, time.UTC), ok: true},
		{raw: "not a date", ok: false},
		{raw: "", ok: false},
	} {
		got := parseFeedTime(tc.raw)
		if (got != nil) != tc.ok {
			t.Fatalf("parseFeedTime(%q) = %v, ok want %v", tc.raw, got, tc.ok)
		}
		if tc.ok && !got.Equal(tc.want) {
			t.Fatalf("parseFeedTime(%q) = %v, want %v", tc.raw, got, tc.want)
		}
	}
}
