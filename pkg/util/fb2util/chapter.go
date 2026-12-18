package fb2util

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
)

const (
	maxParagraphBytes = 256 << 10
	maxAnchors        = 16
	maxAnchorBytes    = 128
	maxAltBytes       = 1 << 10
	maxLinkLength     = 4 << 10
	maxQuoteDepth     = 8
	maxTableSpan      = 100
	blockOverhead     = 64
	runOverhead       = 24
)

var errTruncated = errors.New("fb2util: an output limit was reached")

// ChapterParams says which chapter [WriteChapter] streams and where.
type ChapterParams struct {
	// Ctx ends the stream early when it is done; nil never does.
	Ctx context.Context
	// Source and Size are the FB2 file (or .fb2.zip / .fbz archive), read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] read from Source.
	Book *Book
	// Spine is the chapter's index in Book.Spine.
	Spine int
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the conversion; zero fields use docreadutil's defaults.
	Limits docreadutil.Limits
}

// WriteChapter streams one chapter of Book.Spine as docreadutil's NDJSON block
// stream, one block per line, never holding the document or a picture in memory.
// A spine index outside Book.Spine returns [ErrNoChapter] before writing any
// bytes.
func WriteChapter(params ChapterParams) (docreadutil.ConvertResult, error) {
	if params.Out == nil {
		return docreadutil.ConvertResult{}, errors.New("fb2util: WriteChapter needs an Out")
	}
	book := params.Book
	if book == nil || params.Spine < 0 || params.Spine >= len(book.Spine) || params.Spine >= len(book.chapters) {
		return docreadutil.ConvertResult{}, fmt.Errorf("%w: %d", ErrNoChapter, params.Spine)
	}
	stream, err := openXMLStream(params.Source, params.Size, book.zipEntry, MaxDocumentBytes)
	if err != nil {
		return docreadutil.ConvertResult{}, err
	}
	defer func() { _ = stream.Close() }()

	spec := book.chapters[params.Spine]
	em := newStreamEmitter(params.Ctx, params.Out, params.Limits)
	cw := &chapterWriter{
		dec:        stream.dec,
		book:       book,
		spec:       spec,
		em:         em,
		baseLevel:  spec.level,
		quoteDepth: 0,
	}

	if err := cw.stream(); err != nil && !errors.Is(err, errTruncated) {
		return docreadutil.ConvertResult{}, err
	}
	if err := em.finish(); err != nil {
		return docreadutil.ConvertResult{}, err
	}
	return em.result(), nil
}

// streamEmitter writes the NDJSON meta, block, and end lines with the exact
// wire shape and limits docreadutil uses.
type streamEmitter struct {
	ctx        context.Context
	out        *countingWriter
	enc        *json.Encoder
	maxBlocks  int
	maxOut     int64
	started    bool
	blocks     int
	held       int64
	truncated  bool
	words      int
	chars      int
	paras      int
	warnOrder  []string
	warnCounts map[string]int
}

type countingWriter struct {
	w io.Writer
	n int64
}

func (c *countingWriter) Write(p []byte) (int, error) {
	n, err := c.w.Write(p)
	c.n += int64(n)
	return n, err
}

func newStreamEmitter(ctx context.Context, out io.Writer, limits docreadutil.Limits) *streamEmitter {
	maxBlocks := limits.MaxBlocks
	if maxBlocks <= 0 {
		maxBlocks = docreadutil.DefaultMaxBlocks
	}
	maxOut := limits.MaxOutputBytes
	if maxOut <= 0 {
		maxOut = docreadutil.DefaultMaxOutputBytes
	}
	cw := &countingWriter{w: out}
	enc := json.NewEncoder(cw)
	enc.SetEscapeHTML(false)
	return &streamEmitter{
		ctx:       ctx,
		out:       cw,
		enc:       enc,
		maxBlocks: maxBlocks,
		maxOut:    maxOut,
	}
}

func (e *streamEmitter) begin() error {
	if e.started {
		return nil
	}
	e.started = true
	return e.enc.Encode(struct {
		Type    string             `json:"type"`
		Version int                `json:"version"`
		Format  docreadutil.Format `json:"format"`
	}{
		Type:    "meta",
		Version: docreadutil.StreamVersion,
		Format:  docreadutil.FormatFB2,
	})
}

func (e *streamEmitter) admit() error {
	if e.ctx != nil {
		if err := e.ctx.Err(); err != nil {
			return err
		}
	}
	if e.blocks >= e.maxBlocks {
		e.truncated = true
		return errTruncated
	}
	e.blocks++
	return nil
}

