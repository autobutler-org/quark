package books

// cspell:ignore xref xrefs startxref endobj objstm Predictor Prev unpredict paeth parms ferr

import (
	"bytes"
	"compress/zlib"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
	"unicode/utf16"
)

// Bounds on reading one PDF. Every read is a window at an offset the file
// names, never the whole file, and every decoded stream draws on one budget.
const (
	// pdfHeaderBytes is how far into the file "%PDF-" may sit.
	pdfHeaderBytes = 1024
	// pdfTailBytes is how much of the end is searched for "startxref".
	pdfTailBytes = 2048
	// pdfWindowBytes is the most read for one object, cross-reference
	// subsection header, or trailer dictionary.
	pdfWindowBytes = 64 << 10
	// pdfMaxStreamBytes bounds one decoded cross-reference or object stream.
	pdfMaxStreamBytes = 4 << 20
	// pdfMaxDecodedBytes bounds every stream decoded from one file together.
	pdfMaxDecodedBytes = 16 << 20
	// pdfMaxSections bounds the cross-reference sections followed through
	// /Prev and /XRefStm.
	pdfMaxSections = 32
	// pdfLineBytes is what is read for one subsection header line.
	pdfLineBytes = 128
	// pdfMaxSubsections bounds the subsections of every classic table in
	// one file together.
	pdfMaxSubsections = 4096
	// pdfMaxLookups bounds the objects resolved from one file.
	pdfMaxLookups = 256
	// pdfMaxNesting bounds nested arrays and dictionaries, and nested
	// object lookups (a stream whose /Length is in an object stream).
	pdfMaxNesting = 32
	// pdfMaxPages is the largest page count believed.
	pdfMaxPages = 1_000_000
)

var (
	// errPDFEncrypted is a PDF whose strings are encrypted.
	errPDFEncrypted = errors.New("books: the pdf is encrypted")
	// errPDFMalformed is a PDF this reader cannot follow: damaged, or built
	// from a structure it does not handle.
	errPDFMalformed = errors.New("books: the pdf is malformed")
	// errPDFTooLarge is a PDF past one of the read bounds above.
	errPDFTooLarge = errors.New("books: the pdf is too large to read")
)

// pdfInfo is what a PDF says about itself.
type pdfInfo struct {
	Title     string
	Author    string
	PageCount int
}

// readPDFInfo reads the document information dictionary and the page count
// of the PDF in src, size bytes long. It reads the end of the file for the
// cross-reference data and then only the objects it needs.
func readPDFInfo(src io.ReaderAt, size int64) (pdfInfo, error) {
	r := &pdfReader{src: src, size: size, budget: pdfMaxDecodedBytes, objStreams: map[int64]pdfObjStm{}}
	if err := r.open(); err != nil {
		return pdfInfo{}, err
	}
	var info pdfInfo
	if dict, ok := r.resolve(r.info).(pdfDict); ok {
		info.Title = pdfText(r.resolve(dict["Title"]))
		info.Author = pdfText(r.resolve(dict["Author"]))
	}
	if root, ok := r.resolve(r.root).(pdfDict); ok {
		if pages, ok := r.resolve(root["Pages"]).(pdfDict); ok {
			if n, ok := r.resolve(pages["Count"]).(int64); ok && n > 0 && n <= pdfMaxPages {
				info.PageCount = int(n)
			}
		}
	}
	return info, nil
}

// PDF values. A string is []byte, a number int64 or float64, and null nil.
type (
	pdfName  string
	pdfDict  map[pdfName]any
	pdfArray []any
	pdfRef   struct{ num, gen int64 }
	// pdfStream is a stream object: its dictionary and where its data starts.
	pdfStream struct {
		dict   pdfDict
		offset int64
	}
)

// pdfEntry is one cross-reference entry.
type pdfEntry struct {
	// kind is 1 for an object in the file at offset, and 2 for one at
	// index in object stream stm.
	kind   int
	offset int64
	stm    int64
	index  int64
}

