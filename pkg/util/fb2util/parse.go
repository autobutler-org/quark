package fb2util

import (
	"cmp"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"path"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// imageTypes are the raster picture media types [OpenImage] serves, matching
// epubutil's allowlist. SVG is excluded because it can carry scripts.
var imageTypes = map[string]bool{
	"image/png":  true,
	"image/jpeg": true,
	"image/gif":  true,
	"image/webp": true,
}

type tocNode struct {
	title    string
	spine    int
	children []*tocNode
}

type bookParser struct {
	dec       *boundedXMLDecoder
	book      *Book
	coverHref string
	seenImgs  map[string]bool
	tocRoots  []*tocNode
	tocCount  int
	bodyCount int
}

// parseBook reads an entire FB2 XML stream in one bounded pass to extract
// metadata, spine chapters, table of contents, anchor targets, and raster
// picture metadata without buffering document text or <binary> payloads.
func parseBook(dec *boundedXMLDecoder) (*Book, error) {
	p := &bookParser{
		dec: dec,
		book: &Book{
			Spine:    []epubutil.SpineItem{},
			Contents: []epubutil.ContentsEntry{},
			Images:   []epubutil.Image{},
			anchors:  map[string]int{},
			noteIDs:  map[string]bool{},
		},
		seenImgs: map[string]bool{},
	}

	// Find root <FictionBook> element.
	foundRoot := false
	for !foundRoot {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return nil, fmt.Errorf("%w: empty FB2 document", ErrMalformed)
		}
		if err != nil {
			return nil, err
		}
		if start, ok := tok.(xml.StartElement); ok {
			if start.Name.Local != "FictionBook" {
				return nil, fmt.Errorf("%w: root element is <%s>, want <FictionBook>", ErrMalformed, start.Name.Local)
			}
			foundRoot = true
		}
	}

	// Walk direct children of <FictionBook>.
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return nil, fmt.Errorf("%w: unclosed <FictionBook>", ErrMalformed)
		}
		if err != nil {
			return nil, err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "description":
				if err := p.parseDescription(); err != nil {
					return nil, err
				}
			case "body":
				if err := p.parseBody(t); err != nil {
					return nil, err
				}
			case "binary":
				if err := p.parseBinary(t); err != nil {
					return nil, err
				}
			default:
				if err := dec.skipElement(); err != nil {
					return nil, err
				}
			}
		case xml.EndElement:
			p.finalize()
			return p.book, nil
		}
	}
}

func (p *bookParser) finalize() {
	slices.SortFunc(p.book.Images, func(a, b epubutil.Image) int { return cmp.Compare(a.Part, b.Part) })
	if p.coverHref != "" {
		if img, ok := p.book.Image(p.coverHref); ok {
			p.book.Cover = img.Part
		}
	}
	p.book.Contents = buildContents(p.tocRoots)
	for i := range p.book.Spine {
		if p.book.Spine[i].Size <= 0 {
			p.book.Spine[i].Size = 1
		}
	}
}

func buildContents(nodes []*tocNode) []epubutil.ContentsEntry {
	out := []epubutil.ContentsEntry{}
	for _, n := range nodes {
		children := buildContents(n.children)
		title := clip(n.title)
		if title == "" && len(children) == 0 {
			continue
		}
		spine := n.spine
		if spine < 0 {
			spine = firstDescendantSpine(children)
		}
		entry := epubutil.ContentsEntry{
			Title:    title,
			Spine:    spine,
			Children: children,
		}
		out = append(out, entry)
	}
	return out
}

func firstDescendantSpine(entries []epubutil.ContentsEntry) int {
	for _, e := range entries {
		if e.Spine >= 0 {
			return e.Spine
		}
		if s := firstDescendantSpine(e.Children); s >= 0 {
			return s
		}
	}
	return -1
}

