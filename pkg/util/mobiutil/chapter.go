package mobiutil

// cspell:ignore epubutil mobiutil docreadutil kf8 filepos recindex pagebreak mbp

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"slices"
	"sort"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

const maxRewriteTagBytes = 64 << 10

// ChapterParams says which chapter [WriteChapter] streams and where.
type ChapterParams struct {
	// Ctx ends the stream early when it is done; nil never does.
	Ctx context.Context
	// Source and Size are the Kindle file, read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] read from Source.
	Book *Book
	// Spine is the chapter's index in Book.Spine.
	Spine int
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the conversion; zero is docreadutil's defaults.
	Limits docreadutil.Limits
}

// WriteChapter streams one chapter of a Kindle book through
// [docreadutil.ConvertXHTML], producing the exact same NDJSON block stream
// format as EPUB. Text is decompressed record-by-record without buffering the
// whole file.
//
// A spine index out of range is [ErrNoChapter], and a protected book is
// [ErrProtected], both before anything is written.
func WriteChapter(params ChapterParams) (docreadutil.ConvertResult, error) {
	book := params.Book
	if book == nil || params.Spine < 0 || params.Spine >= len(book.Spine) {
		return docreadutil.ConvertResult{}, fmt.Errorf("%w: %d", ErrNoChapter, params.Spine)
	}
	if book.Protected {
		return docreadutil.ConvertResult{}, ErrProtected
	}

	var raw io.Reader
	if book.IsKF8 {
		raw = book.kf8ChapterReader(params.Source, params.Spine)
	} else {
		raw = book.mobi6ChapterReader(params.Source, params.Spine)
	}

	// Cap chapter bytes read so a malformed index cannot stream unboundedly.
	bounded := &io.LimitedReader{R: raw, N: MaxChapterBytes + 1}
	var htmlReader io.Reader = bounded
	if book.header.textEncoding == encodingCP1252 {
		htmlReader = &cp1252Reader{r: htmlReader}
	}
	htmlReader = newKindleHTMLRewriter(htmlReader, book)

	res, err := docreadutil.ConvertXHTML(docreadutil.XHTMLParams{
		Ctx:     params.Ctx,
		Source:  htmlReader,
		Package: mobiPackage{src: params.Source, book: book},
		Spine:   params.Spine,
		Out:     params.Out,
		Limits:  params.Limits,
	})
	if err != nil {
		return res, err
	}
	if bounded.N <= 0 {
		return res, fmt.Errorf("%w: chapter %d exceeds %d bytes", ErrTooLarge, params.Spine, MaxChapterBytes)
	}
	return res, nil
}

// kf8ChapterReader reconstructs one KF8 XHTML chapter from its skeleton and
// fragments as a streaming io.MultiReader over textStreamReader pieces.
func (b *Book) kf8ChapterReader(src io.ReaderAt, spine int) io.Reader {
	if spine < 0 || spine >= len(b.skeletons) || len(b.flows) == 0 {
		return bytes.NewReader(nil)
	}
	skel := b.skeletons[spine]
	flow0Start := b.flows[0].start

	var frags []kf8Fragment
	for _, fr := range b.fragments {
		if fr.fileNum == spine {
			frags = append(frags, fr)
		}
	}
	sort.SliceStable(frags, func(i, j int) bool {
		if frags[i].insertPos != frags[j].insertPos {
			return frags[i].insertPos < frags[j].insertPos
		}
		return frags[i].seqNum < frags[j].seqNum
	})

	pieces := make([]io.Reader, 0, len(frags)*2+1)
	var cursor int64
	for _, fr := range frags {
		rel := fr.insertPos - skel.start
		if rel < cursor {
			rel = cursor
		}
		if rel > skel.length {
			rel = skel.length
		}
		if rel > cursor {
			pieces = append(pieces, newTextStreamReader(src, b, flow0Start+skel.start+cursor, flow0Start+skel.start+rel))
		}
		if fr.length > 0 {
			pieces = append(pieces, newTextStreamReader(src, b, flow0Start+fr.start, flow0Start+fr.start+fr.length))
		}
		cursor = rel
	}
	if cursor < skel.length {
		pieces = append(pieces, newTextStreamReader(src, b, flow0Start+skel.start+cursor, flow0Start+skel.start+skel.length))
	}
	return io.MultiReader(pieces...)
}