// pdfSection is one cross-reference section: a classic table's subsections,
// or a decoded cross-reference stream.
type pdfSection struct {
	subs []pdfSubsection
	// stream is a decoded cross-reference stream, its field widths and its
	// (first, count) pairs.
	stream []byte
	widths [3]int
	index  []int64
}

// pdfSubsection is one classic subsection: count entries from first, the
// 20-byte entries starting at at.
type pdfSubsection struct {
	first, count, at int64
}

// pdfReader resolves objects of one PDF. It is not safe for concurrent use.
type pdfReader struct {
	src      io.ReaderAt
	size     int64
	sections []pdfSection
	root     any
	info     any
	budget   int64
	lookups  int
	nesting  int
	// subsections counts the classic subsections read, against
	// pdfMaxSubsections.
	subsections int
	objStreams  map[int64]pdfObjStm
}

// pdfObjStm is a decoded object stream with its /First and /N.
type pdfObjStm struct {
	data     []byte
	first, n int64
}

// open checks the header, follows the cross-reference chain from
// startxref, and keeps the newest /Root and /Info.
func (r *pdfReader) open() error {
	head := r.window(0, pdfHeaderBytes)
	if !bytes.Contains(head, []byte("%PDF-")) {
		return fmt.Errorf("%w: no header", errPDFMalformed)
	}
	tailAt := max(r.size-pdfTailBytes, 0)
	tail := r.window(tailAt, pdfTailBytes)
	i := bytes.LastIndex(tail, []byte("startxref"))
	if i < 0 {
		return fmt.Errorf("%w: no startxref", errPDFMalformed)
	}
	lex := &pdfLexer{b: tail, pos: i + len("startxref")}
	next, ok := lex.integer()
	if !ok {
		return fmt.Errorf("%w: startxref names no offset", errPDFMalformed)
	}
	seen := map[int64]bool{}
	var pending []int64
	var encrypt any
	for {
		if len(r.sections) >= pdfMaxSections {
			return fmt.Errorf("%w: more than %d cross-reference sections", errPDFTooLarge, pdfMaxSections)
		}
		if seen[next] {
			return fmt.Errorf("%w: cross-reference sections loop", errPDFMalformed)
		}
		seen[next] = true
		section, trailer, err := r.loadSection(next)
		if err != nil {
			return err
		}
		r.sections = append(r.sections, section)
		for key, dst := range map[pdfName]*any{"Root": &r.root, "Info": &r.info, "Encrypt": &encrypt} {
			if *dst == nil && trailer[key] != nil {
				*dst = trailer[key]
			}
		}
		// A hybrid file's /XRefStm is read right after its table, before
		// the older sections /Prev names.
		if stm, ok := trailer["XRefStm"].(int64); ok && !seen[stm] {
			pending = append(pending, stm)
		}
		if prev, ok := trailer["Prev"].(int64); ok {
			pending = append(pending, prev)
		}
		if len(pending) == 0 {
			break
		}
		next, pending = pending[0], pending[1:]
	}
	if encrypt != nil {
		return errPDFEncrypted
	}
	return nil
}

// window reads up to n bytes at off, fewer at the end of the file. A read
// error is an empty window, which every caller treats as malformed.
func (r *pdfReader) window(off int64, n int) []byte {
	if off < 0 || off >= r.size {
		return nil
	}
	n = int(min(int64(n), r.size-off))
	buf := make([]byte, n)
	got, err := r.src.ReadAt(buf, off)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil
	}
	return buf[:got]
}

// loadSection reads the cross-reference section at off, classic or stream,
// and its trailer dictionary.
func (r *pdfReader) loadSection(off int64) (pdfSection, pdfDict, error) {
	buf := r.window(off, pdfWindowBytes)
	lex := &pdfLexer{b: buf}
	lex.skipSpace()
	if bytes.HasPrefix(buf[lex.pos:], []byte("xref")) {
		return r.loadTable(off + int64(lex.pos+len("xref")))
	}
	obj, err := r.objectAt(off, -1)
	if err != nil {
		return pdfSection{}, nil, err
	}
	stm, ok := obj.(pdfStream)
	if !ok {
		return pdfSection{}, nil, fmt.Errorf("%w: startxref names neither a table nor a stream", errPDFMalformed)
	}
	section, err := r.xrefStream(stm)
	return section, stm.dict, err
}

