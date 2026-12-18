package fb2util

import (
	"bufio"
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/officezip"
	"golang.org/x/net/html/charset"
	"golang.org/x/text/encoding/unicode"
)

// xmlStream holds an open FB2 XML token stream and its underlying closer.
type xmlStream struct {
	dec      *boundedXMLDecoder
	zipEntry string
	closer   io.Closer
}

func (s *xmlStream) Close() error {
	if s.closer != nil {
		return s.closer.Close()
	}
	return nil
}

// openXMLStream opens src (plain .fb2 or zipped .fb2.zip/.fbz), transcodes
// non-UTF-8 encodings declared in the XML header or BOM, splits huge text and
// CDATA nodes so encoding/xml never buffers them whole, and bounds element
// count, nesting depth, and total bytes.
func openXMLStream(src io.ReaderAt, size int64, knownZipEntry string, maxDocBytes int64) (*xmlStream, error) {
	if src == nil || size <= 0 {
		return nil, fmt.Errorf("%w: the file is empty", ErrMalformed)
	}
	var (
		raw      io.Reader
		closer   io.Closer
		zipEntry string
	)
	if isZipMagic(src, size) {
		pkg, err := officezip.Open(src, size, zipLimits)
		if err != nil {
			return nil, err
		}
		entry := knownZipEntry
		if entry == "" {
			entry, err = findFB2Entry(pkg)
			if err != nil {
				return nil, err
			}
		}
		rc, err := pkg.PartLimited(entry, maxDocBytes)
		if err != nil {
			return nil, err
		}
		raw, closer, zipEntry = rc, rc, entry
	} else {
		if size > maxDocBytes {
			return nil, fmt.Errorf("%w: the FB2 document is larger than %d bytes", ErrTooLarge, maxDocBytes)
		}
		raw = io.NewSectionReader(src, 0, size)
	}

	utf8Reader, err := decodeXMLCharset(raw)
	if err != nil {
		if closer != nil {
			_ = closer.Close()
		}
		return nil, err
	}

	capped := &capReader{r: utf8Reader, limit: maxDocBytes}
	splitter := newXMLTextSplitter(capped)
	dec := xml.NewDecoder(splitter)
	dec.Strict = true
	dec.Entity = xml.HTMLEntity
	// Encoding was already transcoded to UTF-8 before xmlTextSplitter so the
	// splitter operates on UTF-8 bytes; accept any XML declaration label here
	// without double-decoding.
	dec.CharsetReader = func(_ string, input io.Reader) (io.Reader, error) {
		return input, nil
	}
	return &xmlStream{
		dec: &boundedXMLDecoder{
			dec:         dec,
			maxElements: MaxElements,
			maxDepth:    MaxDepth,
		},
		zipEntry: zipEntry,
		closer:   closer,
	}, nil
}

// decodeXMLCharset inspects the BOM and the XML declaration's encoding="..."
// attribute in the opening bytes of r and wraps r in a streaming UTF-8
// transcoding reader when needed (windows-1251, koi8-r, iso-8859-1, utf-16,
// etc.).
func decodeXMLCharset(r io.Reader) (io.Reader, error) {
	br := bufio.NewReaderSize(r, 4096)
	peek, err := br.Peek(512)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, bufio.ErrBufferFull) {
		return nil, wrapReadError(err)
	}
	if len(peek) >= 2 {
		if peek[0] == 0xFF && peek[1] == 0xFE {
			return unicode.UTF16(unicode.LittleEndian, unicode.UseBOM).NewDecoder().Reader(br), nil
		}
		if peek[0] == 0xFE && peek[1] == 0xFF {
			return unicode.UTF16(unicode.BigEndian, unicode.UseBOM).NewDecoder().Reader(br), nil
		}
	}
	if len(peek) >= 3 && peek[0] == 0xEF && peek[1] == 0xBB && peek[2] == 0xBF {
		_, _ = br.Discard(3)
		peek = peek[3:]
	}
	label := parseXMLDeclEncoding(peek)
	if label == "" || strings.EqualFold(label, "utf-8") || strings.EqualFold(label, "utf8") {
		return br, nil
	}
	decoded, err := charset.NewReaderLabel(label, br)
	if err != nil {
		return nil, fmt.Errorf("%w: unsupported XML encoding %q: %v", ErrMalformed, label, err)
	}
	return decoded, nil
}

