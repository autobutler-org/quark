package docreadutil

// cspell:ignore noembed noframes xmp noteref rearnote dingbat applet frameset hgroup fieldset datalist samp

import (
	"bufio"
	"errors"
	"io"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"golang.org/x/net/html"
)

// splitMark is what [textSplitter] breaks a long text with: an empty
// comment, which the reader never sees.
const splitMark = "<!---->"

// blockTags are the elements that end the paragraph before them and own
// the text directly inside them.
var blockTags = setOf("html", "body", "address", "article", "aside", "blockquote", "center", "dd", "details",
	"dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5",
	"h6", "header", "hgroup", "hr", "legend", "li", "main", "menu", "nav", "noscript", "ol", "p", "plaintext",
	"pre", "section", "summary", "table", "caption", "thead", "tbody", "tfoot", "tr", "td", "th", "ul", "xmp")

// voidTags never have contents or an end tag.
var voidTags = setOf("area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
	"source", "track", "wbr")

// rawTextTags are the elements the tokenizer reads the contents of as text.
var rawTextTags = setOf("iframe", "noembed", "noframes", "noscript", "plaintext", "script", "style", "textarea",
	"title", "xmp")

// hiddenTags are never shown, and nothing is said about them: the head,
// form controls outside a form, ruby annotations, and the cases of an
// epub:switch, whose default is shown.
var hiddenTags = setOf("head", "title", "template", "rt", "rp", "epub:case", "input", "button", "select",
	"textarea", "noembed", "noframes", "datalist", "map", "colgroup", "col")

// omittedTags are never shown, executed or fetched, and leave an omitted
// block where they were.
var omittedTags = map[string]string{
	"script": "script", "iframe": "embedded document", "frame": "embedded document",
	"frameset": "embedded document", "object": "embedded object", "embed": "embedded object",
	"applet": "embedded object", "video": "video", "audio": "audio clip", "form": "form",
	"math": "equation", "canvas": "drawing",
}

// tagProps is the formatting an element gives its text before any style.
var tagProps = map[string]runProps{
	"b": {bold: optOn}, "strong": {bold: optOn}, "th": {bold: optOn}, "dt": {bold: optOn},
	"i": {italic: optOn}, "em": {italic: optOn}, "cite": {italic: optOn}, "var": {italic: optOn}, "dfn": {italic: optOn},
	"u": {underline: optOn}, "ins": {underline: optOn},
	"s": {strike: optOn}, "strike": {strike: optOn}, "del": {strike: optOn},
	"code": {code: optOn}, "kbd": {code: optOn}, "samp": {code: optOn}, "tt": {code: optOn},
	"pre": {code: optOn}, "xmp": {code: optOn}, "plaintext": {code: optOn},
	"sup": {sup: optOn, sub: optOff}, "sub": {sub: optOn, sup: optOff},
}

// svgParts are the elements an <svg> may hold besides its image and still
// be read as that image.
var svgParts = setOf("g", "title", "desc", "metadata")

// The epub:type and role values of a note reference and a note body.
var (
	noteRefTypes  = []string{"noteref", "doc-noteref"}
	noteBodyTypes = []string{"footnote", "endnote", "note", "rearnote", "doc-footnote", "doc-endnote"}
)

// setOf is a set of names.
func setOf(names ...string) map[string]bool {
	m := make(map[string]bool, len(names))
	for _, n := range names {
		m[n] = true
	}
	return m
}

// ConvertXHTML reads one XHTML chapter of a book and writes it as the
// NDJSON block stream (see the package doc), one block per line, never
// holding the chapter whole.
//
// The chapter is untrusted, and it becomes a closed set of blocks: nothing
// it holds is executed, fetched or passed through as markup. Scripts,
// frames, embedded objects, forms, audio, video and equations become
// omitted blocks; an image named by a URL becomes an external image block
// that names nothing; a link survives as a web URL only when it is http,
// https or mailto, and as a [Locator] only when it points at a part of the
// reading order. The chapter's stylesheets are read for what changes
// meaning, a small bounded subset: emphasis, weight, decoration, small
// caps, raised and lowered text, centered and right-aligned text, hidden
// elements and page breaks, matched by type, class, id and descendant
// selectors.
//
// The markup is read leniently, as HTML is: an end tag closes what is open
// inside it, and a chapter that ends with elements open ends them. Elements
// nested past a bound, a token past a bound, or an output limit end the
// chapter as truncated. A failure to read Source is returned as it is,
// leaving the stream without its end line.
func ConvertXHTML(params XHTMLParams) (ConvertResult, error) {
	if params.Source == nil || params.Out == nil || params.Package == nil {
		return ConvertResult{}, errors.New("docreadutil: ConvertXHTML needs a Source, a Package and an Out")
	}
	e := newEmitter(ConvertParams{Ctx: params.Ctx, Format: FormatEPUB, Output: OutputNDJSON, Out: params.Out, Limits: params.Limits})
	return e.run(func() error { return readXHTML(e, params) })
}