// loadTable reads a classic table's subsection headers from at and the
// trailer after them. Entries are not read: each is 20 bytes, so one is
// found by arithmetic when it is looked up.
func (r *pdfReader) loadTable(at int64) (pdfSection, pdfDict, error) {
	var section pdfSection
	for {
		buf := r.window(at, pdfLineBytes)
		lex := &pdfLexer{b: buf}
		lex.skipSpace()
		if bytes.HasPrefix(buf[lex.pos:], []byte("trailer")) {
			lex = &pdfLexer{b: r.window(at+int64(lex.pos+len("trailer")), pdfWindowBytes)}
			v, err := lex.value(0)
			if err != nil {
				return pdfSection{}, nil, err
			}
			trailer, ok := v.(pdfDict)
			if !ok {
				return pdfSection{}, nil, fmt.Errorf("%w: the trailer is not a dictionary", errPDFMalformed)
			}
			return section, trailer, nil
		}
		first, ok1 := lex.integer()
		count, ok2 := lex.integer()
		if !ok1 || !ok2 || first < 0 || count < 0 {
			return pdfSection{}, nil, fmt.Errorf("%w: a bad cross-reference subsection", errPDFMalformed)
		}
		if r.subsections++; r.subsections > pdfMaxSubsections {
			return pdfSection{}, nil, fmt.Errorf("%w: more than %d cross-reference subsections", errPDFTooLarge, pdfMaxSubsections)
		}
		lex.skipSpace()
		start := at + int64(lex.pos)
		if count > (r.size-start)/20 {
			return pdfSection{}, nil, fmt.Errorf("%w: a subsection runs past the end of the file", errPDFMalformed)
		}
		section.subs = append(section.subs, pdfSubsection{first: first, count: count, at: start})
		at = start + count*20
	}
}

// xrefStream decodes a cross-reference stream.
func (r *pdfReader) xrefStream(stm pdfStream) (pdfSection, error) {
	widths, ok := stm.dict["W"].(pdfArray)
	if !ok || len(widths) != 3 {
		return pdfSection{}, fmt.Errorf("%w: a cross-reference stream without /W", errPDFMalformed)
	}
	var section pdfSection
	rowLen := 0
	for i, w := range widths {
		n, ok := w.(int64)
		if !ok || n < 0 || n > 8 {
			return pdfSection{}, fmt.Errorf("%w: a bad /W", errPDFMalformed)
		}
		section.widths[i] = int(n)
		rowLen += int(n)
	}
	if rowLen == 0 {
		return pdfSection{}, fmt.Errorf("%w: a bad /W", errPDFMalformed)
	}
	if index, ok := stm.dict["Index"].(pdfArray); ok {
		if len(index)%2 != 0 {
			return pdfSection{}, fmt.Errorf("%w: a bad /Index", errPDFMalformed)
		}
		for _, v := range index {
			n, ok := v.(int64)
			if !ok || n < 0 {
				return pdfSection{}, fmt.Errorf("%w: a bad /Index", errPDFMalformed)
			}
			section.index = append(section.index, n)
		}
	} else if size, ok := stm.dict["Size"].(int64); ok && size >= 0 {
		section.index = []int64{0, size}
	} else {
		return pdfSection{}, fmt.Errorf("%w: a cross-reference stream without /Size", errPDFMalformed)
	}
	data, err := r.streamData(stm)
	if err != nil {
		return pdfSection{}, err
	}
	rows := int64(len(data) / rowLen)
	for i := 1; i < len(section.index); i += 2 {
		if rows -= section.index[i]; rows < 0 {
			return pdfSection{}, fmt.Errorf("%w: /Index names more entries than the stream holds", errPDFMalformed)
		}
	}
	section.stream = data
	return section, nil
}