// mobi6ChapterReader streams one MOBI6 chapter's byte range, injecting anchor
// tags at any referenced filepos byte offsets inside the chapter.
func (b *Book) mobi6ChapterReader(src io.ReaderAt, spine int) io.Reader {
	if spine < 0 || spine >= len(b.chapters) {
		return bytes.NewReader(nil)
	}
	ch := b.chapters[spine]
	base := newTextStreamReader(src, b, ch.start, ch.end)

	// Find referenced filepos targets strictly inside (ch.start, ch.end).
	lo := sort.Search(len(b.fileposMarks), func(i int) bool { return b.fileposMarks[i] > ch.start })
	hi := sort.Search(len(b.fileposMarks), func(i int) bool { return b.fileposMarks[i] >= ch.end })
	if lo >= hi {
		return base
	}
	return &fileposAnchorReader{
		r:     base,
		pos:   ch.start,
		marks: b.fileposMarks[lo:hi],
	}
}

// fileposAnchorReader injects <a id="pos-NNNN"></a> anchors at raw decompressed
// byte offsets referenced by MOBI6 filepos links, waiting until outside a tag.
type fileposAnchorReader struct {
	r       io.Reader
	pos     int64
	marks   []int64
	markIdx int
	inTag   bool
	inBuf   [4096]byte
	pending []byte
}

func (f *fileposAnchorReader) Read(p []byte) (int, error) {
	if len(f.pending) > 0 {
		n := copy(p, f.pending)
		f.pending = f.pending[n:]
		return n, nil
	}
	n, err := f.r.Read(f.inBuf[:])
	if n == 0 {
		return 0, err
	}
	f.pending = f.pending[:0]
	for _, b := range f.inBuf[:n] {
		for f.markIdx < len(f.marks) && f.pos >= f.marks[f.markIdx] && !f.inTag {
			f.pending = fmt.Appendf(f.pending, `<a id="pos-%d"></a>`, f.marks[f.markIdx])
			f.markIdx++
		}
		switch b {
		case '<':
			f.inTag = true
		case '>':
			f.inTag = false
		}
		f.pending = append(f.pending, b)
		f.pos++
	}
	copied := copy(p, f.pending)
	f.pending = f.pending[copied:]
	return copied, err
}