// parseXMLDeclEncoding extracts the encoding attribute value from an ASCII
// <?xml ... encoding="..."?> declaration at the start of head, or "" if none.
func parseXMLDeclEncoding(head []byte) string {
	trimmed := bytes.TrimLeft(head, " \t\r\n")
	if !bytes.HasPrefix(trimmed, []byte("<?xml")) {
		return ""
	}
	// Must be followed by ASCII whitespace after "<?xml".
	if len(trimmed) <= 5 || (trimmed[5] != ' ' && trimmed[5] != '\t' && trimmed[5] != '\r' && trimmed[5] != '\n') {
		return ""
	}
	end := bytes.Index(trimmed[5:], []byte("?>"))
	if end < 0 {
		return ""
	}
	decl := string(trimmed[5 : 5+end])
	lower := strings.ToLower(decl)
	pos := 0
	for {
		idx := strings.Index(lower[pos:], "encoding")
		if idx < 0 {
			return ""
		}
		abs := pos + idx
		// Must start at whitespace boundary.
		if abs > 0 && !isASCIIWhitespace(decl[abs-1]) {
			pos = abs + len("encoding")
			continue
		}
		rest := decl[abs+len("encoding"):]
		rest = strings.TrimLeft(rest, " \t\r\n")
		if !strings.HasPrefix(rest, "=") {
			pos = abs + len("encoding")
			continue
		}
		rest = strings.TrimLeft(rest[1:], " \t\r\n")
		if len(rest) < 2 || (rest[0] != '"' && rest[0] != '\'') {
			return ""
		}
		q := rest[0]
		closeIdx := strings.IndexByte(rest[1:], q)
		if closeIdx < 0 {
			return ""
		}
		return strings.TrimSpace(rest[1 : 1+closeIdx])
	}
}

func isASCIIWhitespace(b byte) bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n'
}

// capReader enforces a maximum byte count on a stream, failing with
// [ErrTooLarge] if the source holds even one byte past limit.
type capReader struct {
	r     io.Reader
	limit int64
	read  int64
}

func (c *capReader) Read(p []byte) (int, error) {
	if c.read >= c.limit {
		var probe [1]byte
		n, err := c.r.Read(probe[:])
		if n > 0 {
			return 0, fmt.Errorf("%w: XML stream exceeds %d bytes", ErrTooLarge, c.limit)
		}
		return 0, err
	}
	if int64(len(p)) > c.limit-c.read {
		p = p[:c.limit-c.read]
	}
	n, err := c.r.Read(p)
	c.read += int64(n)
	return n, err
}

// splitterState tracks whether xmlTextSplitter is in character data, a tag, a
// comment, or a CDATA section.
type splitterState uint8

const (
	stateText splitterState = iota
	stateTag
	stateComment
	stateCDATA
)

const (
	commentSplit = "<!---->"
	cdataSplit   = "]]><![CDATA["
)

// xmlTextSplitter breaks long XML text and CDATA runs into chunks of at most
// splitTextAt bytes by inserting empty comments (<!---->) in text or
// closing/reopening CDATA sections, and refuses any single tag or comment past
// maxTagBytes with [ErrTooLarge]. This guarantees encoding/xml never buffers a
// multi-megabyte <binary> or <p> node in memory.
type xmlTextSplitter struct {
	r            io.Reader
	buf          [32 << 10]byte
	off          int
	end          int
	eof          bool
	err          error
	state        splitterState
	run          int
	entity       int
	tagBytes     int
	quote        byte
	dashCount    int
	bracketCount int
	pending      []byte
}