// lookup finds an object's entry, newest section first. A free entry is
// passed over: a hybrid file's table marks the objects its /XRefStm holds as
// free.
func (r *pdfReader) lookup(num int64) (pdfEntry, bool) {
	for _, s := range r.sections {
		if e, ok := r.lookupIn(s, num); ok {
			return e, true
		}
	}
	return pdfEntry{}, false
}

// lookupIn finds an object's entry in one section.
func (r *pdfReader) lookupIn(s pdfSection, num int64) (pdfEntry, bool) {
	for _, sub := range s.subs {
		if num < sub.first || num-sub.first >= sub.count {
			continue
		}
		raw := r.window(sub.at+(num-sub.first)*20, 20)
		fields := strings.Fields(string(raw))
		if len(fields) < 3 {
			return pdfEntry{}, false
		}
		off, err := strconv.ParseInt(fields[0], 10, 64)
		if err != nil {
			return pdfEntry{}, false
		}
		return pdfEntry{kind: 1, offset: off}, fields[2] == "n"
	}
	rowLen := s.widths[0] + s.widths[1] + s.widths[2]
	var row int64
	for i := 0; i+1 < len(s.index); i += 2 {
		first, count := s.index[i], s.index[i+1]
		if num >= first && num-first < count {
			at := (row + num - first) * int64(rowLen)
			if at < 0 || at+int64(rowLen) > int64(len(s.stream)) {
				return pdfEntry{}, false
			}
			fields := s.stream[at : at+int64(rowLen)]
			kind := int64(1)
			if s.widths[0] > 0 {
				kind = beUint(fields[:s.widths[0]])
			}
			a := beUint(fields[s.widths[0] : s.widths[0]+s.widths[1]])
			b := beUint(fields[s.widths[0]+s.widths[1]:])
			switch kind {
			case 1:
				return pdfEntry{kind: 1, offset: a}, true
			case 2:
				return pdfEntry{kind: 2, stm: a, index: b}, true
			}
			return pdfEntry{}, false
		}
		row += count
		if row < 0 {
			return pdfEntry{}, false
		}
	}
	return pdfEntry{}, false
}

// beUint reads a big-endian unsigned number of up to 8 bytes, clamped to
// int64; an out-of-range offset fails where it is used.
func beUint(b []byte) int64 {
	var n uint64
	for _, c := range b {
		n = n<<8 | uint64(c)
	}
	if n > 1<<62 {
		return -1
	}
	return int64(n)
}

// resolve follows v while it is a reference. Anything that cannot be
// resolved is nil, the PDF null.
func (r *pdfReader) resolve(v any) any {
	for range 8 {
		ref, ok := v.(pdfRef)
		if !ok {
			return v
		}
		v = r.object(ref.num)
	}
	return nil
}

// object reads object num, or nil.
func (r *pdfReader) object(num int64) any {
	if r.lookups >= pdfMaxLookups || r.nesting >= pdfMaxNesting {
		return nil
	}
	r.lookups++
	r.nesting++
	defer func() { r.nesting-- }()
	e, ok := r.lookup(num)
	if !ok {
		return nil
	}
	switch e.kind {
	case 1:
		v, err := r.objectAt(e.offset, num)
		if err != nil {
			return nil
		}
		return v
	case 2:
		return r.inObjStm(e.stm, e.index, num)
	}
	return nil
}

// objectAt parses the indirect object at off, checking its number when num
// is not -1. A stream comes back as a pdfStream with its data unread.
func (r *pdfReader) objectAt(off, num int64) (any, error) {
	buf := r.window(off, pdfWindowBytes)
	lex := &pdfLexer{b: buf}
	n, ok1 := lex.integer()
	_, ok2 := lex.integer()
	if !ok1 || !ok2 || !lex.keyword("obj") || (num >= 0 && n != num) {
		return nil, fmt.Errorf("%w: no object at %d", errPDFMalformed, off)
	}
	v, err := lex.value(0)
	if err != nil {
		return nil, err
	}
	dict, isDict := v.(pdfDict)
	if !isDict || !lex.keyword("stream") {
		return v, nil
	}
	// The data starts after the end of the "stream" line.
	if lex.pos < len(buf) && buf[lex.pos] == '\r' {
		lex.pos++
	}
	if lex.pos < len(buf) && buf[lex.pos] == '\n' {
		lex.pos++
	}
	return pdfStream{dict: dict, offset: off + int64(lex.pos)}, nil
}