// readXHTML reads a chapter through to its end, or to a limit.
func readXHTML(e *emitter, params XHTMLParams) error {
	r := &xhtmlReader{
		blockPlacer: blockPlacer{e: e},
		pkg:         params.Package,
		spine:       params.Spine,
		css:         newStyleSheet(),
		noteTargets: map[string]bool{},
	}
	r.z = html.NewTokenizer(newTextSplitter(params.Source))
	r.z.SetMaxBuf(maxTokenBytes)
	err := r.read()
	if err != nil && !errors.Is(err, errTruncated) {
		return err
	}
	// What is still open ends with the chapter, a limit having cut it
	// short or not, so a paragraph or a table read so far is placed.
	if cerr := r.popTo(0); cerr != nil && !errors.Is(cerr, errTruncated) {
		return cerr
	}
	if cerr := r.closePara(); cerr != nil && !errors.Is(cerr, errTruncated) {
		return cerr
	}
	return err
}

// read reads tokens until the chapter ends.
func (r *xhtmlReader) read() error {
	for {
		tt := r.z.Next()
		var err error
		switch tt {
		case html.ErrorToken:
			err = r.z.Err()
			switch {
			case errors.Is(err, io.EOF):
				return nil
			case errors.Is(err, html.ErrBufferExceeded):
				r.e.truncated = true
				return errTruncated
			}
			return xmlError(err)
		case html.TextToken:
			err = r.text(r.z.Text())
		case html.StartTagToken, html.SelfClosingTagToken:
			name, hasAttr := r.z.TagName()
			tag := string(name)
			self := tt == html.SelfClosingTagToken || voidTags[tag]
			if (self && rawTextTags[tag]) || tag == "noscript" {
				// <script/> has no contents to read as text, and a
				// <noscript>'s are markup, shown since no script runs.
				r.z.NextIsNotRawText()
			}
			err = r.start(tag, r.attrs(hasAttr), self)
		case html.EndTagToken:
			name, _ := r.z.TagName()
			err = r.end(string(name))
		}
		if err != nil {
			return err
		}
	}
}

// attrs reads the attributes of the start tag just read that the reader
// looks at. One longer than maxAttrBytes reads as absent.
func (r *xhtmlReader) attrs(more bool) xAttrs {
	var a xAttrs
	for more {
		var key, val []byte
		key, val, more = r.z.TagAttr()
		if len(val) > maxAttrBytes {
			continue
		}
		v := string(val)
		switch string(key) {
		case "id":
			a.id = v
		case "name":
			a.name = v
		case "class":
			a.class = v
		case "style":
			a.style = v
		case "href", "xlink:href":
			a.href = v
		case "src":
			a.src = v
		case "alt":
			a.alt = v
		case "width":
			a.width = v
		case "height":
			a.height = v
		case "epub:type":
			a.epubType = v
		case "role":
			a.role = v
		case "rel":
			a.rel = v
		case "start":
			a.start = v
		case "type":
			a.typ = v
		case "value":
			a.value = v
		case "colspan":
			a.colspan = v
		case "rowspan":
			a.rowspan = v
		case "align":
			a.align = v
		case "hidden":
			a.hidden = true
		case "reversed":
			a.reversed = true
		}
	}
	return a
}

// top is the innermost open element, nil outside every element.
func (r *xhtmlReader) top() *xFrame {
	if len(r.stack) == 0 {
		return nil
	}
	return r.stack[len(r.stack)-1]
}

// push opens an element. One nested past maxXHTMLDepth ends the chapter.
func (r *xhtmlReader) push(f *xFrame) error {
	if len(r.stack) >= maxXHTMLDepth {
		r.e.truncated = true
		return errTruncated
	}
	r.stack = append(r.stack, f)
	return nil
}