func (e *streamEmitter) charge(n int) error {
	if e.out.n+e.held+int64(n) > e.maxOut {
		e.truncated = true
		return errTruncated
	}
	e.held += int64(n)
	return nil
}

func (e *streamEmitter) tally(b *docreadutil.Block) {
	if len(b.Runs) == 0 {
		return
	}
	var sb strings.Builder
	for _, r := range b.Runs {
		sb.WriteString(r.Text)
	}
	text := sb.String()
	b.Characters = utf8.RuneCountInString(text) - strings.Count(text, "\n")
	e.words += len(strings.Fields(text))
	e.chars += b.Characters
	if strings.TrimSpace(text) != "" {
		e.paras++
	}
}

func (e *streamEmitter) writeBlock(b docreadutil.Block) error {
	if err := e.begin(); err != nil {
		return err
	}
	e.held = 0
	return e.enc.Encode(b)
}

func (e *streamEmitter) warn(kind string) {
	if e.warnCounts == nil {
		e.warnCounts = map[string]int{}
	}
	if _, seen := e.warnCounts[kind]; !seen {
		e.warnOrder = append(e.warnOrder, kind)
	}
	e.warnCounts[kind]++
}

func (e *streamEmitter) warningList() []string {
	out := make([]string, 0, len(e.warnOrder))
	for _, kind := range e.warnOrder {
		n := e.warnCounts[kind]
		plural := kind + "s"
		if n == 1 {
			out = append(out, "1 "+kind+" not shown")
		} else {
			out = append(out, fmt.Sprintf("%d %s not shown", n, plural))
		}
	}
	return out
}

func (e *streamEmitter) finish() error {
	if err := e.begin(); err != nil {
		return err
	}
	return e.enc.Encode(struct {
		Type       string   `json:"type"`
		Truncated  bool     `json:"truncated"`
		Words      int      `json:"words"`
		Characters int      `json:"characters"`
		Paragraphs int      `json:"paragraphs"`
		Warnings   []string `json:"warnings"`
	}{
		Type:       "end",
		Truncated:  e.truncated,
		Words:      e.words,
		Characters: e.chars,
		Paragraphs: e.paras,
		Warnings:   e.warningList(),
	})
}

func (e *streamEmitter) result() docreadutil.ConvertResult {
	return docreadutil.ConvertResult{
		Truncated:  e.truncated,
		Blocks:     e.blocks,
		Words:      e.words,
		Characters: e.chars,
		Paragraphs: e.paras,
		Warnings:   e.warningList(),
	}
}

type chapterWriter struct {
	dec            *boundedXMLDecoder
	book           *Book
	spec           chapterSpec
	em             *streamEmitter
	baseLevel      int
	quoteDepth     int
	currentNote    string
	pendingAnchors []string
	// cell is non-nil when emitting blocks inside a table cell.
	cell *[]docreadutil.Block
}

func (w *chapterWriter) addAnchor(id string) {
	id = strings.TrimSpace(id)
	if id == "" || len(id) > maxAnchorBytes || len(w.pendingAnchors) >= maxAnchors {
		return
	}
	for _, existing := range w.pendingAnchors {
		if existing == id {
			return
		}
	}
	w.pendingAnchors = append(w.pendingAnchors, id)
}

func (w *chapterWriter) takeAnchors() []string {
	if len(w.pendingAnchors) == 0 {
		return nil
	}
	out := w.pendingAnchors
	w.pendingAnchors = nil
	return out
}

func (w *chapterWriter) emit(b docreadutil.Block) error {
	if err := w.em.admit(); err != nil {
		return err
	}
	if anchors := w.takeAnchors(); len(anchors) > 0 {
		b.Anchors = append(anchors, b.Anchors...)
	}
	b.Quote = w.quoteDepth
	b.Note = w.currentNote
	w.em.tally(&b)
	if w.cell != nil {
		*w.cell = append(*w.cell, b)
		return nil
	}
	return w.em.writeBlock(b)
}