// scanMOBI6 streams all MOBI6 text records one record at a time to record exact
// record offsets, collect referenced filepos targets, and split chapters at
// <mbp:pagebreak/> (with a bounded maxAutoChapterBytes fallback when absent).
func (b *Book) scanMOBI6(src io.ReaderAt) error {
	b.recordOffs = make([]int64, b.header.textRecordCount+1)
	var total int64

	var chapterStart int64
	var lastCleanSplit int64
	var inTag bool
	var tagStart int64
	var tagBuf []byte
	fileposSet := map[int64]struct{}{}

	emitChapter := func(end int64) {
		if end <= chapterStart || len(b.chapters) >= MaxSpine {
			chapterStart = end
			lastCleanSplit = end
			return
		}
		b.chapters = append(b.chapters, byteRange{start: chapterStart, end: end})
		chapterStart = end
		lastCleanSplit = end
	}

	for i := range b.header.textRecordCount {
		rec, err := b.readTextRecord(src, i)
		if err != nil {
			return err
		}
		if b.header.textLength > 0 && total+int64(len(rec)) > b.header.textLength {
			rec = rec[:b.header.textLength-total]
		}
		if total+int64(len(rec)) > MaxTotalTextBytes {
			return fmt.Errorf("%w: decompressed text exceeds %d bytes", ErrTooLarge, MaxTotalTextBytes)
		}

		for j, ch := range rec {
			absPos := total + int64(j)
			if !inTag {
				if ch == '<' {
					inTag = true
					tagStart = absPos
					tagBuf = append(tagBuf[:0], '<')
				}
			} else {
				if len(tagBuf) < 4096 {
					tagBuf = append(tagBuf, ch)
				}
				if ch == '>' {
					inTag = false
					tagEnd := absPos + 1
					tagLower := strings.ToLower(string(tagBuf))
					switch {
					case strings.HasPrefix(tagLower, "<mbp:pagebreak"):
						if tagStart > chapterStart {
							emitChapter(tagStart)
						}
						chapterStart = tagEnd
						lastCleanSplit = tagEnd
					case strings.HasPrefix(tagLower, "<a ") || strings.HasPrefix(tagLower, "<a\t") || strings.HasPrefix(tagLower, "<a\n"):
						if fp, ok := extractAttrInt(string(tagBuf), "filepos"); ok && fp >= 0 && len(fileposSet) < maxFileposTargets {
							fileposSet[fp] = struct{}{}
						}
					case isBlockSplitTag(tagLower):
						lastCleanSplit = tagEnd
					}
					if lastCleanSplit <= chapterStart {
						lastCleanSplit = tagEnd
					}
					if tagEnd-chapterStart >= maxAutoChapterBytes {
						if lastCleanSplit > chapterStart {
							emitChapter(lastCleanSplit)
						} else {
							emitChapter(tagEnd)
						}
					}
				}
			}
			// Fallback split even inside giant plain text without tags.
			if !inTag && (absPos+1)-chapterStart >= maxAutoChapterBytes*2 {
				emitChapter(absPos + 1)
			}
		}

		total += int64(len(rec))
		b.recordOffs[i+1] = total
	}

	if total > chapterStart {
		emitChapter(total)
	}
	if len(b.chapters) == 0 && total > 0 {
		b.chapters = []byteRange{{start: 0, end: total}}
	}

	b.fileposMarks = make([]int64, 0, len(fileposSet))
	for off := range fileposSet {
		if off < total {
			b.fileposMarks = append(b.fileposMarks, off)
		}
	}
	slices.Sort(b.fileposMarks)

	b.Spine = make([]epubutil.SpineItem, len(b.chapters))
	for i, ch := range b.chapters {
		b.Spine[i] = epubutil.SpineItem{
			Part:      fmt.Sprintf("ch/%d", i),
			MediaType: "text/html",
			Linear:    true,
			Size:      ch.end - ch.start,
		}
	}
	return nil
}

func isBlockSplitTag(tagLower string) bool {
	for _, prefix := range []string{"</p>", "</div>", "</h1>", "</h2>", "</h3>", "</h4>", "</h5>", "</h6>", "</blockquote>", "<hr>", "<hr/>", "<hr "} {
		if strings.HasPrefix(tagLower, prefix) {
			return true
		}
	}
	return false
}

// mobiPackage implements docreadutil.XHTMLPackage for Kindle chapters.
type mobiPackage struct {
	src  io.ReaderAt
	book *Book
}

func (m mobiPackage) Resolve(href string) (string, bool) {
	lower := lowerASCII(strings.TrimSpace(href))
	if strings.HasPrefix(lower, "img/") {
		if img, ok := m.book.Image(lower); ok {
			return img.Part, true
		}
		return "", false
	}
	if idx, ok := parsePrefixedIndex(lower, "ch/"); ok && idx < len(m.book.Spine) {
		return fmt.Sprintf("ch/%d", idx), true
	}
	if idx, ok := parsePrefixedIndex(lower, "flow/"); ok && idx >= 1 && idx < len(m.book.flows) {
		return fmt.Sprintf("flow/%d", idx), true
	}
	return "", false
}