// start reads a start tag.
func (r *xhtmlReader) start(tag string, a xAttrs, self bool) error {
	switch tag {
	case "link":
		r.stylesheet(a)
		return nil
	case "style":
		return r.open(&xFrame{tag: tag, skip: true, style: true}, self)
	}
	if parent := r.top(); parent != nil && parent.skip {
		if parent.svg != nil {
			parent.svg.child(tag, a)
		}
		return r.open(&xFrame{tag: tag, skip: true, svg: parent.svg}, self)
	}
	if blockTags[tag] {
		if err := r.closeImplied(tag); err != nil {
			return err
		}
	}
	f := r.frame(tag, a)
	if f.skip {
		return r.open(f, self)
	}
	if what, ok := omittedTags[tag]; ok {
		f.skip = true
		if err := r.omit(r.current(), what); err != nil {
			return err
		}
		r.afterSplit()
		return r.open(f, self)
	}
	if f.block || tag == "hr" {
		if err := r.closePara(); err != nil {
			return err
		}
	}
	switch tag {
	case "br":
		if r.para != nil {
			r.breaks = min(r.breaks+1, maxBreaks)
			r.pendingSpace, r.space = false, true
		}
		return nil
	case "hr":
		anchors := append(r.takeAnchors(), r.anchorOf(a)...)
		return r.split(nil, Block{Type: BlockSceneBreak, Quote: f.quote, Note: f.note, Anchors: anchors})
	case "img":
		return r.image(a.src, a.alt, a.width, a.height, f, r.anchorOf(a))
	case "svg":
		f.skip, f.svgRoot = true, true
		f.svg = &xSVG{width: imagePixels(a.width), height: imagePixels(a.height)}
		r.anchor(a.id)
		return r.open(f, self)
	case "pre", "xmp", "plaintext":
		r.preStart = true
	}
	r.anchor(a.id)
	if tag == "a" {
		r.anchor(a.name)
	}
	if err := r.structure(f, a); err != nil {
		return err
	}
	return r.open(f, self)
}

// open pushes an element, and closes it at once when it is empty.
func (r *xhtmlReader) open(f *xFrame, self bool) error {
	if err := r.push(f); err != nil {
		return err
	}
	if self {
		return r.popTo(len(r.stack) - 1)
	}
	return nil
}

// frame builds an element's frame: what it inherits from the element it
// sits in, its own formatting, and what the stylesheets say of it.
func (r *xhtmlReader) frame(tag string, a xAttrs) *xFrame {
	f := &xFrame{tag: tag, id: a.id, block: blockTags[tag]}
	if parent := r.top(); parent != nil {
		f.props, f.align, f.link, f.locator, f.noteRef = parent.props, parent.align, parent.link, parent.locator, parent.noteRef
		f.quote, f.note, f.pre = parent.quote, parent.note, parent.pre
	}
	if hiddenTags[tag] || a.hidden {
		f.skip = true
		return f
	}
	for _, c := range strings.Fields(a.class) {
		if len(f.classes) < maxClasses && !slices.Contains(f.classes, c) {
			f.classes = append(f.classes, c)
		}
	}
	f.props = f.props.over(tagProps[tag])
	switch {
	case tag == "center":
		f.align = "center"
	case f.block && a.align != "":
		f.align = attrAlign(strings.ToLower(a.align))
	}
	decl := r.css.compute(r.stack, f)
	if a.style != "" && len(a.style) <= r.css.room() {
		r.css.bytes += len(a.style)
		decl = decl.over(parseDeclarations(a.style))
	}
	if decl.hide == optOn {
		f.skip = true
		return f
	}
	f.props = f.props.over(decl.run)
	if decl.alignSet {
		f.align = decl.align
	}
	f.pre = f.pre || tag == "pre" || tag == "xmp" || tag == "plaintext"
	if level := headingLevel(tag); level > 0 {
		f.heading = level
	}
	if tag == "blockquote" {
		f.quote = min(f.quote+1, maxQuoteDepth)
	}
	if f.id != "" && (hasToken(a.epubType, noteBodyTypes...) || hasToken(a.role, noteBodyTypes...) ||
		(tag == "aside" && r.noteTargets[f.id])) {
		f.note = f.id
	}
	if tag == "a" && a.href != "" {
		r.link(f, a)
	}
	f.breakBefore = decl.breakBefore == optOn && f.block
	return f
}