func newXMLTextSplitter(r io.Reader) *xmlTextSplitter {
	return &xmlTextSplitter{r: r, entity: -1}
}

func (s *xmlTextSplitter) fill(minBytes int) error {
	for s.end-s.off < minBytes && !s.eof && s.err == nil {
		if s.off > 0 {
			n := copy(s.buf[:], s.buf[s.off:s.end])
			s.off, s.end = 0, n
		}
		n, err := s.r.Read(s.buf[s.end:])
		s.end += n
		if err != nil {
			if errors.Is(err, io.EOF) {
				s.eof = true
			} else {
				s.err = err
			}
		}
	}
	if s.end > s.off {
		return nil
	}
	if s.err != nil {
		return s.err
	}
	return io.EOF
}

func (s *xmlTextSplitter) Read(p []byte) (int, error) {
	n := 0
	for n < len(p) {
		if len(s.pending) > 0 {
			c := copy(p[n:], s.pending)
			s.pending = s.pending[c:]
			n += c
			continue
		}
		if s.off >= s.end {
			if err := s.fill(1); err != nil {
				if n > 0 {
					return n, nil
				}
				return 0, err
			}
		}

		switch s.state {
		case stateText:
			// Fast path: bulk-copy safe ASCII/UTF-8 text bytes when not near
			// a split boundary and not inside an entity.
			if s.entity < 0 && s.run < splitTextAt {
				avail := s.buf[s.off:s.end]
				maxCopy := min(len(p)-n, splitTextAt-s.run, len(avail))
				chunk := avail[:maxCopy]
				idx := bytes.IndexAny(chunk, "<&")
				if idx > 0 {
					copy(p[n:], chunk[:idx])
					n += idx
					s.off += idx
					s.run += idx
					continue
				}
				if idx < 0 && maxCopy > 0 {
					copy(p[n:], chunk)
					n += maxCopy
					s.off += maxCopy
					s.run += maxCopy
					continue
				}
			}
			b := s.buf[s.off]
			if b == '<' {
				_ = s.fill(9)
				avail := s.buf[s.off:s.end]
				switch {
				case bytes.HasPrefix(avail, []byte("<!--")):
					s.off += 4
					s.pending = append(s.pending[:0], "<!--"...)
					s.state = stateComment
					s.tagBytes = 4
					s.dashCount = 0
					s.run = 0
					s.entity = -1
				case bytes.HasPrefix(avail, []byte("<![CDATA[")):
					s.off += 9
					s.pending = append(s.pending[:0], "<![CDATA["...)
					s.state = stateCDATA
					s.run = 0
					s.bracketCount = 0
					s.entity = -1
				default:
					s.off++
					p[n] = '<'
					n++
					s.state = stateTag
					s.quote = 0
					s.tagBytes = 1
					s.run = 0
					s.entity = -1
				}
				continue
			}
			if s.run >= splitTextAt && s.entity < 0 && (utf8.RuneStart(b) || s.run >= splitTextAt+4) {
				s.off++
				s.run = 1
				s.updateEntity(b)
				s.pending = append(append(s.pending[:0], commentSplit...), b)
				continue
			}
			s.off++
			s.run++
			s.updateEntity(b)
			p[n] = b
			n++

		case stateTag:
			b := s.buf[s.off]
			s.off++
			s.tagBytes++
			if s.tagBytes > maxTagBytes {
				return n, fmt.Errorf("%w: XML tag exceeds %d bytes", ErrTooLarge, maxTagBytes)
			}
			switch {
			case s.quote != 0:
				if b == s.quote {
					s.quote = 0
				}
			case b == '"' || b == '\'':
				s.quote = b
			case b == '>':
				s.state = stateText
				s.run = 0
				s.entity = -1
			}
			p[n] = b
			n++

		case stateComment:
			b := s.buf[s.off]
			s.off++
			s.tagBytes++
			if s.tagBytes > maxTagBytes {
				return n, fmt.Errorf("%w: XML comment exceeds %d bytes", ErrTooLarge, maxTagBytes)
			}
			switch {
			case b == '-':
				s.dashCount++
			case b == '>' && s.dashCount >= 2:
				s.state = stateText
				s.run = 0
				s.entity = -1
				s.dashCount = 0
			default:
				s.dashCount = 0
			}
			p[n] = b
			n++

		case stateCDATA:
			b := s.buf[s.off]
			switch {
			case b == ']':
				s.off++
				s.bracketCount++
				s.run++
				p[n] = b
				n++
			case b == '>' && s.bracketCount >= 2:
				s.off++
				s.bracketCount = 0
				s.state = stateText
				s.run = 0
				s.entity = -1
				p[n] = b
				n++
			default:
				if s.run >= splitTextAt && s.bracketCount == 0 && (utf8.RuneStart(b) || s.run >= splitTextAt+4) {
					s.off++
					s.run = 1
					s.pending = append(append(s.pending[:0], cdataSplit...), b)
					continue
				}
				s.off++
				s.bracketCount = 0
				s.run++
				p[n] = b
				n++
			}
		}
	}
	return n, nil
}

