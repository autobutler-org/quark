// Package docwriteutil writes a Quark document (.qdoc, a Quill Delta) as a
// file other apps open: a Word document or plain text (#5874), Markdown or a
// web page (#6095). It is the
// opposite direction of docreadutil.
//
// Both writers stream. One line of the document is held at a time, since a
// Delta puts a line's format on the newline that ends it.
package docwriteutil

// cspell:ignore qdoc

import (
	"errors"
	"io"
)

// MaxLineBytes is the most one line of a document, or one insert in it, may
// take in the file. It bounds what an export holds in memory.
const MaxLineBytes = 8 << 20

// runCost is what a run counts for toward [MaxLineBytes] besides its text, so
// that a line of one-letter runs is bounded as well.
const runCost = 256

var (
	// ErrNotDocument is a source that is not a Quark document.
	ErrNotDocument = errors.New("not a Quark document")
	// ErrTooLarge is a document with a line past [MaxLineBytes].
	ErrTooLarge = errors.New("the document is too large to export")
)

// Params is one document to write.
type Params struct {
	// Source is the .qdoc. It is read once, front to back.
	Source io.Reader
	// Out receives the result as the document is read.
	Out io.Writer
	// Title names the document where the format has a place for it: the
	// title of a web page. Other formats leave it out.
	Title string
}

// Result says what an export could not hold.
type Result struct {
	// LeftOut counts the pictures and other embedded objects that were
	// skipped.
	LeftOut int
}

// WriteDocx writes the document as a .docx that Word, Pages, LibreOffice and
// Google Docs open.
//
// Headings, bold, italic, underline, strikethrough, inline code, superscript
// and subscript, text size, text and highlight colors, links, alignment,
// indents, line spacing, right-to-left lines, quotes, code blocks, and
// bulleted, numbered and checked lists with their nesting carry across. A
// checked item is a list item with a ticked box for its bullet. Pictures and
// other embedded objects are left out.
//
// Errors wrap [ErrNotDocument] or [ErrTooLarge] when the source is at fault;
// anything else is a read or write failure.
func WriteDocx(params Params) (Result, error) {
	d := newDocxWriter(params.Out)
	return export(params, d)
}

// WriteText writes the document as UTF-8 plain text, a line per paragraph.
// List items keep a marker ("-", "1.", "[x]") and their nesting, and a link is
// followed by its address. Other formatting, pictures and other embedded
// objects are left out. Errors are those of [WriteDocx].
func WriteText(params Params) (Result, error) {
	return export(params, &textWriter{w: params.Out})
}

// WriteMarkdown writes the document as Markdown: CommonMark, with the
// strikethrough and task list items of GitHub Flavored Markdown.
//
// Headings, bold, italic, strikethrough, inline code, code blocks, quotes,
// links, and bulleted, numbered and checked lists with their nesting carry
// across. Colors, highlight, underline, text size, alignment, indents outside
// a list, pictures and other embedded objects are left out. Text that would
// read as formatting is escaped. Errors are those of [WriteDocx].
func WriteMarkdown(params Params) (Result, error) {
	return export(params, &markdownWriter{w: params.Out, listLevel: -1})
}

// WriteHTML writes the document as one self-contained web page: every style
// is an attribute on the element it styles, and the page refers to nothing
// outside itself, no style sheet, font, script or picture. Only its links
// point elsewhere.
//
// Headings, bold, italic, underline, strikethrough, inline code, superscript
// and subscript, text size, text and highlight colors, links, alignment,
// indents, line spacing, right-to-left lines, quotes, code blocks, and
// bulleted, numbered and checked lists with their nesting carry across.
// Pictures and other embedded objects are left out. [Params.Title] is the
// page's title. Errors are those of [WriteDocx].
func WriteHTML(params Params) (Result, error) {
	return export(params, newHTMLWriter(params.Out, params.Title))
}

func export(params Params, w lineWriter) (Result, error) {
	if params.Source == nil || params.Out == nil {
		return Result{}, errors.New("docwriteutil: Source and Out are required")
	}
	if err := w.begin(); err != nil {
		return Result{}, err
	}
	leftOut, err := walkLines(params.Source, w.line)
	if err != nil {
		return Result{}, err
	}
	return Result{LeftOut: leftOut}, w.end()
}