// structure does what a block element does as it opens: a page break
// before it, a list, a list item, a table, a row or a cell.
func (r *xhtmlReader) structure(f *xFrame, a xAttrs) error {
	// A chapter starts on a page of its own already.
	if f.breakBefore && r.e.blocks > 0 {
		if err := r.pageBreak(nil); err != nil {
			return err
		}
	}
	switch f.tag {
	case "ul", "ol", "menu", "dir":
		f.list = &xList{ordered: f.tag == "ol", reversed: a.reversed, format: listFormat(a.typ), next: 1}
		if n, err := strconv.Atoi(strings.TrimSpace(a.start)); err == nil {
			f.list.next = min(max(n, -1_000_000), 1_000_000)
		}
	case "li":
		f.item = r.listItem(a)
		r.item = f.item
	case "table":
		return r.table(f)
	case "tr":
		if t := r.nearestTable(); t != nil {
			if err := r.e.charge(rowOverhead); err != nil {
				return err
			}
			t.rows = append(t.rows, nil)
		}
	case "td", "th":
		return r.openCell(f, a)
	}
	return nil
}

// end reads an end tag: it closes the innermost open element of that
// name, and every element open inside it. An end tag that matches nothing
// open is ignored.
func (r *xhtmlReader) end(tag string) error {
	for i := len(r.stack) - 1; i >= 0; i-- {
		if r.stack[i].tag == tag {
			return r.popTo(i)
		}
	}
	return nil
}

// closeImplied closes what a block element's start implies is closed, as
// HTML reads it: an open paragraph, or a list item, term, row or cell
// before a sibling.
func (r *xhtmlReader) closeImplied(tag string) error {
	names, bounds := impliedP, blockTags
	switch tag {
	case "li":
		names, bounds = impliedLi, listBounds
	case "dt", "dd":
		names, bounds = impliedDt, termBounds
	case "tr":
		names, bounds = impliedTr, tableBounds
	case "td", "th":
		names, bounds = impliedTd, rowBounds
	case "thead", "tbody", "tfoot", "caption":
		names, bounds = impliedSection, tableBounds
	}
	for i := len(r.stack) - 1; i >= 0; i-- {
		switch f := r.stack[i]; {
		case names[f.tag]:
			return r.popTo(i)
		case bounds[f.tag]:
			return nil
		}
	}
	return nil
}

// What a block element's start closes, and where the search for it stops.
var (
	impliedP       = setOf("p")
	impliedLi      = setOf("li")
	impliedDt      = setOf("dt", "dd")
	impliedTr      = setOf("tr", "caption")
	impliedTd      = setOf("td", "th")
	impliedSection = setOf("thead", "tbody", "tfoot", "caption")
	listBounds     = setOf("ul", "ol", "menu", "dir", "table", "td", "th")
	termBounds     = setOf("dl", "table", "td", "th")
	tableBounds    = setOf("table")
	rowBounds      = setOf("tr", "table")
)

// popTo closes the elements open from the innermost out to index i. Each is
// closed even when an earlier one fails; the first failure is returned.
func (r *xhtmlReader) popTo(i int) error {
	var first error
	for len(r.stack) > i {
		if err := r.pop(); err != nil && first == nil {
			first = err
		}
	}
	return first
}

// pop closes the innermost open element: the paragraph it owns, then
// whatever it was collecting.
func (r *xhtmlReader) pop() error {
	n := len(r.stack) - 1
	f := r.stack[n]
	var err error
	if r.para != nil && r.para.owner >= n {
		err = r.closePara()
	}
	if f.item != nil && r.item == f.item {
		r.item = nil
	}
	switch {
	case f.cell:
		r.cell = f.outer
	case f.table != nil:
		r.tableDepth--
		r.cell = f.outer
		if placeErr := r.placeTable(f); err == nil {
			err = placeErr
		}
	case f.flat:
		r.tableDepth--
	case f.svgRoot:
		if svgErr := r.placeSVG(f); err == nil {
			err = svgErr
		}
	}
	r.stack = r.stack[:n]
	return err
}

// text reads character data.
func (r *xhtmlReader) text(data []byte) error {
	f := r.top()
	if f != nil && f.skip {
		if f.style {
			r.css.add(string(data))
		}
		return nil
	}
	pre := f != nil && f.pre
	if pre && r.preStart {
		data = trimLeadingNewline(data)
	}
	r.preStart = false
	if r.para == nil {
		if len(data) == 0 || (!pre && isHTMLSpace(data)) {
			return nil
		}
		if err := r.openPara(); err != nil {
			return err
		}
	}
	return r.add(r.collapse(data, pre))
}