// stream locates the target body/section in the FB2 XML and streams its blocks.
func (w *chapterWriter) stream() error {
	// Find <FictionBook>.
	for {
		tok, err := w.dec.Token()
		if errors.Is(err, io.EOF) {
			return fmt.Errorf("%w: empty FB2 document", ErrMalformed)
		}
		if err != nil {
			return err
		}
		if start, ok := tok.(xml.StartElement); ok {
			if start.Name.Local != "FictionBook" {
				return fmt.Errorf("%w: root element is <%s>, want <FictionBook>", ErrMalformed, start.Name.Local)
			}
			break
		}
	}

	bodyIdx := 0
	for {
		tok, err := w.dec.Token()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local != "body" {
				if err := w.dec.skipElement(); err != nil {
					return err
				}
				continue
			}
			idx := bodyIdx
			bodyIdx++
			if idx != w.spec.bodyIndex {
				if err := w.dec.skipElement(); err != nil {
					return err
				}
				continue
			}
			switch w.spec.kind {
			case chapterBodyPreamble:
				return w.streamBodyPreamble()
			case chapterSection:
				return w.streamTargetSection()
			case chapterNotes:
				return w.streamNotesBody()
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (w *chapterWriter) streamBodyPreamble() error {
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "section" {
				return nil
			}
			if err := w.readBlockElement(t, w.baseLevel); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

// streamTargetSection walks a main <body> counting <section> openings in
// document order until w.spec.sectionSeq is reached, then streams that
// section's direct content (skipping any nested child <section>s).
func (w *chapterWriter) streamTargetSection() error {
	sectionSeq := 0
	nested := 1
	for nested > 0 {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "section" {
				seq := sectionSeq
				sectionSeq++
				if seq == w.spec.sectionSeq {
					w.addAnchor(attr(t, "id"))
					return w.streamSectionDirectContent(w.spec.level)
				}
				nested++
				continue
			}
			if err := w.dec.skipElement(); err != nil {
				return err
			}
		case xml.EndElement:
			nested--
		}
	}
	return nil
}

func (w *chapterWriter) streamSectionDirectContent(level int) error {
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "section" {
				// Child sections are their own spine chapters.
				if err := w.dec.skipElement(); err != nil {
					return err
				}
				continue
			}
			if err := w.readBlockElement(t, level); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

// streamNotesBody streams every <title> and <section id="..."> inside
// <body name="notes">. Each note section attaches Block.Note = id to all of
// its blocks and Block.Anchors = [id] to its first block.
func (w *chapterWriter) streamNotesBody() error {
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "section" {
				if err := w.streamNoteSection(t, 2); err != nil {
					return err
				}
				continue
			}
			if err := w.readBlockElement(t, 1); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (w *chapterWriter) streamNoteSection(start xml.StartElement, level int) error {
	prevNote := w.currentNote
	if id := strings.TrimSpace(attr(start, "id")); id != "" {
		w.currentNote = id
		w.addAnchor(id)
	}
	defer func() { w.currentNote = prevNote }()

	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "section" {
				if err := w.streamNoteSection(t, min(level+1, 6)); err != nil {
					return err
				}
				continue
			}
			if err := w.readBlockElement(t, level); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

// readBlockElement reads one block-level FB2 element whose start tag was just
// read, through its matching EndElement.
func (w *chapterWriter) readBlockElement(start xml.StartElement, level int) error {
	w.addAnchor(attr(start, "id"))
	switch start.Name.Local {
	case "title":
		return w.readTitle(level)
	case "subtitle":
		return w.readTextBlock(docreadutil.BlockHeading, min(level+1, 6), "center", runStyle{})
	case "p":
		return w.readTextBlock(docreadutil.BlockParagraph, 0, "", runStyle{})
	case "empty-line":
		if err := w.dec.skipElement(); err != nil {
			return err
		}
		if err := w.em.charge(blockOverhead); err != nil {
			return err
		}
		return w.emit(docreadutil.Block{Type: docreadutil.BlockParagraph})
	case "epigraph", "cite", "annotation":
		return w.readQuoteContainer(level)
	case "poem":
		return w.readPoem(level)
	case "text-author", "date":
		return w.readTextBlock(docreadutil.BlockParagraph, 0, "right", runStyle{})
	case "image":
		if err := w.dec.skipElement(); err != nil {
			return err
		}
		return w.emitImage(start)
	case "table":
		return w.readTable()
	default:
		return w.dec.skipElement()
	}
}

func (w *chapterWriter) readTitle(level int) error {
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "p":
				w.addAnchor(attr(t, "id"))
				if err := w.readTextBlock(docreadutil.BlockHeading, min(max(level, 1), 6), "", runStyle{}); err != nil {
					return err
				}
			case "empty-line":
				if err := w.dec.skipElement(); err != nil {
					return err
				}
			default:
				if err := w.dec.skipElement(); err != nil {
					return err
				}
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (w *chapterWriter) readQuoteContainer(level int) error {
	prev := w.quoteDepth
	if w.quoteDepth < maxQuoteDepth {
		w.quoteDepth++
	}
	defer func() { w.quoteDepth = prev }()

	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if err := w.readBlockElement(t, level); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (w *chapterWriter) readPoem(level int) error {
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "title":
				w.addAnchor(attr(t, "id"))
				if err := w.readTitle(min(level+1, 6)); err != nil {
					return err
				}
			case "stanza":
				w.addAnchor(attr(t, "id"))
				if err := w.readStanza(level); err != nil {
					return err
				}
			default:
				if err := w.readBlockElement(t, level); err != nil {
					return err
				}
			}
		case xml.EndElement:
			return nil
		}
	}
}

// readStanza collects all <v> lines of a poem stanza into one paragraph block
// with lines separated by "\n", flushing any leading <title>/<subtitle> first.
func (w *chapterWriter) readStanza(level int) error {
	pb := &paraBuilder{
		w:         w,
		blockType: docreadutil.BlockParagraph,
	}
	hasLine := false
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "title":
				if hasLine {
					if err := pb.flush(); err != nil {
						return err
					}
					hasLine = false
				}
				w.addAnchor(attr(t, "id"))
				if err := w.readTitle(min(level+1, 6)); err != nil {
					return err
				}
			case "subtitle":
				if hasLine {
					if err := pb.flush(); err != nil {
						return err
					}
					hasLine = false
				}
				w.addAnchor(attr(t, "id"))
				if err := w.readTextBlock(docreadutil.BlockHeading, min(level+1, 6), "center", runStyle{}); err != nil {
					return err
				}
			case "v":
				w.addAnchor(attr(t, "id"))
				if hasLine {
					if err := pb.addLineBreak(); err != nil {
						return err
					}
				}
				if err := pb.readInlineChildren(runStyle{}); err != nil {
					return err
				}
				hasLine = true
			default:
				if err := w.dec.skipElement(); err != nil {
					return err
				}
			}
		case xml.EndElement:
			if hasLine {
				return pb.flush()
			}
			return nil
		}
	}
}

func (w *chapterWriter) readTable() error {
	tableAnchors := w.takeAnchors()
	var rows []docreadutil.TableRow
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "tr" {
				row, err := w.readTableRow(attr(t, "align"))
				if err != nil {
					return err
				}
				if len(row.Cells) > 0 {
					rows = append(rows, row)
				}
			} else if err := w.dec.skipElement(); err != nil {
				return err
			}
		case xml.EndElement:
			if len(rows) == 0 {
				return nil
			}
			if err := w.em.charge(blockOverhead); err != nil {
				return err
			}
			return w.emit(docreadutil.Block{Type: docreadutil.BlockTable, Anchors: tableAnchors, Rows: rows})
		}
	}
}