func (m mobiPackage) Spine(part string) (int, bool) {
	idx, ok := parsePrefixedIndex(lowerASCII(part), "ch/")
	if !ok || idx >= len(m.book.Spine) {
		return 0, false
	}
	return idx, true
}

func (m mobiPackage) Open(part string, limit int64) (io.ReadCloser, error) {
	idx, ok := parsePrefixedIndex(lowerASCII(part), "flow/")
	if !ok || idx < 1 || idx >= len(m.book.flows) {
		return nil, fmt.Errorf("%w: %s", ErrNoImage, part)
	}
	fl := m.book.flows[idx]
	r := io.LimitReader(newTextStreamReader(m.src, m.book, fl.start, fl.end), limit)
	if m.book.header.textEncoding == encodingCP1252 {
		r = &cp1252Reader{r: r}
	}
	return io.NopCloser(r), nil
}

func parsePrefixedIndex(s, prefix string) (int, bool) {
	if !strings.HasPrefix(s, prefix) {
		return 0, false
	}
	n, err := strconv.Atoi(s[len(prefix):])
	if err != nil || n < 0 {
		return 0, false
	}
	return n, true
}

// kindleHTMLRewriter streams HTML from r while rewriting Kindle-specific
// attributes (MOBI6 recindex/filepos, KF8 kindle:embed/kindle:flow/kindle:pos)
// into standard relative src/href attributes that docreadutil.ConvertXHTML
// resolves through mobiPackage.
type kindleHTMLRewriter struct {
	r       io.Reader
	book    *Book
	inTag   bool
	tagBuf  []byte
	inBuf   [4096]byte
	pending []byte
}

func newKindleHTMLRewriter(r io.Reader, book *Book) *kindleHTMLRewriter {
	return &kindleHTMLRewriter{r: r, book: book}
}

func (w *kindleHTMLRewriter) Read(p []byte) (int, error) {
	for len(w.pending) == 0 {
		n, err := w.r.Read(w.inBuf[:])
		if n == 0 {
			if len(w.tagBuf) > 0 {
				w.pending = append(w.pending, w.tagBuf...)
				w.tagBuf = w.tagBuf[:0]
				break
			}
			return 0, err
		}
		for _, ch := range w.inBuf[:n] {
			if !w.inTag {
				if ch == '<' {
					w.inTag = true
					w.tagBuf = append(w.tagBuf[:0], '<')
				} else {
					w.pending = append(w.pending, ch)
				}
				continue
			}
			w.tagBuf = append(w.tagBuf, ch)
			if ch == '>' {
				w.inTag = false
				w.pending = append(w.pending, w.rewriteTag(w.tagBuf)...)
				w.tagBuf = w.tagBuf[:0]
			} else if len(w.tagBuf) >= maxRewriteTagBytes {
				// Pathological huge tag: flush unmodified to keep memory bounded.
				w.inTag = false
				w.pending = append(w.pending, w.tagBuf...)
				w.tagBuf = w.tagBuf[:0]
			}
		}
		if err != nil && err != io.EOF {
			return copy(p, w.pending), err
		}
		if err == io.EOF && len(w.tagBuf) > 0 {
			w.pending = append(w.pending, w.tagBuf...)
			w.tagBuf = w.tagBuf[:0]
		}
		if len(w.pending) == 0 && err == io.EOF {
			return 0, io.EOF
		}
	}
	n := copy(p, w.pending)
	w.pending = w.pending[n:]
	return n, nil
}