// parseDescription reads <title-info>, <publish-info>, and <document-info>.
func (p *bookParser) parseDescription() error {
	for {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "title-info":
				if err := p.parseTitleInfo(); err != nil {
					return err
				}
			case "publish-info":
				if err := p.parsePublishInfo(); err != nil {
					return err
				}
			case "document-info":
				if err := p.parseDocumentInfo(); err != nil {
					return err
				}
			default:
				if err := p.dec.skipElement(); err != nil {
					return err
				}
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (p *bookParser) parseTitleInfo() error {
	m := &p.book.Metadata
	for {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "book-title":
				text, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return err
				}
				if m.Title == "" {
					m.Title = clip(text)
				}
			case "author":
				author, err := p.parseAuthor()
				if err != nil {
					return err
				}
				if author.Name != "" && len(m.Authors) < MaxAuthors {
					m.Authors = append(m.Authors, author)
				}
			case "sequence":
				if m.Series == "" {
					if name := clip(attr(t, "name")); name != "" {
						m.Series = name
						m.SeriesIndex = parseSeriesIndex(attr(t, "number"))
					}
				}
				if err := p.dec.skipElement(); err != nil {
					return err
				}
			case "annotation":
				desc, err := p.parseAnnotation()
				if err != nil {
					return err
				}
				if m.Description == "" {
					m.Description = desc
				}
			case "lang":
				text, err := p.readBoundedText(MaxLanguageBytes)
				if err != nil {
					return err
				}
				if m.Language == "" {
					m.Language = epubutil.Clip(text, MaxLanguageBytes)
				}
			case "date":
				val := epubutil.Clip(attr(t, "value"), MaxLanguageBytes)
				text, err := p.readBoundedText(MaxLanguageBytes)
				if err != nil {
					return err
				}
				if m.Published == "" {
					if val != "" {
						m.Published = val
					} else {
						m.Published = epubutil.Clip(text, MaxLanguageBytes)
					}
				}
			case "coverpage":
				if err := p.parseCoverpage(); err != nil {
					return err
				}
			default:
				if err := p.dec.skipElement(); err != nil {
					return err
				}
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (p *bookParser) parseAuthor() (epubutil.Author, error) {
	var first, middle, last, nick string
	for {
		tok, err := p.dec.Token()
		if err != nil {
			return epubutil.Author{}, unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "first-name":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return epubutil.Author{}, err
				}
				if first == "" {
					first = clip(s)
				}
			case "middle-name":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return epubutil.Author{}, err
				}
				if middle == "" {
					middle = clip(s)
				}
			case "last-name":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return epubutil.Author{}, err
				}
				if last == "" {
					last = clip(s)
				}
			case "nickname":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return epubutil.Author{}, err
				}
				if nick == "" {
					nick = clip(s)
				}
			default:
				if err := p.dec.skipElement(); err != nil {
					return epubutil.Author{}, err
				}
			}
		case xml.EndElement:
			var parts []string
			for _, s := range []string{first, middle, last} {
				if s != "" {
					parts = append(parts, s)
				}
			}
			if len(parts) == 0 {
				return epubutil.Author{Name: nick}, nil
			}
			name := clip(strings.Join(parts, " "))
			var fileAs string
			if last != "" && (first != "" || middle != "") {
				given := strings.TrimSpace(strings.Join([]string{first, middle}, " "))
				fileAs = clip(last + ", " + given)
			}
			return epubutil.Author{Name: name, FileAs: fileAs}, nil
		}
	}
}

func (p *bookParser) parseAnnotation() (string, error) {
	var paragraphs []string
	var cur strings.Builder
	total := 0
	flush := func() {
		if total >= MaxDescriptionBytes {
			cur.Reset()
			return
		}
		if text := epubutil.Clip(cur.String(), MaxDescriptionBytes-total); text != "" {
			if len(paragraphs) > 0 {
				total += 2 // "\n\n"
			}
			if total < MaxDescriptionBytes {
				text = epubutil.Clip(text, MaxDescriptionBytes-total)
				if text != "" {
					paragraphs = append(paragraphs, text)
					total += len(text)
				}
			}
		}
		cur.Reset()
	}
	nested := 1
	for nested > 0 {
		tok, err := p.dec.Token()
		if err != nil {
			return "", unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			nested++
			switch t.Name.Local {
			case "p", "v", "subtitle", "text-author", "empty-line", "poem", "stanza", "cite":
				flush()
			}
		case xml.CharData:
			if total < MaxDescriptionBytes && cur.Len() < MaxDescriptionBytes {
				remain := MaxDescriptionBytes - cur.Len()
				cur.Write(t[:min(len(t), remain)])
			}
		case xml.EndElement:
			nested--
			switch t.Name.Local {
			case "p", "v", "subtitle", "text-author", "empty-line", "poem", "stanza", "cite":
				flush()
			}
		}
	}
	flush()
	return strings.Join(paragraphs, "\n\n"), nil
}