func (w *chapterWriter) readTableRow(rowAlign string) (docreadutil.TableRow, error) {
	var cells []docreadutil.TableCell
	for {
		tok, err := w.dec.Token()
		if err != nil {
			return docreadutil.TableRow{}, unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "th", "td":
				colSpan := parseTableSpan(attr(t, "colspan"))
				rowSpan := parseTableSpan(attr(t, "rowspan"))
				align := normalizeAlign(attr(t, "align"))
				if align == "" {
					align = normalizeAlign(rowAlign)
				}
				base := runStyle{bold: t.Name.Local == "th"}
				var cellBlocks []docreadutil.Block
				prevCell := w.cell
				w.cell = &cellBlocks
				w.addAnchor(attr(t, "id"))
				err := w.readTextBlock(docreadutil.BlockParagraph, 0, align, base)
				w.cell = prevCell
				if err != nil {
					return docreadutil.TableRow{}, err
				}
				cells = append(cells, docreadutil.TableCell{
					ColSpan: colSpan,
					RowSpan: rowSpan,
					Blocks:  cellBlocks,
				})
			default:
				if err := w.dec.skipElement(); err != nil {
					return docreadutil.TableRow{}, err
				}
			}
		case xml.EndElement:
			return docreadutil.TableRow{Cells: cells}, nil
		}
	}
}

func parseTableSpan(raw string) int {
	v, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil || v < 1 {
		return 1
	}
	return min(v, maxTableSpan)
}

func normalizeAlign(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "center":
		return "center"
	case "right":
		return "right"
	default:
		return ""
	}
}