// openPara opens a paragraph, owned by the innermost block element: a
// heading for a heading, a list item for the first paragraph of one, and
// otherwise a paragraph.
func (r *xhtmlReader) openPara() error {
	if err := r.e.admit(); err != nil {
		return err
	}
	if err := r.e.charge(blockOverhead); err != nil {
		return err
	}
	owner := len(r.stack) - 1
	for owner >= 0 && !r.stack[owner].block {
		owner--
	}
	b := Block{Type: BlockParagraph}
	if owner >= 0 {
		f := r.stack[owner]
		b.Align, b.Quote, b.Note = f.align, f.quote, f.note
		if f.heading > 0 {
			b.Type, b.Level = BlockHeading, f.heading
		}
	}
	if item := r.item; item != nil && b.Type == BlockParagraph {
		b.Type, b.Ordered, b.Level, b.Marker = BlockListItem, item.ordered, item.level, item.marker
		r.item = nil
	}
	b.Anchors = r.takeAnchors()
	r.para = &xPara{paragraph: paragraph{block: b, admitted: true}, owner: owner}
	r.space, r.pendingSpace, r.breaks = true, false, 0
	return nil
}

// collapse folds white space as HTML does outside <pre>: a run of spaces,
// tabs and line ends is one space, written only before more text. The line
// breaks and the space pending from before come first.
func (r *xhtmlReader) collapse(data []byte, pre bool) string {
	var sb strings.Builder
	sb.Grow(len(data))
	for _, b := range data {
		if !pre && isSpaceByte(b) {
			if !r.space {
				r.pendingSpace = true
			}
			r.space = true
			continue
		}
		if b == '\r' {
			continue
		}
		switch {
		case r.breaks > 0:
			sb.WriteString(strings.Repeat("\n", r.breaks))
		case r.pendingSpace:
			sb.WriteByte(' ')
		}
		r.breaks, r.pendingSpace, r.space = 0, false, false
		sb.WriteByte(b)
	}
	return sb.String()
}

// add adds text to the paragraph, formatted as the innermost element
// says. A paragraph that has grown past maxParagraphBytes is placed, and
// what follows continues it as a paragraph of its own.
func (r *xhtmlReader) add(s string) error {
	if s == "" {
		return nil
	}
	var run Run
	if f := r.top(); f != nil {
		run = f.props.run("", f.link)
		run.Locator, run.NoteRef = f.locator, f.noteRef
	}
	p := &r.para.paragraph
	if p.open && p.cur != run && s[0] == ' ' && !decorated(p.cur) {
		// The space between two runs goes with the plainer of them, so a
		// link or an underline does not start with one.
		if err := r.addText(p, p.cur, " "); err != nil {
			return err
		}
		s = s[1:]
	}
	if err := r.addText(p, run, s); err != nil {
		return err
	}
	if r.para.bytes += len(s); r.para.bytes >= maxParagraphBytes {
		r.para.bytes = 0
		return r.flush(&r.para.paragraph)
	}
	return nil
}

// closePara places the paragraph being read, if any: as a scene break when
// it is nothing but asterisks or a dingbat.
func (r *xhtmlReader) closePara() error {
	p := r.para
	if p == nil {
		return nil
	}
	r.para = nil
	p.commit()
	// The line break a <pre> ends with is not its text.
	if n := len(p.block.Runs); n > 0 {
		last := &p.block.Runs[n-1]
		if last.Text = strings.TrimRight(last.Text, "\n"); last.Text == "" {
			p.block.Runs = p.block.Runs[:n-1]
		}
	}
	if !p.placed && sceneBreak(p.block.Runs) {
		b := p.block
		return r.put(Block{Type: BlockSceneBreak, Quote: b.Quote, Note: b.Note, Anchors: b.Anchors})
	}
	if len(p.block.Runs) == 0 {
		return nil
	}
	return r.closeParagraph(&p.paragraph)
}

// decorated reports a run whose formatting shows on a space: a link, an
// underline or a strike.
func decorated(r Run) bool {
	return r.Link != "" || r.Locator != nil || r.Underline || r.Strike
}

// current is the paragraph being read, for a split, or nil.
func (r *xhtmlReader) current() *paragraph {
	if r.para == nil {
		return nil
	}
	return &r.para.paragraph
}

// afterSplit starts the rest of a paragraph a block split as if it were
// new, so white space before the split does not lead it.
func (r *xhtmlReader) afterSplit() {
	r.space, r.pendingSpace, r.breaks = true, false, 0
}

// anchor keeps an element's id for the block it starts in: the paragraph
// being read, or else the next block placed.
func (r *xhtmlReader) anchor(id string) {
	if id == "" || len(id) > maxAnchorBytes {
		return
	}
	anchors := &r.anchors
	if r.para != nil {
		anchors = &r.para.block.Anchors
	}
	if len(*anchors) < maxAnchors {
		*anchors = append(*anchors, id)
	}
}

