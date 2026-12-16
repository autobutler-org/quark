package docreadutil

// cspell:ignore noembed noframes xmp

import (
	"bufio"
	"context"
	"io"

	"golang.org/x/net/html"
)

// Bounds on what one XHTML chapter may cost, beside [Limits].
const (
	// maxXHTMLDepth bounds how deeply a chapter's elements nest; an element
	// deeper ends the chapter as truncated.
	maxXHTMLDepth = 256
	// maxTokenBytes bounds one token the tokenizer holds: a tag with its
	// attributes, or a script or stylesheet's text. A token past it ends
	// the chapter as truncated.
	maxTokenBytes = 1 << 20
	// splitTextAt is how much text the tokenizer reads before
	// [textSplitter] breaks it, so it never holds a long text node whole.
	splitTextAt = 64 << 10
	// maxParagraphBytes bounds the text one paragraph holds before what it
	// has is placed and the rest continues as a paragraph of its own.
	maxParagraphBytes = 256 << 10
	// maxAnchors bounds the anchors one block carries, and maxAnchorBytes
	// one anchor; a longer id is not an anchor.
	maxAnchors     = 16
	maxAnchorBytes = 128
	// maxAltBytes bounds an image's alternative text.
	maxAltBytes = 1 << 10
	// maxAttrBytes bounds an attribute the reader keeps; a longer one is
	// read as absent.
	maxAttrBytes = 4 << 10
	// maxClasses bounds the classes of one element that styles match.
	maxClasses = 16
	// maxQuoteDepth bounds how deeply block quotes nest.
	maxQuoteDepth = 8
	// maxListLevel bounds a list item's level.
	maxListLevel = 8
	// maxBreaks bounds the line breaks written in a row.
	maxBreaks = 8
	// maxSceneBreakRunes bounds a paragraph read as a scene break.
	maxSceneBreakRunes = 32
)

// XHTMLPackage is the package an XHTML chapter sits in, as [ConvertXHTML]
// sees it. Every href the chapter holds is resolved through it, and only
// the parts it names are referred to or opened.
type XHTMLPackage interface {
	// Resolve resolves an href's path, relative to the chapter and still
	// percent-encoded, to a part the package holds. It reports false for a
	// path that climbs out of the package or names no part.
	Resolve(href string) (part string, ok bool)
	// Spine is the index of a part in the book's reading order, and false
	// when the part is not in it.
	Spine(part string) (int, bool)
	// Open opens a part to read at most limit bytes of it.
	Open(part string, limit int64) (io.ReadCloser, error)
}

// XHTMLParams says which chapter [ConvertXHTML] reads and where it writes.
type XHTMLParams struct {
	// Ctx ends the conversion early when it is done; nil never does.
	Ctx context.Context
	// Source is the chapter's XHTML, read once from start to end.
	Source io.Reader
	// Package resolves what the chapter refers to.
	Package XHTMLPackage
	// Spine is the chapter's own index in the reading order, which a link
	// to an anchor in the same chapter points at.
	Spine int
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the conversion; its Zip field is not used.
	Limits Limits
}

// xhtmlReader reads one XHTML chapter, a token at a time, as blocks.
type xhtmlReader struct {
	blockPlacer
	z     *html.Tokenizer
	pkg   XHTMLPackage
	spine int
	css   *styleSheet
	// stack is the elements open around the current token.
	stack []*xFrame
	// para is the paragraph being read, nil between paragraphs.
	para *xPara
	// space reports that the paragraph has no text yet or that its text
	// ended in white space, so white space read now collapses into it.
	space bool
	// pendingSpace is a collapsed space not yet written, and breaks the
	// line breaks not yet written. Both are written before the next text,
	// so a paragraph never ends in either.
	pendingSpace bool
	breaks       int
	// preStart is set at a <pre>'s start, whose first line break is not
	// its text.
	preStart bool
	// anchors are ids waiting for the next block.
	anchors []string
	// item is the list item whose marker the next paragraph takes.
	item *xItem
	// noteTargets are the anchors in this chapter a note reference points
	// at, so an <aside> among them is read as a note's body.
	noteTargets map[string]bool
}

