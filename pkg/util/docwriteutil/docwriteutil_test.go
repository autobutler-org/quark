package docwriteutil

// cspell:ignore docx qdoc FFEE bolditalicunderstruckupsite

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
)

// docx writes ops as a .docx.
func docx(t *testing.T, ops string) []byte {
	t.Helper()
	var out bytes.Buffer
	if _, err := WriteDocx(Params{Source: strings.NewReader(`{"ops":[` + ops + `]}`), Out: &out}); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

// readBack reads a .docx with the reader behind "Open as Quark doc".
func readBack(t *testing.T, data []byte) []docreadutil.Block {
	t.Helper()
	var out bytes.Buffer
	if _, err := docreadutil.Convert(docreadutil.ConvertParams{
		Source: bytes.NewReader(data), Size: int64(len(data)), Out: &out,
		Format: docreadutil.FormatDOCX, Output: docreadutil.OutputNDJSON,
	}); err != nil {
		t.Fatal(err)
	}
	var blocks []docreadutil.Block
	for _, l := range strings.Split(strings.TrimSpace(out.String()), "\n") {
		var b docreadutil.Block
		if err := json.Unmarshal([]byte(l), &b); err != nil {
			t.Fatal(err)
		}
		if b.Type != "meta" && b.Type != "end" {
			blocks = append(blocks, b)
		}
	}
	return blocks
}

// part reads one part of the package.
func part(t *testing.T, data []byte, name string) string {
	t.Helper()
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	f, err := zr.Open(name)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	body, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return string(body)
}

func TestWriteDocx_ReadsBackTheSame(t *testing.T) {
	t.Parallel()
	blocks := readBack(t, docx(t, `
		{"insert":"Trip"},{"insert":"\n","attributes":{"header":1}},
		{"insert":"plain "},{"insert":"bold","attributes":{"bold":true}},
		{"insert":"italic","attributes":{"italic":true}},
		{"insert":"under","attributes":{"underline":true}},
		{"insert":"struck","attributes":{"strike":true}},
		{"insert":"up","attributes":{"script":"super"}},
		{"insert":"site","attributes":{"link":"https://example.com/a?b=1&c=2"}},{"insert":"\n"},
		{"insert":"middle"},{"insert":"\n","attributes":{"align":"center"}},
		{"insert":"dot"},{"insert":"\n","attributes":{"list":"bullet"}},
		{"insert":"deep"},{"insert":"\n","attributes":{"list":"bullet","indent":1}},
		{"insert":"one"},{"insert":"\n","attributes":{"list":"ordered"}},
		{"insert":"a < b & \"c\" é 😀\n"}`))

	want := []struct {
		kind    docreadutil.BlockType
		level   int
		ordered bool
		align   string
		text    string
	}{
		{docreadutil.BlockHeading, 1, false, "", "Trip"},
		{docreadutil.BlockParagraph, 0, false, "", "plain bolditalicunderstruckupsite"},
		{docreadutil.BlockParagraph, 0, false, "center", "middle"},
		{docreadutil.BlockListItem, 0, false, "", "dot"},
		{docreadutil.BlockListItem, 1, false, "", "deep"},
		{docreadutil.BlockListItem, 0, true, "", "one"},
		{docreadutil.BlockParagraph, 0, false, "", `a < b & "c" é 😀`},
	}
	if len(blocks) != len(want) {
		t.Fatalf("read back %d blocks, want %d: %+v", len(blocks), len(want), blocks)
	}
	for i, w := range want {
		b := blocks[i]
		var text strings.Builder
		for _, r := range b.Runs {
			text.WriteString(r.Text)
		}
		if b.Type != w.kind || b.Level != w.level || b.Ordered != w.ordered || b.Align != w.align || text.String() != w.text {
			t.Errorf("block %d = %+v, want %+v", i, b, w)
		}
	}

	byText := map[string]docreadutil.Run{}
	for _, r := range blocks[1].Runs {
		byText[r.Text] = r
	}
	if !byText["bold"].Bold || !byText["italic"].Italic || !byText["under"].Underline ||
		!byText["struck"].Strike || !byText["up"].Superscript || byText["plain "].Bold {
		t.Errorf("formatting = %+v", blocks[1].Runs)
	}
	if got := byText["site"].Link; got != "https://example.com/a?b=1&c=2" {
		t.Errorf("link = %q", got)
	}
}

func TestWriteDocx_NumberedListsStartOver(t *testing.T) {
	t.Parallel()
	item := `{"insert":"x"},{"insert":"\n","attributes":{"list":"ordered"}},`
	nested := `{"insert":"y"},{"insert":"\n","attributes":{"list":"bullet","indent":1}},`
	var markers []string
	for _, b := range readBack(t, docx(t, item+nested+item+`{"insert":"between\n"},`+item+item+`{"insert":"\n"}`)) {
		if b.Ordered {
			markers = append(markers, b.Marker)
		}
	}
	if want := []string{"1.", "2.", "1.", "2."}; !slices.Equal(markers, want) {
		t.Errorf("markers = %q, want %q", markers, want)
	}
}

func TestWriteDocx_Formatting(t *testing.T) {
	t.Parallel()
	document := part(t, docx(t, `
		{"insert":"red","attributes":{"color":"#f00","background":"#80FFEE00"}},
		{"insert":"big","attributes":{"size":"huge"}},{"insert":"px","attributes":{"size":"20"}},
		{"insert":"code","attributes":{"code":true}},{"insert":"\n","attributes":{"indent":2}},
		{"insert":"todo"},{"insert":"\n","attributes":{"list":"unchecked"}},
		{"insert":"done"},{"insert":"\n","attributes":{"list":"checked"}},
		{"insert":"said"},{"insert":"\n","attributes":{"blockquote":true}},
		{"insert":"a\tb"},{"insert":"\n","attributes":{"code-block":true}},
		{"insert":"one\u2028two\n"},
		{"insert":"bad","attributes":{"link":"javascript:alert(1)","color":"red\"/>"}},{"insert":"\n"}`), "word/document.xml")
	for _, want := range []string{
		`<w:color w:val="FF0000"/>`, `w:fill="FFEE00"`, `<w:sz w:val="55"/>`, `<w:sz w:val="30"/>`,
		`<w:rStyle w:val="InlineCode"/>`, `<w:ind w:left="1440"/>`,
		`<w:numId w:val="2"/>`, `<w:numId w:val="3"/>`,
		`<w:pStyle w:val="Quote"/>`, `<w:pStyle w:val="Code"/>`,
		`a</w:t><w:tab/><w:t xml:space="preserve">b`, `one</w:t><w:br/><w:t xml:space="preserve">two`,
	} {
		if !strings.Contains(document, want) {
			t.Errorf("no %s in %s", want, document)
		}
	}
	for _, never := range []string{"javascript", `red"`, "w:hyperlink"} {
		if strings.Contains(document, never) {
			t.Errorf("%s in %s", never, document)
		}
	}
}

func TestWriteDocx_EveryPartIsXML(t *testing.T) {
	t.Parallel()
	data := docx(t, `{"insert":"a\u0001b","attributes":{"link":"https://x.org/?a=\"<>&"}},{"insert":"\n","attributes":{"list":"ordered"}}`)
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range zr.File {
		dec := xml.NewDecoder(strings.NewReader(part(t, data, f.Name)))
		for {
			if _, err := dec.Token(); errors.Is(err, io.EOF) {
				break
			} else if err != nil {
				t.Fatalf("%s: %v", f.Name, err)
			}
		}
	}
}

func TestExport_LeavesOutWhatItCannotHold(t *testing.T) {
	t.Parallel()
	src := `{"ops":[{"insert":"a"},{"insert":{"image":"x.png"}},{"insert":"b\n"}]}`
	for name, write := range map[string]func(Params) (Result, error){
		"docx": WriteDocx, "text": WriteText, "markdown": WriteMarkdown, "html": WriteHTML,
	} {
		var out bytes.Buffer
		result, err := write(Params{Source: strings.NewReader(src), Out: &out})
		if err != nil || result.LeftOut != 1 {
			t.Errorf("%s: result = %+v, %v", name, result, err)
		}
	}
}

func TestWriteText(t *testing.T) {
	t.Parallel()
	src := `{"ops":[{"insert":"Trip"},{"insert":"\n","attributes":{"header":1}},
		{"insert":"see "},{"insert":"the ","attributes":{"link":"example.com/x"}},{"insert":"site","attributes":{"link":"example.com/x","bold":true}},{"insert":"\n"},
		{"insert":"https://a.org","attributes":{"link":"https://a.org"}},{"insert":"\n\n"},
		{"insert":"one"},{"insert":"\n","attributes":{"list":"ordered"}},
		{"insert":"in"},{"insert":"\n","attributes":{"list":"ordered","indent":1}},
		{"insert":"two"},{"insert":"\n","attributes":{"list":"ordered"}},
		{"insert":"dot"},{"insert":"\n","attributes":{"list":"bullet"}},
		{"insert":"done"},{"insert":"\n","attributes":{"list":"checked"}},
		{"insert":"todo"},{"insert":"\n","attributes":{"list":"unchecked"}},
		{"insert":"no newline"}]}`
	var out bytes.Buffer
	if _, err := WriteText(Params{Source: strings.NewReader(src), Out: &out}); err != nil {
		t.Fatal(err)
	}
	want := "Trip\nsee the site (https://example.com/x)\nhttps://a.org\n\n" +
		"1. one\n  1. in\n2. two\n- dot\n[x] done\n[ ] todo\nno newline\n"
	if out.String() != want {
		t.Errorf("text = %q\nwant   %q", out.String(), want)
	}
}

func TestExport_Sources(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		src  io.Reader
		want error
	}{
		"empty file":     {strings.NewReader(""), nil},
		"no ops":         {strings.NewReader(`{"title":"x"}`), nil},
		"not JSON":       {strings.NewReader("hello"), ErrNotDocument},
		"a list":         {strings.NewReader("[]"), ErrNotDocument},
		"cut short":      {strings.NewReader(`{"ops":[{"insert":"a`), ErrNotDocument},
		"ops not a list": {strings.NewReader(`{"ops":{}}`), ErrNotDocument},
		"a huge insert":  {io.MultiReader(strings.NewReader(`{"ops":[{"insert":"`), &endless{}), ErrTooLarge},
		"a huge line":    {io.MultiReader(strings.NewReader(`{"ops":[{"insert":"a"}`), &endless{text: `,{"insert":"a"}`}), ErrTooLarge},
	} {
		if _, err := WriteText(Params{Source: tc.src, Out: io.Discard}); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
	}
}

func TestWriteDocx_FailedWrite(t *testing.T) {
	t.Parallel()
	src := io.MultiReader(strings.NewReader(`{"ops":[{"insert":"a\n"}`), &endless{text: `,{"insert":"a\n"}`})
	if _, err := WriteDocx(Params{Source: src, Out: failingWriter{}}); !errors.Is(err, os.ErrClosed) {
		t.Errorf("err = %v, want the writer's own", err)
	}
}

// endless repeats text, or "a", forever.
type endless struct {
	text string
	at   int
}

func (e *endless) Read(p []byte) (int, error) {
	if e.text == "" {
		e.text = "a"
	}
	for i := range p {
		p[i] = e.text[e.at%len(e.text)]
		e.at++
	}
	return len(p), nil
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, os.ErrClosed }