func (w *chapterWriter) emitImage(start xml.StartElement) error {
	href := strings.TrimSpace(attr(start, "href"))
	alt := strings.TrimSpace(attr(start, "alt"))
	if alt == "" {
		alt = strings.TrimSpace(attr(start, "title"))
	}
	alt = clipAlt(alt)

	if strings.HasPrefix(href, "#") {
		id := strings.TrimPrefix(href, "#")
		if img, ok := w.book.Image(id); ok {
			if err := w.em.charge(blockOverhead + len(img.Part) + len(alt)); err != nil {
				return err
			}
			return w.emit(docreadutil.Block{
				Type: docreadutil.BlockImage,
				Part: img.Part,
				Alt:  alt,
			})
		}
		w.em.warn("image")
		if err := w.em.charge(blockOverhead); err != nil {
			return err
		}
		return w.emit(docreadutil.Block{Type: docreadutil.BlockOmitted, What: "image"})
	}
	if href != "" {
		w.em.warn("linked image")
		if err := w.em.charge(blockOverhead + len(alt)); err != nil {
			return err
		}
		return w.emit(docreadutil.Block{
			Type:     docreadutil.BlockImage,
			External: true,
			Alt:      alt,
		})
	}
	return nil
}

func clipAlt(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= maxAltBytes {
		return s
	}
	n := maxAltBytes
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// runStyle holds the active inline formatting for a text run.
type runStyle struct {
	bold        bool
	italic      bool
	strike      bool
	code        bool
	superscript bool
	subscript   bool
	link        string
	locator     *docreadutil.Locator
	noteRef     bool
}

func (s runStyle) equal(other runStyle) bool {
	if s.bold != other.bold || s.italic != other.italic || s.strike != other.strike ||
		s.code != other.code || s.superscript != other.superscript || s.subscript != other.subscript ||
		s.link != other.link || s.noteRef != other.noteRef {
		return false
	}
	if s.locator == nil && other.locator == nil {
		return true
	}
	if s.locator == nil || other.locator == nil {
		return false
	}
	return *s.locator == *other.locator
}

func (s runStyle) toRun(text string) docreadutil.Run {
	return docreadutil.Run{
		Text:        text,
		Bold:        s.bold,
		Italic:      s.italic,
		Strike:      s.strike,
		Code:        s.code,
		Superscript: s.superscript,
		Subscript:   s.subscript,
		Link:        s.link,
		Locator:     s.locator,
		NoteRef:     s.noteRef,
	}
}

// readTextBlock reads inline content of a paragraph, heading, subtitle, or
// table cell and flushes it as one or more blocks.
func (w *chapterWriter) readTextBlock(blockType docreadutil.BlockType, level int, align string, base runStyle) error {
	pb := &paraBuilder{
		w:         w,
		blockType: blockType,
		level:     level,
		align:     align,
	}
	if err := pb.readInlineChildren(base); err != nil {
		return err
	}
	return pb.flush()
}

type paraBuilder struct {
	w         *chapterWriter
	blockType docreadutil.BlockType
	level     int
	align     string
	runs      []docreadutil.Run
	curStyle  runStyle
	curText   strings.Builder
	open      bool
	// spacePending records a collapsed whitespace waiting to be written before
	// the next non-space character (avoiding trailing spaces and leading spaces).
	spacePending bool
	hasText      bool
	bytes        int
}

func (p *paraBuilder) readInlineChildren(base runStyle) error {
	stack := []runStyle{base}
	for {
		tok, err := p.w.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "image" {
				if err := p.w.dec.skipElement(); err != nil {
					return err
				}
				if err := p.flush(); err != nil {
					return err
				}
				// Continuation after an inline image is a plain paragraph.
				p.blockType = docreadutil.BlockParagraph
				p.level = 0
				if err := p.w.emitImage(t); err != nil {
					return err
				}
				continue
			}
			next := p.applyInlineTag(stack[len(stack)-1], t)
			stack = append(stack, next)
		case xml.CharData:
			if err := p.addCharData(stack[len(stack)-1], t); err != nil {
				return err
			}
		case xml.EndElement:
			if len(stack) == 1 {
				return nil
			}
			stack = stack[:len(stack)-1]
		}
	}
}