// rewriteTag transforms Kindle-specific tags/attributes while leaving all
// ordinary HTML tags untouched.
func (w *kindleHTMLRewriter) rewriteTag(raw []byte) []byte {
	if len(raw) < 3 || raw[1] == '/' || raw[1] == '!' || raw[1] == '?' {
		return raw
	}
	tagStr := string(raw)
	tagLower := strings.ToLower(tagStr)
	if strings.HasPrefix(tagLower, "<mbp:pagebreak") {
		return nil
	}
	needsRewrite := strings.Contains(tagLower, "recindex") ||
		strings.Contains(tagLower, "filepos") ||
		strings.Contains(tagLower, "kindle:")
	if !needsRewrite {
		return raw
	}

	name, attrs, selfClose := parseHTMLTag(tagStr)
	if name == "" {
		return raw
	}
	nameLower := strings.ToLower(name)

	var out []htmlAttr
	hasSrc := false
	hasHref := false
	for _, a := range attrs {
		kLower := strings.ToLower(a.key)
		switch {
		case nameLower == "img" && kLower == "recindex":
			if idx, err := strconv.Atoi(strings.TrimSpace(a.val)); err == nil {
				if part, ok := w.book.imagesByIdx[idx]; ok {
					out = append(out, htmlAttr{key: "src", val: part})
					hasSrc = true
				}
			}
		case kLower == "src" && strings.HasPrefix(strings.ToLower(strings.TrimSpace(a.val)), "kindle:embed:"):
			if part, ok := w.resolveKindleEmbed(a.val); ok {
				out = append(out, htmlAttr{key: "src", val: part})
				hasSrc = true
			}
		case nameLower == "a" && kLower == "filepos":
			if off, err := strconv.ParseInt(strings.TrimSpace(a.val), 10, 64); err == nil {
				if href, ok := w.resolveFilepos(off); ok {
					out = append(out, htmlAttr{key: "href", val: href})
					hasHref = true
				}
			}
		case kLower == "href" && strings.HasPrefix(strings.ToLower(strings.TrimSpace(a.val)), "kindle:"):
			if href, ok := w.resolveKindleHref(a.val); ok {
				out = append(out, htmlAttr{key: "href", val: href})
				hasHref = true
			}
		default:
			out = append(out, a)
		}
	}
	// Avoid duplicate src/href if both recindex+src or filepos+href appeared.
	var sb strings.Builder
	sb.WriteByte('<')
	sb.WriteString(name)
	seenSrc, seenHref := false, false
	for _, a := range out {
		kl := strings.ToLower(a.key)
		if kl == "src" && hasSrc {
			if seenSrc {
				continue
			}
			seenSrc = true
		}
		if kl == "href" && hasHref {
			if seenHref {
				continue
			}
			seenHref = true
		}
		sb.WriteByte(' ')
		sb.WriteString(a.key)
		if a.hasVal || a.val != "" {
			sb.WriteString(`="`)
			sb.WriteString(strings.ReplaceAll(a.val, `"`, "&quot;"))
			sb.WriteByte('"')
		}
	}
	if selfClose {
		sb.WriteString("/>")
	} else {
		sb.WriteByte('>')
	}
	return []byte(sb.String())
}

func (w *kindleHTMLRewriter) resolveKindleEmbed(val string) (string, bool) {
	rest := strings.TrimSpace(val)[len("kindle:embed:"):]
	code, _, _ := strings.Cut(rest, "?")
	idx, ok := parseBase32(code)
	if !ok {
		return "", false
	}
	part, ok := w.book.imagesByIdx[idx]
	return part, ok
}

func (w *kindleHTMLRewriter) resolveKindleHref(val string) (string, bool) {
	trimmed := strings.TrimSpace(val)
	lower := strings.ToLower(trimmed)
	switch {
	case strings.HasPrefix(lower, "kindle:flow:"):
		rest := trimmed[len("kindle:flow:"):]
		code, _, _ := strings.Cut(rest, "?")
		idx, ok := parseBase32(code)
		if !ok || idx < 1 || idx >= len(w.book.flows) {
			return "", false
		}
		return fmt.Sprintf("flow/%d", idx), true
	case strings.HasPrefix(lower, "kindle:pos:fid:"):
		rest := trimmed[len("kindle:pos:fid:"):]
		fidStr, _, _ := strings.Cut(rest, ":")
		fid, ok := parseBase32(fidStr)
		if !ok || fid < 0 || fid >= len(w.book.fragments) {
			return "", false
		}
		spine := w.book.fragments[fid].fileNum
		if spine < 0 || spine >= len(w.book.Spine) {
			return "", false
		}
		return fmt.Sprintf("ch/%d", spine), true
	default:
		return "", false
	}
}