// inObjStm reads the index-th object of object stream stm, checking that it
// is object num. A decoded object stream is kept for the next lookup.
func (r *pdfReader) inObjStm(stm, index, num int64) any {
	o, ok := r.objStreams[stm]
	if !ok {
		e, found := r.lookup(stm)
		if !found || e.kind != 1 {
			return nil
		}
		v, err := r.objectAt(e.offset, stm)
		if err != nil {
			return nil
		}
		s, isStream := v.(pdfStream)
		if !isStream {
			return nil
		}
		o.first, _ = s.dict["First"].(int64)
		o.n, _ = s.dict["N"].(int64)
		if o.data, err = r.streamData(s); err != nil {
			return nil
		}
		r.objStreams[stm] = o
	}
	v, err := o.object(index, num)
	if err != nil {
		return nil
	}
	return v
}

// object parses one object out of a decoded object stream: a header of
// (number, offset) pairs, then the objects from /First.
func (o pdfObjStm) object(index, num int64) (any, error) {
	if o.first <= 0 || o.first > int64(len(o.data)) || index < 0 || index >= o.n {
		return nil, fmt.Errorf("%w: a bad object stream", errPDFMalformed)
	}
	lex := &pdfLexer{b: o.data[:o.first]}
	for i := int64(0); ; i++ {
		objNum, ok1 := lex.integer()
		off, ok2 := lex.integer()
		if !ok1 || !ok2 {
			return nil, fmt.Errorf("%w: a bad object stream header", errPDFMalformed)
		}
		if i < index {
			continue
		}
		if objNum != num || off < 0 || off >= int64(len(o.data))-o.first {
			return nil, fmt.Errorf("%w: a bad object stream entry", errPDFMalformed)
		}
		body := o.data[o.first+off:]
		return (&pdfLexer{b: body[:min(len(body), pdfWindowBytes)]}).value(0)
	}
}

// streamData decodes a stream, through /FlateDecode and a PNG predictor
// when it names them, bounded by pdfMaxStreamBytes and the file's budget.
func (r *pdfReader) streamData(stm pdfStream) ([]byte, error) {
	length, ok := r.resolve(stm.dict["Length"]).(int64)
	if !ok || length < 0 || stm.offset+length > r.size {
		return nil, fmt.Errorf("%w: a stream with a bad /Length", errPDFMalformed)
	}
	limit := min(int64(pdfMaxStreamBytes), r.budget)
	var src io.Reader = io.NewSectionReader(r.src, stm.offset, length)
	filters := r.resolve(stm.dict["Filter"])
	if f, ok := filters.(pdfName); ok {
		filters = pdfArray{f}
	}
	if fs, ok := filters.(pdfArray); ok {
		if len(fs) > 1 {
			return nil, fmt.Errorf("%w: chained filters", errPDFMalformed)
		}
		for _, f := range fs {
			if f != pdfName("FlateDecode") && f != pdfName("Fl") {
				return nil, fmt.Errorf("%w: filter %v", errPDFMalformed, f)
			}
			zr, err := zlib.NewReader(src)
			if err != nil {
				return nil, fmt.Errorf("%w: %v", errPDFMalformed, err)
			}
			src = zr
		}
	}
	data, overflow, err := readBounded(src, limit)
	r.budget -= int64(len(data))
	if overflow {
		r.budget--
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %v", errPDFMalformed, err)
	}
	if overflow {
		return nil, fmt.Errorf("%w: a stream decodes past %d bytes", errPDFTooLarge, limit)
	}
	parms, _ := r.resolve(stm.dict["DecodeParms"]).(pdfDict)
	if arr, ok := r.resolve(stm.dict["DecodeParms"]).(pdfArray); ok && len(arr) > 0 {
		parms, _ = r.resolve(arr[0]).(pdfDict)
	}
	return unpredict(data, parms)
}