// anchorOf is a void element's own id as an anchor of the block it is.
func (r *xhtmlReader) anchorOf(a xAttrs) []string {
	if a.id == "" || len(a.id) > maxAnchorBytes {
		return nil
	}
	return []string{a.id}
}

// takeAnchors hands the waiting anchors to a block.
func (r *xhtmlReader) takeAnchors() []string {
	anchors := r.anchors
	r.anchors = nil
	return anchors
}

// link sets what an <a> links to: a web URL, or a place in the book. A
// link that points at neither is plain text. A note reference is a link
// marked as one.
func (r *xhtmlReader) link(f *xFrame, a xAttrs) {
	t := r.resolve(a.href)
	f.link, f.locator, f.noteRef = "", nil, false
	switch {
	case t.web != "":
		f.link = t.web
		return
	case t.self:
		f.locator = &Locator{Spine: r.spine, Anchor: t.fragment}
	case t.inPackage:
		spine, ok := r.pkg.Spine(t.part)
		if !ok {
			return
		}
		f.locator = &Locator{Spine: spine, Anchor: t.fragment}
	default:
		return
	}
	if hasToken(a.epubType, noteRefTypes...) || hasToken(a.role, noteRefTypes...) {
		f.noteRef = true
		if f.locator.Spine == r.spine && f.locator.Anchor != "" && len(r.noteTargets) < r.e.limits.MaxDefinitions {
			r.noteTargets[f.locator.Anchor] = true
		}
	}
}

// resolve reads an href: a URL with a scheme or a host, a fragment of the
// chapter itself, or a part of the package with a fragment.
func (r *xhtmlReader) resolve(href string) xTarget {
	href = strings.TrimSpace(href)
	if href == "" || len(href) > maxLinkLength {
		return xTarget{}
	}
	ref, fragment, _ := strings.Cut(href, "#")
	if f, err := url.PathUnescape(fragment); err == nil {
		fragment = f
	}
	if len(fragment) > maxAnchorBytes {
		fragment = ""
	}
	if ref == "" {
		return xTarget{self: true, fragment: fragment}
	}
	u, err := url.Parse(ref)
	if err != nil {
		return xTarget{}
	}
	if u.Scheme != "" || u.Host != "" || strings.HasPrefix(ref, "//") {
		return xTarget{web: safeLink(href), external: true}
	}
	ref, _, _ = strings.Cut(ref, "?")
	part, ok := r.pkg.Resolve(ref)
	return xTarget{part: part, inPackage: ok, fragment: fragment}
}

// image places an image the chapter names: a part of the package, or a
// URL, which is never fetched and is not passed on. An image the package
// does not hold is an omitted one.
func (r *xhtmlReader) image(src, alt, width, height string, f *xFrame, anchors []string) error {
	b := Block{Type: BlockImage, Alt: clipText(alt, maxAltBytes), Width: imagePixels(width), Height: imagePixels(height),
		Anchors: anchors}
	if f != nil {
		b.Quote, b.Note = f.quote, f.note
	}
	switch t := r.resolve(src); {
	case t.external:
		r.e.warnings.count("linked image")
		b.External = true
	case t.inPackage:
		b.Part = t.part
	default:
		err := r.omit(r.current(), "image")
		r.afterSplit()
		return err
	}
	if r.para == nil {
		b.Anchors = append(r.takeAnchors(), b.Anchors...)
	}
	err := r.split(r.current(), b)
	r.afterSplit()
	return err
}

// stylesheet reads a stylesheet a <link> names inside the package, within
// what is left of the chapter's stylesheet budget. One that cannot be read
// is no stylesheet.
func (r *xhtmlReader) stylesheet(a xAttrs) {
	if !hasToken(a.rel, "stylesheet") || hasToken(a.rel, "alternate") || r.css.sheets >= maxStylesheets {
		return
	}
	t := r.resolve(a.href)
	room := r.css.room()
	if !t.inPackage || room <= 0 {
		return
	}
	r.css.sheets++
	rc, err := r.pkg.Open(t.part, int64(room))
	if err != nil {
		return
	}
	defer rc.Close()
	// A stylesheet is bounded by room, which is ours, not the book's.
	data, err := io.ReadAll(io.LimitReader(rc, int64(room)))
	if err == nil {
		r.css.add(string(data))
	}
}

