package docwriteutil

// cspell:ignore qdoc مرحبا بالعالم

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"os"
	"regexp"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
)

var update = flag.Bool("update", false, "rewrite the golden files in testdata")

// golden writes testdata/sample.qdoc with write and compares the result with
// the golden file name, or rewrites it under -update.
func golden(t *testing.T, write func(Params) (Result, error), name string) string {
	t.Helper()
	src, err := os.Open("testdata/sample.qdoc")
	if err != nil {
		t.Fatal(err)
	}
	defer src.Close()
	var out bytes.Buffer
	if _, err := write(Params{Source: src, Out: &out, Title: "Trip <plan>"}); err != nil {
		t.Fatal(err)
	}
	path := "testdata/" + name
	if *update {
		if err := os.WriteFile(path, out.Bytes(), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if got := out.String(); got != string(want) {
		t.Errorf("%s differs from the golden file (run with -update to rewrite it)\ngot:\n%s\nwant:\n%s", name, got, want)
	}
	return out.String()
}

func TestWriteMarkdown_Golden(t *testing.T) {
	t.Parallel()
	golden(t, WriteMarkdown, "sample.md")
}

func TestWriteHTML_Golden(t *testing.T) {
	t.Parallel()
	page := golden(t, WriteHTML, "sample.html")
	for _, want := range []string{
		"<title>Trip &lt;plan&gt;</title>", "<h1>Trip plan</h1>", "<h2>Packing</h2>",
		"<strong>boots</strong>", "<em>a map</em>", "<s>sandals</s>", "<u>underlined</u>",
		`color:#E60000`, `background-color:#FFFF00`, `style="text-align:center"`,
		"<ul>\n<li>Tent<ol>\n<li>Poles</li>", `<input type="checkbox" checked disabled> Booked`,
		"<blockquote", "echo *$i* &lt;b&gt;", `<p dir="rtl"`,
		`<a href="https://example.com/park?a=1&amp;b=2">the park site</a>`,
	} {
		if !strings.Contains(page, want) {
			t.Errorf("no %s in the page", want)
		}
	}
}

// linkAddresses are the addresses of the page's links, the only place a web
// page may name anything outside itself.
var linkAddresses = regexp.MustCompile(`<a href="[^"]*">`)

func TestWriteHTML_RefersToNothingOutside(t *testing.T) {
	t.Parallel()
	page := golden(t, WriteHTML, "sample.html")
	rest := strings.ToLower(linkAddresses.ReplaceAllString(page, "<a>"))
	for _, never := range []string{"http", "<script", "<link", "<style", "<img", "<iframe", "src=", "url(", "@import", "//"} {
		if strings.Contains(rest, never) {
			t.Errorf("the page holds %q outside its links", never)
		}
	}
}

func TestWriteHTML_EscapesWhatTheFileHolds(t *testing.T) {
	t.Parallel()
	var out bytes.Buffer
	src := `{"ops":[{"insert":"<script>alert(1)</script>","attributes":{"link":"javascript:alert(1)","color":"red;background:url(http://x)"}},
		{"insert":"x","attributes":{"link":"https://a.org/\"><script>"}},
		{"insert":"\n","attributes":{"align":"center\" onclick=\"x","direction":"rtl"}}]}`
	if _, err := WriteHTML(Params{Source: strings.NewReader(src), Out: &out}); err != nil {
		t.Fatal(err)
	}
	page := out.String()
	for _, never := range []string{"<script", "javascript", "url(", "onclick", `"><`} {
		if strings.Contains(page, never) {
			t.Errorf("%s in %s", never, page)
		}
	}
	if !strings.Contains(page, "&lt;script&gt;alert(1)&lt;/script&gt;") || !strings.Contains(page, "<title>Document</title>") {
		t.Errorf("page = %s", page)
	}
}

func TestWriteHTML_ListsNestAndChangeKind(t *testing.T) {
	t.Parallel()
	var out bytes.Buffer
	src := `{"ops":[
		{"insert":"a"},{"insert":"\n","attributes":{"list":"bullet","indent":2}},
		{"insert":"b"},{"insert":"\n","attributes":{"list":"bullet","indent":1}},
		{"insert":"c"},{"insert":"\n","attributes":{"list":"ordered"}},
		{"insert":"code"},{"insert":"\n","attributes":{"code-block":true}},
		{"insert":"d\n"}]}`
	if _, err := WriteHTML(Params{Source: strings.NewReader(src), Out: &out}); err != nil {
		t.Fatal(err)
	}
	body := out.String()
	body = body[strings.Index(body, "<ul>"):strings.Index(body, "</body>")]
	want := "<ul>\n<li>a<ul>\n<li>b</li>\n</ul>\n</li>\n</ul>\n<ol>\n<li>c</li>\n</ol>\n" +
		`<pre style="` + htmlPreStyle + `"><code style="` + htmlCodeStyle + `">code` + "\n</code></pre>\n<p>d</p>\n"
	if body != want {
		t.Errorf("body = %q\nwant   %q", body, want)
	}
}

func TestWriteMarkdown_Escapes(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct{ ops, want string }{
		"formatting characters": {`{"insert":"a*b_c [d](e) <f> #g ~h\\ & |\n"}`, "a\\*b\\_c \\[d\\](e) \\<f\\> \\#g \\~h\\\\ \\& \\|\n"},
		"a number":              {`{"insert":"2024. A year\n"}`, "2024\\. A year\n"},
		"a dash":                {`{"insert":"- not a list\n"}`, "\\- not a list\n"},
		"a rule":                {`{"insert":"==="},{"insert":"\n"}`, "\\===\n"},
		"spaces at the edges":   {`{"insert":"a "},{"insert":"bold ","attributes":{"bold":true}},{"insert":"b\n"}`, "a **bold** b\n"},
		"nested emphasis":       {`{"insert":"a","attributes":{"bold":true}},{"insert":"b","attributes":{"bold":true,"italic":true}},{"insert":"\n"}`, "**a*b***\n"},
		"a link in bold":        {`{"insert":"go","attributes":{"link":"https://a.org/x (1)","bold":true}},{"insert":"\n"}`, "[**go**](<https://a.org/x (1)>)\n"},
		"a script link":         {`{"insert":"go","attributes":{"link":"javascript:x"}},{"insert":"\n"}`, "go\n"},
		"code with backticks":   {`{"insert":"a` + "`" + `b","attributes":{"code":true,"color":"#f00"}},{"insert":"c","attributes":{"code":true}},{"insert":"\n"}`, "``a`bc``\n"},
		"a line break":          {`{"insert":"a\u2028b"},{"insert":"\n","attributes":{"list":"bullet"}}`, "- a\\\n    b\n"},
		"a heading break":       {`{"insert":"a\u2028b"},{"insert":"\n","attributes":{"header":7}}`, "###### a b\n"},
		"empty lines":           {`{"insert":"a\n\n\nb\n"}`, "a\n\nb\n"},
		"too deep a list":       {`{"insert":"a"},{"insert":"\n","attributes":{"list":"bullet","indent":3}}`, "- a\n"},
		"an open code block":    {`{"insert":"x"},{"insert":"\n","attributes":{"code-block":"not a language!"}}`, "```\nx\n```\n"},
	} {
		var out bytes.Buffer
		if _, err := WriteMarkdown(Params{Source: strings.NewReader(`{"ops":[` + tc.ops + `]}`), Out: &out}); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if out.String() != tc.want {
			t.Errorf("%s: %q, want %q", name, out.String(), tc.want)
		}
	}
}

// page is the one part of a book ConvertXHTML needs to read an exported page.
type page struct{}

func (page) Resolve(string) (string, bool)             { return "", false }
func (page) Spine(string) (int, bool)                  { return 0, false }
func (page) Open(string, int64) (io.ReadCloser, error) { return nil, errors.New("no parts") }

// TestWriteHTML_ReadsBackTheSame reads the exported page with the reader that
// opens a book's chapters, which keeps its headings, lists and emphasis.
func TestWriteHTML_ReadsBackTheSame(t *testing.T) {
	t.Parallel()
	exported := golden(t, WriteHTML, "sample.html")
	var out bytes.Buffer
	if _, err := docreadutil.ConvertXHTML(docreadutil.XHTMLParams{
		Source: strings.NewReader(exported), Package: page{}, Out: &out,
	}); err != nil {
		t.Fatal(err)
	}
	type block struct {
		kind    docreadutil.BlockType
		level   int
		ordered bool
		text    string
	}
	var got []block
	runs := map[string]docreadutil.Run{}
	for _, l := range strings.Split(strings.TrimSpace(out.String()), "\n") {
		var b docreadutil.Block
		if err := json.Unmarshal([]byte(l), &b); err != nil {
			t.Fatal(err)
		}
		if b.Type == "meta" || b.Type == "end" {
			continue
		}
		var text strings.Builder
		for _, r := range b.Runs {
			text.WriteString(r.Text)
			runs[strings.TrimSpace(r.Text)] = r
		}
		got = append(got, block{b.Type, b.Level, b.Ordered, strings.TrimSpace(text.String())})
	}
	want := []block{
		{docreadutil.BlockHeading, 1, false, "Trip plan"},
		{docreadutil.BlockHeading, 2, false, "Packing"},
		{docreadutil.BlockParagraph, 0, false, "Bring boots and a map, not sandals. Run make pack."},
		{docreadutil.BlockParagraph, 0, false, "Red and underlined text, size huge"},
		{docreadutil.BlockListItem, 0, false, "Tent"},
		{docreadutil.BlockListItem, 1, true, "Poles"},
		{docreadutil.BlockListItem, 1, true, "Pegs"},
		{docreadutil.BlockListItem, 0, false, "Stove"},
		{docreadutil.BlockListItem, 0, false, "Booked"},
		{docreadutil.BlockListItem, 1, false, "Pack snacks"},
		{docreadutil.BlockParagraph, 0, false, "The mountains are calling."},
		{docreadutil.BlockParagraph, 0, false, "for i in 1 2; do\n  echo *$i* <b>"},
		{docreadutil.BlockParagraph, 0, false, "See the park site for details."},
		{docreadutil.BlockParagraph, 0, false, "مرحبا بالعالم"},
		{docreadutil.BlockParagraph, 0, false, `1. not a list, *not* bold # \ [x]`},
	}
	if len(got) != len(want) {
		t.Fatalf("read back %d blocks, want %d:\n%+v", len(got), len(want), got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("block %d = %+v, want %+v", i, got[i], want[i])
		}
	}
	if !runs["boots"].Bold || !runs["sandals"].Strike || !runs["underlined"].Underline || !runs["make pack"].Code {
		t.Errorf("formatting = %+v", runs)
	}
	if got := runs["the park site"].Link; got != "https://example.com/park?a=1&b=2" {
		t.Errorf("link = %q", got)
	}
}