// unpredict reverses a PNG predictor (/Predictor 10 to 15). Cross-reference
// and object streams use no other.
func unpredict(data []byte, parms pdfDict) ([]byte, error) {
	predictor, _ := parms["Predictor"].(int64)
	if predictor <= 1 {
		return data, nil
	}
	if predictor < 10 {
		return nil, fmt.Errorf("%w: predictor %d", errPDFMalformed, predictor)
	}
	columns := pdfIntOr(parms["Columns"], 1)
	colors := pdfIntOr(parms["Colors"], 1)
	bpc := pdfIntOr(parms["BitsPerComponent"], 8)
	if columns < 1 || colors < 1 || colors > 4 || bpc != 8 {
		return nil, fmt.Errorf("%w: unsupported predictor parameters", errPDFMalformed)
	}
	// A row is sized from the data it is in, never from /Columns alone.
	if columns*colors >= int64(len(data)) {
		return nil, fmt.Errorf("%w: a predictor row longer than its stream", errPDFMalformed)
	}
	bpp := int(colors)
	rowLen := int(columns * colors)
	prev := make([]byte, rowLen)
	out := make([]byte, 0, len(data)/(rowLen+1)*rowLen)
	for len(data) >= rowLen+1 {
		kind, row := data[0], data[1:rowLen+1]
		data = data[rowLen+1:]
		for i := range row {
			var left, upLeft byte
			if i >= bpp {
				left, upLeft = row[i-bpp], prev[i-bpp]
			}
			up := prev[i]
			switch kind {
			case 0:
			case 1:
				row[i] += left
			case 2:
				row[i] += up
			case 3:
				row[i] += byte((int(left) + int(up)) / 2)
			case 4:
				row[i] += paeth(left, up, upLeft)
			default:
				return nil, fmt.Errorf("%w: png filter %d", errPDFMalformed, kind)
			}
		}
		out = append(out, row...)
		prev = row
	}
	return out, nil
}