func (p *bookParser) parseCoverpage() error {
	nested := 1
	for nested > 0 {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			nested++
			if t.Name.Local == "image" && p.coverHref == "" {
				if href := strings.TrimSpace(attr(t, "href")); strings.HasPrefix(href, "#") {
					p.coverHref = strings.TrimPrefix(href, "#")
				}
			}
		case xml.EndElement:
			nested--
		}
	}
	return nil
}

func (p *bookParser) parsePublishInfo() error {
	m := &p.book.Metadata
	for {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "publisher":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return err
				}
				if m.Publisher == "" {
					m.Publisher = clip(s)
				}
			case "year":
				s, err := p.readBoundedText(MaxLanguageBytes)
				if err != nil {
					return err
				}
				if m.Published == "" {
					m.Published = epubutil.Clip(s, MaxLanguageBytes)
				}
			case "isbn":
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return err
				}
				if id := clip(s); id != "" && len(m.Identifiers) < MaxAuthors {
					if !strings.Contains(id, ":") {
						id = clip("isbn:" + id)
					}
					m.Identifiers = append(m.Identifiers, id)
				}
			default:
				if err := p.dec.skipElement(); err != nil {
					return err
				}
			}
		case xml.EndElement:
			return nil
		}
	}
}

func (p *bookParser) parseDocumentInfo() error {
	m := &p.book.Metadata
	for {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "id" {
				s, err := p.readBoundedText(MaxFieldBytes)
				if err != nil {
					return err
				}
				if id := clip(s); id != "" && len(m.Identifiers) < MaxAuthors {
					m.Identifiers = append(m.Identifiers, id)
				}
			} else if err := p.dec.skipElement(); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}

// readBoundedText reads all text inside the current element through its
// matching EndElement, keeping at most limit bytes.
func (p *bookParser) readBoundedText(limit int) (string, error) {
	var sb strings.Builder
	nested := 1
	for nested > 0 {
		tok, err := p.dec.Token()
		if err != nil {
			return "", unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			nested++
		case xml.CharData:
			if sb.Len() < limit {
				sb.Write(t[:min(len(t), limit-sb.Len())])
			}
		case xml.EndElement:
			nested--
		}
	}
	return sb.String(), nil
}

// parseBody scans a <body> element, building Spine items, TOC entries, and
// anchor locations.
func (p *bookParser) parseBody(start xml.StartElement) error {
	bodyIdx := p.bodyCount
	p.bodyCount++
	name := strings.TrimSpace(attr(start, "name"))
	if strings.EqualFold(name, "notes") || strings.EqualFold(name, "comments") {
		return p.parseNotesBody(bodyIdx, name)
	}
	return p.parseMainBody(bodyIdx)
}

func (p *bookParser) parseNotesBody(bodyIdx int, name string) error {
	part := strings.ToLower(name)
	if bodyIdx > 1 {
		part = fmt.Sprintf("%s-%d", part, bodyIdx)
	}
	spineIdx := -1
	ensureSpine := func() int {
		if spineIdx >= 0 || len(p.book.Spine) >= MaxSpine {
			return spineIdx
		}
		spineIdx = len(p.book.Spine)
		p.book.Spine = append(p.book.Spine, epubutil.SpineItem{
			Part:      part,
			MediaType: MediaTypeFB2,
			Linear:    false,
		})
		p.book.chapters = append(p.book.chapters, chapterSpec{
			kind:      chapterNotes,
			bodyIndex: bodyIdx,
			level:     1,
		})
		return spineIdx
	}

	nested := 1
	for nested > 0 {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			nested++
			idx := ensureSpine()
			if id := strings.TrimSpace(attr(t, "id")); id != "" && idx >= 0 {
				p.recordAnchor(id, idx)
				if t.Name.Local == "section" && len(p.book.noteIDs) < MaxAnchors {
					p.book.noteIDs[id] = true
				}
			}
		case xml.CharData:
			if spineIdx >= 0 {
				p.book.Spine[spineIdx].Size += int64(len(t))
			}
		case xml.EndElement:
			nested--
		}
	}
	return nil
}