func (w *kindleHTMLRewriter) resolveFilepos(off int64) (string, bool) {
	spine := w.book.spineForMOBI6Offset(off)
	if spine < 0 {
		return "", false
	}
	if off > w.book.chapters[spine].start {
		return fmt.Sprintf("ch/%d#pos-%d", spine, off), true
	}
	return fmt.Sprintf("ch/%d", spine), true
}

// parseBase32 parses a KF8 base-32 integer (digits 0-9, A-V).
func parseBase32(s string) (int, bool) {
	s = strings.TrimSpace(s)
	if len(s) == 0 || len(s) > 8 {
		return 0, false
	}
	var v int64
	for i := range len(s) {
		c := s[i]
		var d int64
		switch {
		case c >= '0' && c <= '9':
			d = int64(c - '0')
		case c >= 'A' && c <= 'V':
			d = int64(c-'A') + 10
		case c >= 'a' && c <= 'v':
			d = int64(c-'a') + 10
		default:
			return 0, false
		}
		v = v*32 + d
		if v > 1<<24 {
			return 0, false
		}
	}
	return int(v), true
}

type htmlAttr struct {
	key    string
	val    string
	hasVal bool
}

// parseHTMLTag parses a single start/self-closing tag "<name attr=val ...>".
func parseHTMLTag(tag string) (name string, attrs []htmlAttr, selfClose bool) {
	s := strings.TrimSpace(tag)
	if len(s) < 2 || s[0] != '<' || s[len(s)-1] != '>' {
		return "", nil, false
	}
	s = s[1 : len(s)-1]
	if strings.HasSuffix(s, "/") {
		selfClose = true
		s = strings.TrimRight(s[:len(s)-1], " \t\r\n")
	}
	i := 0
	for i < len(s) && isASCIIWhite(s[i]) {
		i++
	}
	nameStart := i
	for i < len(s) && !isASCIIWhite(s[i]) && s[i] != '/' {
		i++
	}
	name = s[nameStart:i]
	if name == "" {
		return "", nil, false
	}
	for i < len(s) {
		for i < len(s) && isASCIIWhite(s[i]) {
			i++
		}
		if i >= len(s) {
			break
		}
		kStart := i
		for i < len(s) && !isASCIIWhite(s[i]) && s[i] != '=' {
			i++
		}
		key := s[kStart:i]
		if key == "" {
			i++
			continue
		}
		for i < len(s) && isASCIIWhite(s[i]) {
			i++
		}
		if i >= len(s) || s[i] != '=' {
			attrs = append(attrs, htmlAttr{key: key})
			continue
		}
		i++ // skip '='
		for i < len(s) && isASCIIWhite(s[i]) {
			i++
		}
		var val string
		if i < len(s) && (s[i] == '"' || s[i] == '\'') {
			q := s[i]
			i++
			vStart := i
			for i < len(s) && s[i] != q {
				i++
			}
			val = s[vStart:i]
			if i < len(s) {
				i++
			}
		} else {
			vStart := i
			for i < len(s) && !isASCIIWhite(s[i]) {
				i++
			}
			val = s[vStart:i]
		}
		attrs = append(attrs, htmlAttr{key: key, val: val, hasVal: true})
	}
	return name, attrs, selfClose
}

func extractAttrInt(tag, attrName string) (int64, bool) {
	_, attrs, _ := parseHTMLTag(tag)
	for _, a := range attrs {
		if strings.EqualFold(a.key, attrName) {
			v, err := strconv.ParseInt(strings.TrimSpace(a.val), 10, 64)
			if err == nil {
				return v, true
			}
		}
	}
	return 0, false
}

func isASCIIWhite(b byte) bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n'
}