// paeth is the PNG Paeth predictor.
func paeth(a, b, c byte) byte {
	p := int(a) + int(b) - int(c)
	pa, pb, pc := abs(p-int(a)), abs(p-int(b)), abs(p-int(c))
	switch {
	case pa <= pb && pa <= pc:
		return a
	case pb <= pc:
		return b
	}
	return c
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// pdfIntOr is v as an integer, or def when it is not one.
func pdfIntOr(v any, def int64) int64 {
	if n, ok := v.(int64); ok {
		return n
	}
	return def
}

// pdfText decodes a PDF text string: UTF-16BE or UTF-8 behind a byte order
// mark, and PDFDocEncoding otherwise. Anything that is not a string is "".
func pdfText(v any) string {
	b, ok := v.([]byte)
	if !ok {
		return ""
	}
	var sb strings.Builder
	switch {
	case bytes.HasPrefix(b, []byte{0xFE, 0xFF}):
		b = b[2:]
		units := make([]uint16, 0, len(b)/2)
		for i := 0; i+1 < len(b); i += 2 {
			units = append(units, uint16(b[i])<<8|uint16(b[i+1]))
		}
		sb.WriteString(string(utf16.Decode(units)))
	case bytes.HasPrefix(b, []byte{0xEF, 0xBB, 0xBF}):
		sb.WriteString(strings.ToValidUTF8(string(b[3:]), ""))
	default:
		for _, c := range b {
			if c >= 0x80 && c <= 0xA0 {
				sb.WriteRune(pdfDocHigh[c-0x80])
			} else {
				sb.WriteRune(rune(c))
			}
		}
	}
	return sb.String()
}

// pdfDocHigh is PDFDocEncoding from 0x80 to 0xA0, where it parts from
// Latin-1. 0x9F is undefined.
var pdfDocHigh = [...]rune{
	'•', '†', '‡', '…', '—', '–', 'ƒ', '⁄', '‹', '›', '−', '‰', '„', '“', '”', '‘',
	'’', '‚', '™', 'ﬁ', 'ﬂ', 'Ł', 'Œ', 'Š', 'Ÿ', 'Ž', 'ı', 'ł', 'œ', 'š', 'ž', '�',
	'€',
}

// pdfLexer reads PDF values out of a window of bytes.
type pdfLexer struct {
	b   []byte
	pos int
}

func isPDFSpace(c byte) bool {
	return c == 0 || c == '\t' || c == '\n' || c == '\f' || c == '\r' || c == ' '
}

func isPDFDelim(c byte) bool {
	return strings.IndexByte("()<>[]{}/%", c) >= 0
}

// skipSpace skips whitespace and comments.
func (l *pdfLexer) skipSpace() {
	for l.pos < len(l.b) {
		c := l.b[l.pos]
		switch {
		case isPDFSpace(c):
			l.pos++
		case c == '%':
			for l.pos < len(l.b) && l.b[l.pos] != '\n' && l.b[l.pos] != '\r' {
				l.pos++
			}
		default:
			return
		}
	}
}

// word reads a run of regular characters.
func (l *pdfLexer) word() string {
	l.skipSpace()
	start := l.pos
	for l.pos < len(l.b) && !isPDFSpace(l.b[l.pos]) && !isPDFDelim(l.b[l.pos]) {
		l.pos++
	}
	return string(l.b[start:l.pos])
}

// keyword reads kw, or reads nothing and reports false.
func (l *pdfLexer) keyword(kw string) bool {
	save := l.pos
	if l.word() == kw {
		return true
	}
	l.pos = save
	return false
}

// integer reads a non-negative integer, or reads nothing and reports false.
func (l *pdfLexer) integer() (int64, bool) {
	save := l.pos
	n, err := strconv.ParseInt(l.word(), 10, 64)
	if err != nil {
		l.pos = save
		return 0, false
	}
	return n, true
}

// value reads one value; depth bounds nested arrays and dictionaries.
func (l *pdfLexer) value(depth int) (any, error) {
	if depth > pdfMaxNesting {
		return nil, fmt.Errorf("%w: values nest past %d", errPDFTooLarge, pdfMaxNesting)
	}
	l.skipSpace()
	if l.pos >= len(l.b) {
		return nil, fmt.Errorf("%w: a value runs off its window", errPDFMalformed)
	}
	switch c := l.b[l.pos]; {
	case c == '/':
		l.pos++
		return pdfName(decodeName(l.word())), nil
	case c == '(':
		return l.literal()
	case c == '<' && l.pos+1 < len(l.b) && l.b[l.pos+1] == '<':
		l.pos += 2
		return l.dict(depth)
	case c == '<':
		return l.hex()
	case c == '[':
		l.pos++
		return l.array(depth)
	case c == '+' || c == '-' || c == '.' || (c >= '0' && c <= '9'):
		return l.number()
	}
	switch w := l.word(); w {
	case "true":
		return true, nil
	case "false":
		return false, nil
	case "null":
		return nil, nil
	default:
		return nil, fmt.Errorf("%w: unexpected %q", errPDFMalformed, w)
	}
}

// number reads a number, or an "n g R" reference.
func (l *pdfLexer) number() (any, error) {
	w := l.word()
	n, err := strconv.ParseInt(w, 10, 64)
	if err != nil {
		f, ferr := strconv.ParseFloat(w, 64)
		if ferr != nil {
			return nil, fmt.Errorf("%w: bad number %q", errPDFMalformed, w)
		}
		return f, nil
	}
	save := l.pos
	if gen, ok := l.integer(); ok && n >= 0 && l.keyword("R") {
		return pdfRef{num: n, gen: gen}, nil
	}
	l.pos = save
	return n, nil
}

// dict reads a dictionary after its "<<".
func (l *pdfLexer) dict(depth int) (any, error) {
	d := pdfDict{}
	for {
		l.skipSpace()
		if l.pos+1 < len(l.b) && l.b[l.pos] == '>' && l.b[l.pos+1] == '>' {
			l.pos += 2
			return d, nil
		}
		key, err := l.value(depth + 1)
		if err != nil {
			return nil, err
		}
		name, ok := key.(pdfName)
		if !ok {
			return nil, fmt.Errorf("%w: a dictionary key is not a name", errPDFMalformed)
		}
		v, err := l.value(depth + 1)
		if err != nil {
			return nil, err
		}
		d[name] = v
	}
}

// array reads an array after its "[".
func (l *pdfLexer) array(depth int) (any, error) {
	a := pdfArray{}
	for {
		l.skipSpace()
		if l.pos < len(l.b) && l.b[l.pos] == ']' {
			l.pos++
			return a, nil
		}
		v, err := l.value(depth + 1)
		if err != nil {
			return nil, err
		}
		a = append(a, v)
	}
}

// literal reads a (string), with its escapes and balanced parentheses.
func (l *pdfLexer) literal() (any, error) {
	l.pos++
	var out []byte
	nest := 1
	for l.pos < len(l.b) {
		c := l.b[l.pos]
		l.pos++
		switch c {
		case '(':
			nest++
		case ')':
			nest--
			if nest == 0 {
				return out, nil
			}
		case '\\':
			if l.pos >= len(l.b) {
				return nil, fmt.Errorf("%w: a string runs off its window", errPDFMalformed)
			}
			e := l.b[l.pos]
			l.pos++
			switch e {
			case 'n':
				c = '\n'
			case 'r':
				c = '\r'
			case 't':
				c = '\t'
			case 'b':
				c = '\b'
			case 'f':
				c = '\f'
			case '\r':
				if l.pos < len(l.b) && l.b[l.pos] == '\n' {
					l.pos++
				}
				continue
			case '\n':
				continue
			default:
				if e >= '0' && e <= '7' {
					v := int(e - '0')
					for i := 0; i < 2 && l.pos < len(l.b) && l.b[l.pos] >= '0' && l.b[l.pos] <= '7'; i++ {
						v = v*8 + int(l.b[l.pos]-'0')
						l.pos++
					}
					c = byte(v)
				} else {
					c = e
				}
			}
		}
		out = append(out, c)
	}
	return nil, fmt.Errorf("%w: a string runs off its window", errPDFMalformed)
}

// hex reads a <hex string>.
func (l *pdfLexer) hex() (any, error) {
	l.pos++
	var out []byte
	half, odd := byte(0), false
	for l.pos < len(l.b) {
		c := l.b[l.pos]
		l.pos++
		var v byte
		switch {
		case c == '>':
			if odd {
				out = append(out, half<<4)
			}
			return out, nil
		case isPDFSpace(c):
			continue
		case c >= '0' && c <= '9':
			v = c - '0'
		case c >= 'a' && c <= 'f':
			v = c - 'a' + 10
		case c >= 'A' && c <= 'F':
			v = c - 'A' + 10
		default:
			return nil, fmt.Errorf("%w: a bad hex string", errPDFMalformed)
		}
		if odd {
			out = append(out, half<<4|v)
		} else {
			half = v
		}
		odd = !odd
	}
	return nil, fmt.Errorf("%w: a hex string runs off its window", errPDFMalformed)
}

// decodeName decodes a name's #xx escapes.
func decodeName(s string) string {
	if !strings.Contains(s, "#") {
		return s
	}
	var out []byte
	for i := 0; i < len(s); i++ {
		if s[i] == '#' && i+2 < len(s) {
			if v, err := strconv.ParseUint(s[i+1:i+3], 16, 8); err == nil {
				out = append(out, byte(v))
				i += 2
				continue
			}
		}
		out = append(out, s[i])
	}
	return string(out)
}