// xFrame is one open element and what it gives its contents.
type xFrame struct {
	tag     string
	id      string
	classes []string
	props   runProps
	// align is "center", "right" or "" for the reader's choice.
	align   string
	link    string
	locator *Locator
	noteRef bool
	quote   int
	// note is the id of the note body the element sits in.
	note string
	pre  bool
	// skip is a subtree that is not shown; style marks a <style>, whose
	// text is a stylesheet.
	skip, style bool
	// block is an element that ends the paragraph before it and owns the
	// text directly inside it; heading is its level when it is one.
	block   bool
	heading int
	// breakBefore is a page break before the element.
	breakBefore bool
	list        *xList
	item        *xItem
	// table is the table a <table> collects, and flat a <table> nested too
	// deeply, read as its cells' blocks.
	table *xTable
	flat  bool
	// cell is a cell being read, and outer the cell, or nil for the top
	// level, that blocks went to before it or its table began.
	cell  bool
	outer *[]Block
	// anchors are a table's own anchors.
	anchors []string
	// svg is the <svg> the element sits in, and svgRoot marks the <svg>
	// itself.
	svg     *xSVG
	svgRoot bool
}

// xPara is the paragraph being read and the element that owns it.
type xPara struct {
	paragraph
	// owner is the index in the stack of the element whose end closes the
	// paragraph, -1 for none.
	owner int
	// bytes is the text held since the paragraph was last placed.
	bytes int
}

// xList is an open <ul> or <ol>.
type xList struct {
	ordered  bool
	reversed bool
	format   string
	next     int
}

// xItem is a list item whose marker is not yet placed.
type xItem struct {
	ordered bool
	level   int
	marker  string
}

// xTable collects a table's rows; a cell is held by pointer so the blocks
// read into it stay where they are as the table grows.
type xTable struct {
	rows [][]*TableCell
}

// xSVG is what an <svg> holds: the one image it wraps, or something else.
type xSVG struct {
	href          string
	width, height int
	other         bool
}

// xAttrs are the attributes of a start tag the reader looks at.
type xAttrs struct {
	id, name, class, style, href, src, alt, width, height string
	epubType, role, rel, start, typ, value                string
	colspan, rowspan, align                               string
	hidden, reversed                                      bool
}

// xTarget is where an href points: a web URL, a part of the package, or
// the chapter itself.
type xTarget struct {
	// web is an http, https or mailto URL; external is set for any href
	// with a scheme or a host, which is never fetched.
	web      string
	external bool
	// part is a part the package holds, when inPackage; self is the
	// chapter itself.
	part      string
	inPackage bool
	self      bool
	fragment  string
}

// textSplitter passes a chapter's bytes to the tokenizer, breaking text
// that runs past splitTextAt bytes without markup with an empty comment,
// which ends one text token and starts the next.
type textSplitter struct {
	r *bufio.Reader
	// markup is set inside a tag, from its < to its >.
	markup bool
	// run counts the text bytes since the last markup.
	run int
	// entity counts the bytes since an & that no ; has ended, -1 for none,
	// so a break never splits a character reference.
	entity  int
	pending []byte
}

// styleSheet is the rules a chapter's stylesheets set, indexed by what
// their last compound selector names.
type styleSheet struct {
	rules []cssRule
	byID  map[string][]int
	byCls map[string][]int
	byTag map[string][]int
	any   []int
	// bytes and sheets count what has been read, against their bounds.
	bytes  int
	sheets int
	// work is what is left of the matching budget.
	work int
}

// cssRule is one selector and the declarations it sets.
type cssRule struct {
	// selector is the compounds from left to right, each a descendant of
	// the one before.
	selector []cssCompound
	// spec is the selector's specificity.
	spec int
	decl cssDecl
}

// cssCompound is a type, id and class selector together.
type cssCompound struct {
	tag, id string
	classes []string
}

// cssDecl is what a rule, or a style attribute, says that changes
// meaning.
type cssDecl struct {
	run runProps
	// align is set when alignSet.
	align    string
	alignSet bool
	// hide is display: none, on or off; breakBefore is a page break
	// before the element.
	hide, breakBefore opt
}