type sectionFrame struct {
	seq      int
	level    int
	id       string
	spineIdx int
	toc      *tocNode
	// contentDepth > 0 while inside a non-section direct child of this section.
	contentDepth int
	inTitle      bool
	titleBuf     strings.Builder
}

func (p *bookParser) parseMainBody(bodyIdx int) error {
	preambleSpine := -1
	preambleDepth := 0
	ensurePreamble := func() int {
		if preambleSpine >= 0 || len(p.book.Spine) >= MaxSpine {
			return preambleSpine
		}
		preambleSpine = len(p.book.Spine)
		part := "preamble"
		if bodyIdx > 0 {
			part = fmt.Sprintf("preamble-%d", bodyIdx)
		}
		p.book.Spine = append(p.book.Spine, epubutil.SpineItem{
			Part:      part,
			MediaType: MediaTypeFB2,
			Linear:    true,
		})
		p.book.chapters = append(p.book.chapters, chapterSpec{
			kind:      chapterBodyPreamble,
			bodyIndex: bodyIdx,
			level:     1,
		})
		return preambleSpine
	}

	var stack []*sectionFrame
	sectionSeq := 0

	ensureSectionSpine := func(f *sectionFrame) int {
		if f.spineIdx >= 0 || len(p.book.Spine) >= MaxSpine {
			return f.spineIdx
		}
		f.spineIdx = len(p.book.Spine)
		p.book.Spine = append(p.book.Spine, epubutil.SpineItem{
			Part:      fmt.Sprintf("section-%d-%d", bodyIdx, f.seq),
			MediaType: MediaTypeFB2,
			Linear:    true,
		})
		p.book.chapters = append(p.book.chapters, chapterSpec{
			kind:       chapterSection,
			bodyIndex:  bodyIdx,
			sectionSeq: f.seq,
			level:      f.level,
		})
		if f.id != "" {
			p.recordAnchor(f.id, f.spineIdx)
		}
		return f.spineIdx
	}

	for {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			// Inside a direct child element of the body preamble.
			if len(stack) == 0 && preambleDepth > 0 {
				preambleDepth++
				if id := strings.TrimSpace(attr(t, "id")); id != "" && preambleSpine >= 0 {
					p.recordAnchor(id, preambleSpine)
				}
				continue
			}
			// Inside a direct content element of the current section.
			if len(stack) > 0 && stack[len(stack)-1].contentDepth > 0 {
				top := stack[len(stack)-1]
				top.contentDepth++
				if id := strings.TrimSpace(attr(t, "id")); id != "" && top.spineIdx >= 0 {
					p.recordAnchor(id, top.spineIdx)
				}
				if top.inTitle && t.Name.Local == "p" && top.titleBuf.Len() > 0 && top.titleBuf.Len() < MaxFieldBytes {
					top.titleBuf.WriteByte(' ')
				}
				continue
			}
			// Opening a <section> directly inside <body> or another <section>.
			if t.Name.Local == "section" {
				seq := sectionSeq
				sectionSeq++
				depth := len(stack) + 1
				var node *tocNode
				if depth <= MaxContentsDepth && p.tocCount < MaxContents {
					node = &tocNode{spine: -1}
					p.tocCount++
					if len(stack) == 0 {
						p.tocRoots = append(p.tocRoots, node)
					} else if parent := stack[len(stack)-1].toc; parent != nil {
						parent.children = append(parent.children, node)
					}
				}
				stack = append(stack, &sectionFrame{
					seq:      seq,
					level:    min(depth, 6),
					id:       strings.TrimSpace(attr(t, "id")),
					spineIdx: -1,
					toc:      node,
				})
				continue
			}
			// Direct non-section child of <body> (body preamble).
			if len(stack) == 0 {
				idx := ensurePreamble()
				preambleDepth = 1
				if id := strings.TrimSpace(attr(t, "id")); id != "" && idx >= 0 {
					p.recordAnchor(id, idx)
				}
				continue
			}
			// Direct non-section child of the current <section>.
			top := stack[len(stack)-1]
			idx := ensureSectionSpine(top)
			top.contentDepth = 1
			top.inTitle = t.Name.Local == "title"
			if id := strings.TrimSpace(attr(t, "id")); id != "" && idx >= 0 {
				p.recordAnchor(id, idx)
			}

		case xml.CharData:
			switch {
			case len(stack) == 0 && preambleDepth > 0 && preambleSpine >= 0:
				p.book.Spine[preambleSpine].Size += int64(len(t))
			case len(stack) > 0 && stack[len(stack)-1].contentDepth > 0:
				top := stack[len(stack)-1]
				if top.spineIdx >= 0 {
					p.book.Spine[top.spineIdx].Size += int64(len(t))
				}
				if top.inTitle && top.titleBuf.Len() < MaxFieldBytes {
					remain := MaxFieldBytes - top.titleBuf.Len()
					top.titleBuf.Write(t[:min(len(t), remain)])
				}
			}

		case xml.EndElement:
			switch {
			case len(stack) == 0 && preambleDepth > 0:
				preambleDepth--
			case len(stack) == 0:
				// Closing </body>.
				return nil
			case stack[len(stack)-1].contentDepth > 0:
				top := stack[len(stack)-1]
				top.contentDepth--
				if top.contentDepth == 0 {
					top.inTitle = false
				}
			default:
				// Closing </section>.
				top := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				if top.toc != nil {
					top.toc.title = clip(top.titleBuf.String())
					top.toc.spine = top.spineIdx
				}
				if top.spineIdx < 0 && top.id != "" && top.toc != nil {
					if childSpine := firstNodeSpine(top.toc.children); childSpine >= 0 {
						p.recordAnchor(top.id, childSpine)
					}
				}
			}
		}
	}
}

