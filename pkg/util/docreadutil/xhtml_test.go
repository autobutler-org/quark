package docreadutil

// cspell:ignore noteref ishmael loomings Linnaeus OEBPS Héllo

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// update rewrites the golden streams under testdata/xhtml from what the
// reader writes now: go test ./pkg/util/docreadutil -run Golden -update.
var update = flag.Bool("update", false, "rewrite the golden NDJSON streams")

// The parts of the book a test chapter sits in.
const (
	testChapter = "OEBPS/text/ch1.xhtml"
	testSpine   = 1
)

// testBook is a book's package for ConvertXHTML: its parts and their
// contents, and its reading order.
type testBook struct {
	parts map[string]string
	spine []string
	// opened counts the parts opened.
	opened int
}

// newTestBook is a book whose chapter links to a second chapter, a notes
// chapter, an image and a stylesheet.
func newTestBook() *testBook {
	return &testBook{
		parts: map[string]string{
			"OEBPS/text/cover.xhtml":  "",
			testChapter:               "",
			"OEBPS/text/ch2.xhtml":    "",
			"OEBPS/text/notes.xhtml":  "",
			"OEBPS/images/whale.png":  "png",
			"OEBPS/styles/book.css":   ".verse { font-style: italic } .plain { font-style: normal }",
			"OEBPS/styles/huge.css":   strings.Repeat("p { font-weight: bold }\n", 40_000),
			"OEBPS/styles/rules.css":  strings.Repeat(".x { font-weight: bold }\n", 5000) + "p { font-style: italic }",
			"OEBPS/text/not-in-spine": "",
		},
		spine: []string{"OEBPS/text/cover.xhtml", testChapter, "OEBPS/text/ch2.xhtml", "OEBPS/text/notes.xhtml"},
	}
}

func (b *testBook) Resolve(href string) (string, bool) {
	part, ok := officezip.ResolveTarget(testChapter, href)
	if _, held := b.parts[part]; !ok || !held {
		return "", false
	}
	return part, true
}

func (b *testBook) Spine(part string) (int, bool) {
	for i, p := range b.spine {
		if p == part {
			return i, true
		}
	}
	return 0, false
}

func (b *testBook) Open(part string, limit int64) (io.ReadCloser, error) {
	b.opened++
	body, ok := b.parts[part]
	if !ok {
		return nil, officezip.ErrMissingPart
	}
	if int64(len(body)) > limit {
		return nil, ErrTooLarge
	}
	return io.NopCloser(strings.NewReader(body)), nil
}

// convertXHTML reads a chapter from src in the test book.
func convertXHTML(t testing.TB, src io.Reader, limits Limits) (string, ConvertResult, error) {
	t.Helper()
	var out strings.Builder
	result, err := ConvertXHTML(XHTMLParams{Source: src, Package: newTestBook(), Spine: testSpine, Out: &out, Limits: limits})
	return out.String(), result, err
}

// chapterStream reads a chapter and parses its stream, failing the test on
// an error or a stream that does not run from meta to end.
func chapterStream(t testing.TB, chapter string) stream {
	t.Helper()
	out, _, err := convertXHTML(t, strings.NewReader(chapter), Limits{})
	if err != nil {
		t.Fatalf("ConvertXHTML: %v", err)
	}
	return parseStream(t, out)
}

// body wraps markup in a chapter.
func body(markup string) string {
	return `<html xmlns="http://www.w3.org/1999/xhtml"><body>` + markup + `</body></html>`
}