func (s *xmlTextSplitter) updateEntity(b byte) {
	switch {
	case b == '&':
		s.entity = 0
	case s.entity < 0:
	case b == ';' || s.entity >= 32 || !isEntityByte(b):
		s.entity = -1
	default:
		s.entity++
	}
}

func isEntityByte(b byte) bool {
	return b == '#' || (b|0x20 >= 'a' && b|0x20 <= 'z') || (b >= '0' && b <= '9')
}

// boundedXMLDecoder wraps an xml.Decoder and enforces MaxElements and MaxDepth.
type boundedXMLDecoder struct {
	dec         *xml.Decoder
	maxElements int
	maxDepth    int
	elements    int
	depth       int
	err         error
}

func (d *boundedXMLDecoder) Token() (xml.Token, error) {
	if d.err != nil {
		return nil, d.err
	}
	tok, err := d.dec.Token()
	if err != nil {
		if errors.Is(err, io.EOF) {
			return nil, io.EOF
		}
		d.err = wrapReadError(err)
		return nil, d.err
	}
	switch tok.(type) {
	case xml.StartElement:
		d.depth++
		d.elements++
		if d.depth > d.maxDepth {
			d.err = fmt.Errorf("%w: XML nests deeper than %d elements", ErrTooLarge, d.maxDepth)
			return nil, d.err
		}
		if d.elements > d.maxElements {
			d.err = fmt.Errorf("%w: XML holds more than %d elements", ErrTooLarge, d.maxElements)
			return nil, d.err
		}
	case xml.EndElement:
		d.depth--
	}
	return tok, nil
}

// skipElement advances past the end of the currently open element without
// buffering its character data.
func (d *boundedXMLDecoder) skipElement() error {
	nested := 1
	for nested > 0 {
		tok, err := d.Token()
		if err != nil {
			if errors.Is(err, io.EOF) {
				return fmt.Errorf("%w: unexpected end of FB2 XML", ErrMalformed)
			}
			return err
		}
		switch tok.(type) {
		case xml.StartElement:
			nested++
		case xml.EndElement:
			nested--
		}
	}
	return nil
}

func wrapReadError(err error) error {
	if errors.Is(err, ErrTooLarge) || errors.Is(err, ErrMalformed) {
		return err
	}
	return fmt.Errorf("%w: %v", ErrMalformed, err)
}

func attr(el xml.StartElement, local string) string {
	for _, a := range el.Attr {
		if a.Name.Local == local {
			return a.Value
		}
	}
	return ""
}