func (p *paraBuilder) applyInlineTag(cur runStyle, el xml.StartElement) runStyle {
	switch el.Name.Local {
	case "emphasis":
		cur.italic = true
	case "strong":
		cur.bold = true
	case "strikethrough":
		cur.strike = true
	case "code":
		cur.code = true
	case "sup":
		cur.superscript = true
		cur.subscript = false
	case "sub":
		cur.subscript = true
		cur.superscript = false
	case "a":
		href := strings.TrimSpace(attr(el, "href"))
		linkType := strings.TrimSpace(attr(el, "type"))
		if strings.HasPrefix(href, "#") {
			anchor := strings.TrimPrefix(href, "#")
			if spine, ok := p.w.book.anchors[anchor]; ok {
				loc := &docreadutil.Locator{Spine: spine, Anchor: anchor}
				cur.locator = loc
				cur.link = ""
				if strings.EqualFold(linkType, "note") || p.w.book.noteIDs[anchor] {
					cur.noteRef = true
				}
			}
		} else if safeWebLink(href) {
			cur.link = href
			cur.locator = nil
			cur.noteRef = false
		}
	}
	return cur
}

func safeWebLink(raw string) bool {
	if raw == "" || len(raw) > maxLinkLength {
		return false
	}
	u, err := url.Parse(raw)
	if err != nil {
		return false
	}
	switch strings.ToLower(u.Scheme) {
	case "http", "https":
		return u.Host != ""
	case "mailto":
		return u.Opaque != ""
	default:
		return false
	}
}

func (p *paraBuilder) addLineBreak() error {
	p.spacePending = false
	if !p.hasText {
		return nil
	}
	// Attach "\n" to the current run if open and undecorated, or start a plain
	// run so links/code/strikethrough don't swallow the line break.
	if err := p.w.em.charge(1); err != nil {
		return err
	}
	if p.open && isDecorated(p.curStyle) {
		p.commitRun()
	}
	if !p.open {
		p.curStyle = runStyle{}
		p.open = true
	}
	p.curText.WriteByte('\n')
	p.bytes++
	p.hasText = false // trim leading spaces on the next verse line
	return nil
}

func (p *paraBuilder) addCharData(style runStyle, data []byte) error {
	var clean strings.Builder
	for _, r := range string(data) {
		if r == utf8.RuneError || (unicode.IsControl(r) && !unicode.IsSpace(r)) {
			continue
		}
		if unicode.IsSpace(r) {
			if p.hasText {
				p.spacePending = true
			}
			continue
		}
		if p.spacePending {
			clean.WriteByte(' ')
			p.spacePending = false
		}
		clean.WriteRune(r)
		p.hasText = true
	}
	s := clean.String()
	if s == "" {
		return nil
	}
	// If the segment begins with a collapsed space and the open run has a
	// different style without link/decoration, put the space on the earlier run.
	if p.open && !p.curStyle.equal(style) && s[0] == ' ' && !isDecorated(p.curStyle) {
		if err := p.appendRunText(p.curStyle, " "); err != nil {
			return err
		}
		s = s[1:]
		if s == "" {
			return nil
		}
	}
	if err := p.appendRunText(style, s); err != nil {
		return err
	}
	if p.bytes >= maxParagraphBytes {
		if err := p.flush(); err != nil {
			return err
		}
		p.blockType = docreadutil.BlockParagraph
		p.level = 0
	}
	return nil
}

func isDecorated(s runStyle) bool {
	return s.link != "" || s.locator != nil || s.strike || s.code
}

func (p *paraBuilder) appendRunText(style runStyle, s string) error {
	cost := len(s)
	if !p.open || !p.curStyle.equal(style) {
		cost += runOverhead
	}
	if err := p.w.em.charge(cost); err != nil {
		return err
	}
	if p.open && !p.curStyle.equal(style) {
		p.commitRun()
	}
	p.curStyle = style
	p.open = true
	p.curText.WriteString(s)
	p.bytes += len(s)
	return nil
}

func (p *paraBuilder) commitRun() {
	if !p.open {
		return
	}
	if p.curText.Len() > 0 {
		p.runs = append(p.runs, p.curStyle.toRun(p.curText.String()))
	}
	p.curText.Reset()
	p.open = false
}

func (p *paraBuilder) flush() error {
	p.commitRun()
	p.spacePending = false
	p.hasText = false
	p.bytes = 0
	if len(p.runs) == 0 {
		return nil
	}
	b := docreadutil.Block{
		Type:  p.blockType,
		Level: p.level,
		Align: p.align,
		Runs:  p.runs,
	}
	p.runs = nil
	return p.w.emit(b)
}
