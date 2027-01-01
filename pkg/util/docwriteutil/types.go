package docwriteutil

import (
	"archive/zip"
	"bufio"
	"encoding/json"
	"io"
)

// lineWriter is one of the formats a document is written in.
type lineWriter interface {
	begin() error
	line(l line) error
	end() error
}

// line is one line of a document: its runs of text and the line's own format.
type line struct {
	runs  []run
	attrs attributes
}

// run is text with one format.
type run struct {
	text  string
	attrs attributes
}

// attributes are a Delta op's, on a run or on the newline that ends a line.
// Values keep the shape the file has, since an editor may write a size as a
// number or as text.
type attributes map[string]any

// deltaOp is one insert: a string, or an object for anything embedded.
type deltaOp struct {
	Insert     json.RawMessage `json:"insert"`
	Attributes attributes      `json:"attributes"`
}

// opReader fails once a single op reads more than [MaxLineBytes].
type opReader struct {
	r    io.Reader
	left int64
}

// textWriter writes plain text.
type textWriter struct {
	w       io.Writer
	numbers listNumbers
}

// listNumbers counts the numbered items of the list being written, by level.
type listNumbers [maxListLevel + 1]int

// markdownWriter writes Markdown (CommonMark, with the strikethrough and task
// list items of GitHub Flavored Markdown).
type markdownWriter struct {
	w       io.Writer
	numbers listNumbers
	// prev is the kind of the line before, and written whether any block has
	// been written, which the next one is parted from by a blank line.
	prev    int
	written bool
	// listLevel is the level of the list item before, -1 outside a list.
	listLevel int
}

// htmlWriter writes one self-contained web page.
type htmlWriter struct {
	w     *bufio.Writer
	title string
	// lists are the lists open around the line being written, outermost
	// first, and inCode is whether a code block is open.
	lists  []htmlList
	inCode bool
}

// htmlList is one open list: "ul", "ol" or "check", and whether its last item
// is still open to hold a list nested in it.
type htmlList struct {
	kind     string
	itemOpen bool
}

// docxWriter writes a .docx: the document part as the lines arrive, then the
// parts that depend on what was in them.
type docxWriter struct {
	zw   *zip.Writer
	body *bufio.Writer
	// links maps an address to its relationship id, and urls lists them in
	// order.
	links map[string]string
	urls  []string
	// inList is whether the line before was a list item, and orderedLists
	// counts the lists so far, which each number from one.
	inList       bool
	orderedLists int
}