// listItem is the marker a list item takes from the list it is in.
func (r *xhtmlReader) listItem(a xAttrs) *xItem {
	var list *xList
	level := -1
	for i := len(r.stack) - 1; i >= 0; i-- {
		if l := r.stack[i].list; l != nil {
			if list == nil {
				list = l
			}
			level++
		}
	}
	item := &xItem{level: min(max(level, 0), maxListLevel), marker: bullet(level)}
	if list == nil || !list.ordered {
		return item
	}
	if n, err := strconv.Atoi(strings.TrimSpace(a.value)); err == nil {
		list.next = min(max(n, -1_000_000), 1_000_000)
	}
	item.ordered, item.marker = true, formatNumber(list.next, list.format)+"."
	if list.reversed {
		list.next--
	} else {
		list.next++
	}
	return item
}

// bullet is an unordered item's marker at a level.
func bullet(level int) string {
	switch {
	case level <= 0:
		return "•"
	case level == 1:
		return "◦"
	}
	return "▪"
}

// listFormat maps an <ol type> to a number format.
func listFormat(typ string) string {
	switch typ {
	case "a":
		return "lowerLetter"
	case "A":
		return "upperLetter"
	case "i":
		return "lowerRoman"
	case "I":
		return "upperRoman"
	}
	return "decimal"
}

// table opens a <table>, or reads one nested too deeply as its cells'
// blocks.
func (r *xhtmlReader) table(f *xFrame) error {
	r.tableDepth++
	if r.tableDepth > r.e.limits.MaxTableDepth {
		f.flat = true
		return nil
	}
	if err := r.e.admit(); err != nil {
		r.tableDepth--
		return err
	}
	if err := r.e.charge(blockOverhead); err != nil {
		r.tableDepth--
		return err
	}
	f.table, f.outer, f.anchors = &xTable{}, r.cell, r.takeAnchors()
	return nil
}

// nearestTable is the table the innermost table element belongs to, or
// nil outside one or inside one read flat.
func (r *xhtmlReader) nearestTable() *xTable {
	for i := len(r.stack) - 1; i >= 0; i-- {
		if f := r.stack[i]; f.table != nil || f.flat {
			return f.table
		}
	}
	return nil
}

// openCell opens a <td> or <th> into the table's last row, starting one when
// there is none.
func (r *xhtmlReader) openCell(f *xFrame, a xAttrs) error {
	t := r.nearestTable()
	if t == nil {
		return nil
	}
	if err := r.e.charge(cellOverhead); err != nil {
		return err
	}
	if len(t.rows) == 0 {
		t.rows = append(t.rows, nil)
	}
	c := &TableCell{ColSpan: clampAtoi(a.colspan, 1, maxSpan), RowSpan: clampAtoi(a.rowspan, 1, maxRowSpan), Blocks: []Block{}}
	last := len(t.rows) - 1
	t.rows[last] = append(t.rows[last], c)
	f.cell, f.outer = true, r.cell
	r.cell = &c.Blocks
	return nil
}

// placeTable places a finished table, its spans cut to the rows it has.
func (r *xhtmlReader) placeTable(f *xFrame) error {
	rows := make([]TableRow, 0, len(f.table.rows))
	for i, row := range f.table.rows {
		cells := make([]TableCell, 0, len(row))
		for _, c := range row {
			c.RowSpan = min(c.RowSpan, len(f.table.rows)-i)
			cells = append(cells, *c)
		}
		rows = append(rows, TableRow{Cells: cells})
	}
	return r.put(Block{Type: BlockTable, Rows: rows, Quote: f.quote, Note: f.note, Anchors: f.anchors})
}

// child notes an element inside an <svg>: its first image, or anything
// else, which makes the <svg> a drawing.
func (s *xSVG) child(tag string, a xAttrs) {
	switch {
	case tag == "image" && s.href == "" && !s.other:
		s.href = a.href
		s.width, s.height = imagePixels(a.width), imagePixels(a.height)
	case !svgParts[tag]:
		s.other = true
	}
}

// placeSVG places an <svg> that only wraps an image as that image, and any
// other as an omitted drawing.
func (r *xhtmlReader) placeSVG(f *xFrame) error {
	s := f.svg
	if s.other || s.href == "" {
		err := r.omit(r.current(), "drawing")
		r.afterSplit()
		return err
	}
	return r.image(s.href, "", strconv.Itoa(s.width), strconv.Itoa(s.height), f, nil)
}