func TestXHTMLGolden(t *testing.T) {
	t.Parallel()
	fixtures, err := filepath.Glob("testdata/xhtml/*.xhtml")
	if err != nil || len(fixtures) == 0 {
		t.Fatalf("no fixtures: %v", err)
	}
	for _, fixture := range fixtures {
		name := strings.TrimSuffix(filepath.Base(fixture), ".xhtml")
		t.Run(name, func(t *testing.T) {
			src, err := os.Open(fixture)
			if err != nil {
				t.Fatal(err)
			}
			defer src.Close()
			got, _, err := convertXHTML(t, src, Limits{})
			if err != nil {
				t.Fatal(err)
			}
			parseStream(t, got)
			golden := strings.TrimSuffix(fixture, ".xhtml") + ".ndjson"
			if *update {
				if err := os.WriteFile(golden, []byte(got), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			want, err := os.ReadFile(golden)
			if err != nil {
				t.Fatalf("%v (run with -update to write it)", err)
			}
			if got != string(want) {
				t.Errorf("stream differs from %s:\ngot:\n%s\nwant:\n%s", golden, got, want)
			}
		})
	}
}

func TestXHTMLNeverPassesMarkupThrough(t *testing.T) {
	t.Parallel()
	src, err := os.ReadFile("testdata/xhtml/hostile.xhtml")
	if err != nil {
		t.Fatal(err)
	}
	out, result, err := convertXHTML(t, bytes.NewReader(src), Limits{})
	if err != nil {
		t.Fatal(err)
	}
	for _, banned := range []string{"steal", "evil.js", "document.write", "injected", "example.com", "fallback", "no video", "x.swf", "@import"} {
		if strings.Contains(out, banned) {
			t.Errorf("the stream carries %q:\n%s", banned, out)
		}
	}
	var omitted []string
	for _, b := range parseStream(t, out).blocks {
		if b.Type == BlockOmitted {
			omitted = append(omitted, b.What)
		}
	}
	want := []string{"script", "embedded document", "form", "video", "audio clip", "embedded object", "equation", "drawing"}
	if strings.Join(omitted, ",") != strings.Join(want, ",") {
		t.Errorf("omitted = %q, want %q", omitted, want)
	}
	if len(result.Warnings) != len(want) {
		t.Errorf("warnings = %q", result.Warnings)
	}
}

func TestXHTMLParseCases(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name string
		src  string
		want []string
	}{
		{
			name: "self-closing script does not swallow chapter",
			src:  `<html><head><script src="a.js"/><title/><style/></head><body><p>Still here.</p></body></html>`,
			want: []string{"Still here."},
		},
		{
			// EPUB 2 content is often not well-formed: unclosed paragraphs and
			// list items, stray end tags, unknown entities, upper-case tags.
			name: "reads leniently",
			src:  `<HTML><BODY><P>One &mdash; two &bogus; three<P>Four</div></span><ul><li>a<li>b</ul><p>Five <i>open`,
			want: []string{"One — two &bogus; three", "Four", "a", "b", "Five open"},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s := chapterStream(t, tc.src)
			if got := texts(s.blocks); strings.Join(got, "|") != strings.Join(tc.want, "|") {
				t.Fatalf("blocks = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestXHTMLCountsEveryBlock(t *testing.T) {
	t.Parallel()
	s := chapterStream(t, body(`<h1>Héllo</h1><p>Two words<br/>and more</p><table><tr><td>cell</td></tr></table>`))
	if s.blocks[0].Characters != 5 || s.blocks[1].Characters != 17 || s.blocks[2].Rows[0].Cells[0].Blocks[0].Characters != 4 {
		t.Fatalf("blocks = %+v", s.blocks)
	}
	if s.end.Characters != 26 || s.end.Words != 6 || s.end.Paragraphs != 3 {
		t.Fatalf("end = %+v", s.end)
	}
}

func TestXHTMLAnchorsTheBlockAnIDStarts(t *testing.T) {
	t.Parallel()
	s := chapterStream(t, body(`<section id="ch"><div id="wrap"><h1 id="t">T</h1></div><p>a <span id="mid">b</span></p></section><div id="trailing"></div>`))
	if got := s.blocks[0].Anchors; strings.Join(got, ",") != "ch,wrap,t" {
		t.Errorf("heading anchors = %q", got)
	}
	if got := s.blocks[1].Anchors; strings.Join(got, ",") != "mid" {
		t.Errorf("paragraph anchors = %q", got)
	}
}

func TestXHTMLBoundsAnchors(t *testing.T) {
	t.Parallel()
	var sb strings.Builder
	for range 40 {
		sb.WriteString(`<span id="a` + strings.Repeat("x", 10) + `"></span>`)
	}
	sb.WriteString(`<span id="` + strings.Repeat("y", maxAnchorBytes+1) + `"></span>`)
	s := chapterStream(t, body(`<p>`+sb.String()+`text</p>`))
	if n := len(s.blocks[0].Anchors); n != maxAnchors {
		t.Fatalf("%d anchors, want %d", n, maxAnchors)
	}
}

func TestXHTMLDepthIsBounded(t *testing.T) {
	t.Parallel()
	chapter := body(strings.Repeat("<div>", 100_000) + "deep" + strings.Repeat("</div>", 100_000))
	out, result, err := convertXHTML(t, strings.NewReader(chapter), Limits{})
	if err != nil {
		t.Fatal(err)
	}
	if !result.Truncated || !parseStream(t, out).end.Truncated {
		t.Fatalf("a chapter nested 100,000 deep was not truncated: %+v", result)
	}
}

func TestXHTMLHugeTokenTruncates(t *testing.T) {
	t.Parallel()
	chapter := body(`<p>before</p><p title="` + strings.Repeat("x", 2*maxTokenBytes) + `">after</p>`)
	out, result, err := convertXHTML(t, strings.NewReader(chapter), Limits{})
	if err != nil {
		t.Fatal(err)
	}
	s := parseStream(t, out)
	if !result.Truncated || len(s.blocks) != 1 || plain(s.blocks[0]) != "before" {
		t.Fatalf("result %+v, blocks %q", result, texts(s.blocks))
	}
}

func TestXHTMLLongParagraphIsSplitAndKept(t *testing.T) {
	t.Parallel()
	text := strings.Repeat("whale ", 3*maxParagraphBytes/6)
	s := chapterStream(t, body(`<blockquote><p class="x">`+text+`</p></blockquote>`))
	if len(s.blocks) < 3 {
		t.Fatalf("a %d-byte paragraph is %d blocks", len(text), len(s.blocks))
	}
	var sb strings.Builder
	for _, b := range s.blocks {
		if b.Type != BlockParagraph || b.Quote != 1 {
			t.Fatalf("block %+v", b.Type)
		}
		sb.WriteString(plain(b))
	}
	if sb.String() != strings.TrimSpace(text) {
		t.Errorf("the split paragraph lost text: %d bytes of %d", sb.Len(), len(text))
	}
}

func TestTextSplitterKeepsCharactersWhole(t *testing.T) {
	t.Parallel()
	// Text long enough to split, made of multi-byte characters and
	// character references, must read back exactly.
	unit := "é&amp;&#x2014;漢&mdash;"
	text := strings.Repeat(unit, 3*splitTextAt/len(unit))
	s := chapterStream(t, body(`<p>`+text+`</p>`))
	want := strings.Repeat("é&—漢—", 3*splitTextAt/len(unit))
	if got := plain(s.blocks[0]); got != want || !utf8.ValidString(got) {
		t.Fatalf("read back %d bytes, want %d", len(got), len(want))
	}
}

func TestTextSplitterSplitsLongText(t *testing.T) {
	t.Parallel()
	src := newTextSplitter(strings.NewReader("<p>" + strings.Repeat("a", 3*splitTextAt) + "</p>"))
	data, err := io.ReadAll(src)
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(data), splitMark); n != 2 {
		t.Fatalf("%d splits in %d bytes of text", n, 3*splitTextAt)
	}
}

func TestXHTMLStylesheetsAreBounded(t *testing.T) {
	t.Parallel()
	book := newTestBook()
	chapter := `<html><head>` + strings.Repeat(`<link rel="stylesheet" href="../styles/book.css"/>`, 40) +
		`<link rel="stylesheet" href="../styles/huge.css"/></head><body><p>text</p></body></html>`
	var out strings.Builder
	if _, err := ConvertXHTML(XHTMLParams{Source: strings.NewReader(chapter), Package: book, Out: &out}); err != nil {
		t.Fatal(err)
	}
	if book.opened != maxStylesheets {
		t.Errorf("opened %d stylesheets, want %d", book.opened, maxStylesheets)
	}
	s := parseStream(t, out.String())
	if s.blocks[0].Runs[0].Bold {
		t.Errorf("a stylesheet past the byte bound applied: %+v", s.blocks[0].Runs[0])
	}
}

func TestXHTMLStyleRulesAreBounded(t *testing.T) {
	t.Parallel()
	s := chapterStream(t, `<html><head><link rel="stylesheet" href="../styles/rules.css"/></head><body><p>text</p></body></html>`)
	if s.blocks[0].Runs[0].Italic {
		t.Errorf("a rule past the rule bound applied")
	}
	sheet := newStyleSheet()
	sheet.add(strings.Repeat(".x { font-weight: bold }\n", 2*maxStyleRules))
	if len(sheet.rules) != maxStyleRules {
		t.Errorf("%d rules kept, want %d", len(sheet.rules), maxStyleRules)
	}
}

func TestXHTMLStyleMatchingIsBounded(t *testing.T) {
	t.Parallel()
	// Rules that all match every element, many levels deep, spend the
	// matching budget, and the chapter still reads.
	css := strings.Repeat("div div div div div p { font-weight: bold }\n", maxStyleRules)
	chapter := `<html><head><style>` + css + `</style></head><body>` + strings.Repeat("<div>", 200) +
		strings.Repeat("<p>x</p>", 2000) + `</body></html>`
	out, _, err := convertXHTML(t, strings.NewReader(chapter), Limits{})
	if err != nil {
		t.Fatal(err)
	}
	if s := parseStream(t, out); len(s.blocks) != 2000 {
		t.Fatalf("%d blocks", len(s.blocks))
	}
}

func TestParseSelector(t *testing.T) {
	t.Parallel()
	cases := map[string]bool{
		"p": true, ".verse": true, "#id": true, "div.poem p.verse": true, "*": true, "*.x": true,
		"a:link": false, "div > p": false, "p + p": false, "[lang]": false, "p::first-letter": false,
		"": false, "a b c d e f g": false, "p#a#b": false, "svg|rect": false,
	}
	for sel, want := range cases {
		if _, _, ok := parseSelector(sel); ok != want {
			t.Errorf("parseSelector(%q) ok = %v, want %v", sel, ok, want)
		}
	}
}

func TestXHTMLSpecificityOrdersRules(t *testing.T) {
	t.Parallel()
	s := chapterStream(t, `<html><head><style>#x { font-style: normal } p.c { font-style: italic } p { font-style: normal }</style></head>`+
		`<body><p class="c">italic</p><p class="c" id="x">normal</p><p class="c" style="font-style: normal">inline</p></body></html>`)
	if !s.blocks[0].Runs[0].Italic || s.blocks[1].Runs[0].Italic || s.blocks[2].Runs[0].Italic {
		t.Fatalf("blocks = %+v", s.blocks)
	}
}

func TestXHTMLContextEndsTheChapter(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var out strings.Builder
	_, err := ConvertXHTML(XHTMLParams{Ctx: ctx, Source: strings.NewReader(body(`<p>a</p>`)), Package: newTestBook(), Out: &out})
	if err == nil || strings.Contains(out.String(), `"type":"end"`) {
		t.Fatalf("err = %v, out = %s", err, out.String())
	}
}

func TestXHTMLReadErrorLeavesNoEnd(t *testing.T) {
	t.Parallel()
	src := io.MultiReader(strings.NewReader(body(strings.Repeat("<p>text</p>", 1000))), errReader{})
	out, _, err := convertXHTML(t, src, Limits{})
	if !errors.Is(err, ErrMalformed) || strings.Contains(out, `"type":"end"`) {
		t.Fatalf("err = %v, end written: %v", err, strings.Contains(out, `"type":"end"`))
	}
}

// errReader fails every read.
type errReader struct{}

func (errReader) Read([]byte) (int, error) { return 0, errors.New("disk on fire") }

// FuzzConvertXHTML reads arbitrary chapters and stylesheets, checking that
// the reader never panics, writes a well-formed stream, and never passes
// markup through.
func FuzzConvertXHTML(f *testing.F) {
	fixtures, _ := filepath.Glob("testdata/xhtml/*.xhtml")
	for _, fixture := range fixtures {
		if data, err := os.ReadFile(fixture); err == nil {
			f.Add(string(data), "p { font-weight: bold }")
		}
	}
	f.Add(`<p><a href="#x" epub:type="noteref">1</a><aside id="x" epub:type="footnote"><table><tr><td rowspan="-4">`, `a b c { display: none }`)
	f.Add(`<svg><image href="../images/whale.png"/><svg><image/></svg></svg><pre>`+"\r\n x", `@media { { } } } p {`)
	f.Fuzz(func(t *testing.T, chapter, css string) {
		book := newTestBook()
		book.parts["OEBPS/styles/fuzz.css"] = css
		chapter = `<link rel="stylesheet" href="../styles/fuzz.css"/>` + chapter
		var out bytes.Buffer
		e := newEmitter(ConvertParams{Format: FormatEPUB, Out: &out, Limits: fuzzLimits})
		// Without ConvertXHTML's recover, so a panic fails the target.
		err := readXHTML(e, XHTMLParams{Source: strings.NewReader(chapter), Package: book, Spine: testSpine})
		if err != nil && !errors.Is(err, errTruncated) {
			t.Fatalf("an error reading from memory: %v", err)
		}
		if err := e.finish(); err != nil {
			t.Fatal(err)
		}
		s := parseStream(t, out.String())
		for _, b := range s.blocks {
			checkFuzzedBlock(t, b, 0)
		}
	})
}

// checkFuzzedBlock checks that a block holds only what the model allows: no
// link but a web one, no image but a part of the package or an external one
// that names nothing.
func checkFuzzedBlock(t *testing.T, b Block, depth int) {
	t.Helper()
	if depth > DefaultMaxTableDepth+1 {
		t.Fatalf("tables nest %d deep", depth)
	}
	switch b.Type {
	case BlockHeading, BlockParagraph, BlockListItem, BlockTable, BlockImage, BlockOmitted, BlockPageBreak, BlockSceneBreak:
	default:
		t.Fatalf("block type %q", b.Type)
	}
	for _, r := range b.Runs {
		if r.Link != "" && safeLink(r.Link) != r.Link {
			t.Fatalf("unsafe link %q", r.Link)
		}
		if r.Locator != nil && (r.Locator.Spine < 0 || r.Locator.Spine > 3) {
			t.Fatalf("locator %+v", r.Locator)
		}
	}
	if b.Type == BlockImage && (b.External == (b.Part != "")) {
		t.Fatalf("image %+v", b)
	}
	if b.Part != "" {
		if _, held := newTestBook().parts[b.Part]; !held {
			t.Fatalf("image names %q, which the package does not hold", b.Part)
		}
	}
	for _, row := range b.Rows {
		for _, c := range row.Cells {
			for _, inner := range c.Blocks {
				checkFuzzedBlock(t, inner, depth+1)
			}
		}
	}
}