func firstNodeSpine(nodes []*tocNode) int {
	for _, n := range nodes {
		if n.spine >= 0 {
			return n.spine
		}
		if s := firstNodeSpine(n.children); s >= 0 {
			return s
		}
	}
	return -1
}

func (p *bookParser) recordAnchor(id string, spine int) {
	if id == "" || len(id) > 128 || len(p.book.anchors) >= MaxAnchors {
		return
	}
	if _, exists := p.book.anchors[id]; !exists {
		p.book.anchors[id] = spine
	}
}

// parseBinary indexes a <binary id="..." content-type="..."> element while
// streaming and discarding its base64 text so memory stays O(1).
func (p *bookParser) parseBinary(start xml.StartElement) error {
	id := strings.TrimSpace(attr(start, "id"))
	mediaType := normalizeImageMediaType(attr(start, "content-type"), id)
	var b64Bytes int64
	nested := 1
	for nested > 0 {
		tok, err := p.dec.Token()
		if err != nil {
			return unexpectedEOF(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			nested++
		case xml.CharData:
			for _, b := range t {
				if !isASCIIWhitespace(b) {
					b64Bytes++
				}
			}
		case xml.EndElement:
			nested--
		}
	}
	if id == "" || !imageTypes[mediaType] || len(p.book.Images) >= MaxImages {
		return nil
	}
	key := strings.ToLower(id)
	if p.seenImgs[key] {
		return nil
	}
	p.seenImgs[key] = true
	p.book.Images = append(p.book.Images, epubutil.Image{
		Part:      id,
		MediaType: mediaType,
		Size:      (b64Bytes / 4) * 3,
	})
	return nil
}

func normalizeImageMediaType(raw, id string) string {
	ct := strings.ToLower(strings.TrimSpace(raw))
	if semi := strings.IndexByte(ct, ';'); semi >= 0 {
		ct = strings.TrimSpace(ct[:semi])
	}
	if ct == "image/jpg" {
		return "image/jpeg"
	}
	if ct != "" {
		return ct
	}
	switch strings.ToLower(path.Ext(id)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	default:
		return ""
	}
}

func parseSeriesIndex(raw string) float64 {
	v, err := strconv.ParseFloat(strings.TrimSpace(raw), 64)
	if err != nil || math.IsNaN(v) || math.IsInf(v, 0) || v <= 0 {
		return 0
	}
	return v
}

func unexpectedEOF(err error) error {
	if errors.Is(err, io.EOF) {
		return fmt.Errorf("%w: unexpected end of FB2 document", ErrMalformed)
	}
	return err
}