// clipText folds a run of white space in s to one space and caps it at n
// bytes, cut on a character boundary.
func clipText(s string, n int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// headingLevel is h1 to h6's level, 0 for any other element.
func headingLevel(tag string) int {
	if len(tag) == 2 && tag[0] == 'h' && tag[1] >= '1' && tag[1] <= '6' {
		return int(tag[1] - '0')
	}
	return 0
}

// attrAlign reads a presentational align attribute.
func attrAlign(align string) string {
	switch align {
	case "center", "middle":
		return "center"
	case "right":
		return "right"
	}
	return ""
}

// imagePixels reads an image's width or height: CSS pixels, or a number
// of them.
func imagePixels(value string) int {
	value = strings.TrimSpace(value)
	if n, err := strconv.Atoi(value); err == nil {
		return min(max(n, 0), maxImagePixels)
	}
	return cssPixels(value)
}

// hasToken reports whether a space-separated list holds one of tokens,
// ignoring case.
func hasToken(list string, tokens ...string) bool {
	for _, w := range strings.Fields(strings.ToLower(list)) {
		if slices.Contains(tokens, w) {
			return true
		}
	}
	return false
}

// sceneBreak reports a paragraph of nothing but asterisks, a dingbat or
// another mark a book breaks scenes with.
func sceneBreak(runs []Run) bool {
	n := 0
	for _, run := range runs {
		for _, c := range run.Text {
			if unicode.IsSpace(c) {
				continue
			}
			if n++; n > maxSceneBreakRunes || !sceneMark(c) {
				return false
			}
		}
	}
	return n > 0
}

// sceneMark is a character a scene break is drawn with.
func sceneMark(c rune) bool {
	switch c {
	case '*', '#', '~', '•', '·', '⁂', '∗', '☙', '❦', '❧', '§':
		return true
	}
	// The Dingbats block.
	return c >= 0x2700 && c <= 0x27BF
}

// isHTMLSpace reports text of nothing but HTML white space.
func isHTMLSpace(data []byte) bool {
	for _, b := range data {
		if !isSpaceByte(b) {
			return false
		}
	}
	return true
}

// isSpaceByte is HTML's white space: space, tab, line feed, form feed and
// carriage return.
func isSpaceByte(b byte) bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\f' || b == '\r'
}

// trimLeadingNewline drops the line break a <pre> starts with.
func trimLeadingNewline(data []byte) []byte {
	if len(data) > 0 && data[0] == '\r' {
		data = data[1:]
	}
	if len(data) > 0 && data[0] == '\n' {
		data = data[1:]
	}
	return data
}

// newTextSplitter returns a splitter reading from r.
func newTextSplitter(r io.Reader) *textSplitter {
	return &textSplitter{r: bufio.NewReader(r), entity: -1}
}

// Read passes bytes through, writing splitMark into text that has run
// splitTextAt bytes without markup, at a character boundary outside a
// character reference.
func (s *textSplitter) Read(p []byte) (int, error) {
	n := 0
	for n < len(p) {
		if len(s.pending) > 0 {
			c := copy(p[n:], s.pending)
			s.pending = s.pending[c:]
			n += c
			continue
		}
		b, err := s.r.ReadByte()
		if err != nil {
			if n > 0 {
				return n, nil
			}
			return 0, err
		}
		split := false
		switch {
		case s.markup:
			s.markup = b != '>'
		case b == '<' && s.startsMarkup():
			s.markup, s.run, s.entity = true, 0, -1
		default:
			split = s.run >= splitTextAt && utf8.RuneStart(b) && s.entity < 0
			s.text(b)
		}
		if split {
			s.run = 1
			s.pending = append(append(s.pending[:0], splitMark...), b)
			continue
		}
		p[n] = b
		n++
	}
	return n, nil
}

// startsMarkup reports whether the < just read opens a tag, a comment or a
// declaration, rather than being text.
func (s *textSplitter) startsMarkup() bool {
	next, err := s.r.Peek(1)
	if err != nil {
		return false
	}
	c := next[0] | 0x20
	return (c >= 'a' && c <= 'z') || next[0] == '/' || next[0] == '!' || next[0] == '?'
}

// text counts one byte of text, and follows the character reference it may
// be part of.
func (s *textSplitter) text(b byte) {
	s.run++
	switch {
	case b == '&':
		s.entity = 0
	case s.entity < 0:
	case b == ';' || s.entity >= 32 || !referenceByte(b):
		s.entity = -1
	default:
		s.entity++
	}
}

// referenceByte is a byte a character reference is spelled with after its
// &: a letter, a digit or #.
func referenceByte(b byte) bool {
	return b == '#' || (b|0x20 >= 'a' && b|0x20 <= 'z') || (b >= '0' && b <= '9')
}
