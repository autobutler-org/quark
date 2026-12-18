package txtbookutil

import (
	"bytes"
	"encoding/binary"
	"io"
	"unicode/utf16"
	"unicode/utf8"

	"golang.org/x/text/encoding/charmap"
)

// detectEncoding inspects up to the first 64 KiB of src to determine the
// file's encoding and the byte offset after any BOM.
func detectEncoding(src io.ReaderAt, size int64) (enc Encoding, dataStart int64, hasBOM bool, err error) {
	sampleLen := min(size, int64(readBufSize))
	if sampleLen == 0 {
		return EncodingUTF8, 0, false, nil
	}
	buf := make([]byte, sampleLen)
	n, err := readFullAt(src, buf, 0)
	if err != nil {
		return "", 0, false, err
	}
	buf = buf[:n]

	switch {
	case len(buf) >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF:
		return EncodingUTF8, 3, true, nil
	case len(buf) >= 2 && buf[0] == 0xFF && buf[1] == 0xFE:
		return EncodingUTF16LE, 2, true, nil
	case len(buf) >= 2 && buf[0] == 0xFE && buf[1] == 0xFF:
		return EncodingUTF16BE, 2, true, nil
	}

	// Trim up to 3 trailing bytes if the sample cut through a multi-byte UTF-8
	// sequence before the end of the file.
	check := buf
	if int64(len(buf)) < size {
		check = trimIncompleteUTF8Tail(buf)
	}
	if utf8.Valid(check) {
		return EncodingUTF8, 0, false, nil
	}
	return EncodingWindows1252, 0, false, nil
}

// trimIncompleteUTF8Tail drops up to 3 trailing bytes when they form the start
// of an incomplete multi-byte UTF-8 rune split by a buffer boundary.
func trimIncompleteUTF8Tail(b []byte) []byte {
	n := len(b)
	for back := 1; back <= 3 && back <= n; back++ {
		c := b[n-back]
		if utf8.RuneStart(c) {
			if c < utf8.RuneSelf {
				return b
			}
			var expected int
			switch {
			case c&0xE0 == 0xC0:
				expected = 2
			case c&0xF0 == 0xE0:
				expected = 3
			case c&0xF8 == 0xF0:
				expected = 4
			default:
				// Invalid lead byte; leave untouched so utf8.Valid reports it.
				return b
			}
			if back < expected {
				return b[:n-back]
			}
			return b
		}
	}
	return b
}

// readFullAt reads up to len(buf) bytes at off, tolerating short reads before EOF.
func readFullAt(src io.ReaderAt, buf []byte, off int64) (int, error) {
	total := 0
	for total < len(buf) {
		n, err := src.ReadAt(buf[total:], off+int64(total))
		total += n
		if err == io.EOF {
			return total, nil
		}
		if err != nil {
			return total, err
		}
		if n == 0 {
			return total, io.ErrUnexpectedEOF
		}
	}
	return total, nil
}

type eventKind uint8

const (
	eventText eventKind = iota
	eventNewline
	eventEOF
)

type streamEvent struct {
	kind     eventKind
	startOff int64
	endOff   int64
	// text is valid only until the next call to streamDecoder.next().
	text []byte
}

// streamDecoder streams decoded UTF-8 text slices and line breaks from an
// io.ReaderAt range [start, end) using fixed-size buffers while preserving
// exact raw source byte offsets for every event.
type streamDecoder struct {
	src               io.ReaderAt
	start             int64
	end               int64
	enc               Encoding
	allowFall         bool
	switchedToWin1252 bool

	// rawOff is the source offset of raw[0].
	rawOff   int64
	raw      []byte
	rawLen   int
	rawPos   int
	nextRead int64

	// decoded is a reusable buffer for Windows-1252 and UTF-16 decoding.
	decoded []byte
	// pendingCR remembers a trailing '\r' at the end of a raw chunk so a
	// '\r\n' split across two reads emits one newline.
	pendingCR bool
	// pendingEOF reports that the underlying range has been completely read.
	eof bool
}

func newStreamDecoder(src io.ReaderAt, start, end int64, enc Encoding, allowWin1252Fallback bool) *streamDecoder {
	return &streamDecoder{
		src:       src,
		start:     start,
		end:       end,
		enc:       enc,
		allowFall: allowWin1252Fallback,
		raw:       make([]byte, readBufSize),
		nextRead:  start,
	}
}

// refill loads the next chunk from src into d.raw, carrying over up to 3 bytes
// of an incomplete multi-byte rune or UTF-16 surrogate pair.
func (d *streamDecoder) refill() error {
	carry := d.rawLen - d.rawPos
	if carry > 0 {
		copy(d.raw, d.raw[d.rawPos:d.rawLen])
	}
	d.rawOff = d.nextRead - int64(carry)
	d.rawPos = 0
	d.rawLen = carry

	remaining := d.end - d.nextRead
	if remaining <= 0 {
		d.eof = true
		return nil
	}
	want := min(int64(len(d.raw)-carry), remaining)
	if d.enc == EncodingUTF16LE || d.enc == EncodingUTF16BE {
		// Always keep UTF-16 reads aligned to 2-byte code units when possible.
		if (int64(carry)+want)&1 == 1 && remaining > want {
			want--
		}
	}
	n, err := readFullAt(d.src, d.raw[carry:carry+int(want)], d.nextRead)
	d.rawLen = carry + n
	d.nextRead += int64(n)
	if d.nextRead >= d.end || n == 0 {
		d.eof = true
	}
	return err
}

// next returns the next text slice, newline, or EOF event.
func (d *streamDecoder) next() (streamEvent, error) {
	if d.enc == EncodingUTF16LE || d.enc == EncodingUTF16BE {
		return d.nextUTF16()
	}
	return d.nextByteOriented()
}

// nextByteOriented handles UTF-8 and Windows-1252 in fast chunked scans.
func (d *streamDecoder) nextByteOriented() (streamEvent, error) {
	for {
		if d.rawPos >= d.rawLen {
			if d.eof {
				if d.pendingCR {
					d.pendingCR = false
					return streamEvent{kind: eventNewline, startOff: d.end - 1, endOff: d.end}, nil
				}
				return streamEvent{kind: eventEOF, startOff: d.end, endOff: d.end}, nil
			}
			if err := d.refill(); err != nil {
				return streamEvent{}, err
			}
			if d.rawLen == 0 {
				if d.pendingCR {
					d.pendingCR = false
					return streamEvent{kind: eventNewline, startOff: d.end - 1, endOff: d.end}, nil
				}
				return streamEvent{kind: eventEOF, startOff: d.end, endOff: d.end}, nil
			}
		}

		// Complete a CR that sat on the previous buffer boundary.
		if d.pendingCR {
			d.pendingCR = false
			crOff := d.rawOff + int64(d.rawPos) - 1
			if d.raw[d.rawPos] == '\n' {
				d.rawPos++
				return streamEvent{kind: eventNewline, startOff: crOff, endOff: crOff + 2}, nil
			}
			return streamEvent{kind: eventNewline, startOff: crOff, endOff: crOff + 1}, nil
		}

		// Handle a line break right at rawPos.
		b := d.raw[d.rawPos]
		if b == '\n' {
			off := d.rawOff + int64(d.rawPos)
			d.rawPos++
			return streamEvent{kind: eventNewline, startOff: off, endOff: off + 1}, nil
		}
		if b == '\r' {
			off := d.rawOff + int64(d.rawPos)
			d.rawPos++
			if d.rawPos < d.rawLen {
				if d.raw[d.rawPos] == '\n' {
					d.rawPos++
					return streamEvent{kind: eventNewline, startOff: off, endOff: off + 2}, nil
				}
				return streamEvent{kind: eventNewline, startOff: off, endOff: off + 1}, nil
			}
			if d.eof {
				return streamEvent{kind: eventNewline, startOff: off, endOff: off + 1}, nil
			}
			d.pendingCR = true
			continue
		}

		// Scan forward to the next \n or \r (SIMD-accelerated in bytes.IndexByte).
		avail := d.raw[d.rawPos:d.rawLen]
		stop := len(avail)
		if i := bytes.IndexByte(avail, '\n'); i >= 0 && i < stop {
			stop = i
		}
		if i := bytes.IndexByte(avail[:stop], '\r'); i >= 0 {
			stop = i
		}

		// If we stopped at the end of raw (not at a newline) and more bytes
		// remain in the file, leave an incomplete trailing UTF-8 rune for the
		// next refill.
		if d.enc == EncodingUTF8 && d.rawPos+stop == d.rawLen && !d.eof {
			trimmed := trimIncompleteUTF8Tail(avail[:stop])
			if len(trimmed) == 0 {
				if err := d.refill(); err != nil {
					return streamEvent{}, err
				}
				continue
			}
			stop = len(trimmed)
		}

		chunk := avail[:stop]
		startOff := d.rawOff + int64(d.rawPos)
		d.rawPos += stop
		endOff := startOff + int64(stop)

		if d.enc == EncodingUTF8 {
			if !utf8.Valid(chunk) {
				if d.allowFall {
					d.enc = EncodingWindows1252
					d.switchedToWin1252 = true
					return streamEvent{kind: eventText, startOff: startOff, endOff: endOff, text: d.decodeWin1252(chunk)}, nil
				}
				return streamEvent{kind: eventText, startOff: startOff, endOff: endOff, text: d.sanitizeUTF8(chunk)}, nil
			}
			return streamEvent{kind: eventText, startOff: startOff, endOff: endOff, text: chunk}, nil
		}

		return streamEvent{kind: eventText, startOff: startOff, endOff: endOff, text: d.decodeWin1252(chunk)}, nil
	}
}

func (d *streamDecoder) decodeWin1252(chunk []byte) []byte {
	// Fast path: pure ASCII needs no conversion.
	ascii := true
	for _, b := range chunk {
		if b >= utf8.RuneSelf {
			ascii = false
			break
		}
	}
	if ascii {
		return chunk
	}
	d.decoded = d.decoded[:0]
	for _, b := range chunk {
		if b < utf8.RuneSelf {
			d.decoded = append(d.decoded, b)
			continue
		}
		r := charmap.Windows1252.DecodeByte(b)
		if r == 0 {
			r = utf8.RuneError
		}
		d.decoded = utf8.AppendRune(d.decoded, r)
	}
	return d.decoded
}

func (d *streamDecoder) sanitizeUTF8(chunk []byte) []byte {
	d.decoded = d.decoded[:0]
	for len(chunk) > 0 {
		r, size := utf8.DecodeRune(chunk)
		d.decoded = utf8.AppendRune(d.decoded, r)
		chunk = chunk[size:]
	}
	return d.decoded
}

// nextUTF16 decodes UTF-16 LE or BE code units into UTF-8 slices while keeping
// exact raw source byte offsets.
func (d *streamDecoder) nextUTF16() (streamEvent, error) {
	le := d.enc == EncodingUTF16LE
	readU16 := func(b []byte) uint16 {
		if le {
			return binary.LittleEndian.Uint16(b)
		}
		return binary.BigEndian.Uint16(b)
	}

	for {
		if d.rawLen-d.rawPos < 2 {
			if d.eof {
				if d.pendingCR {
					d.pendingCR = false
					return streamEvent{kind: eventNewline, startOff: d.end - 2, endOff: d.end}, nil
				}
				// Trailing odd byte at EOF: emit replacement rune.
				if d.rawLen-d.rawPos == 1 {
					off := d.rawOff + int64(d.rawPos)
					d.rawPos++
					d.decoded = utf8.AppendRune(d.decoded[:0], utf8.RuneError)
					return streamEvent{kind: eventText, startOff: off, endOff: off + 1, text: d.decoded}, nil
				}
				return streamEvent{kind: eventEOF, startOff: d.end, endOff: d.end}, nil
			}
			if err := d.refill(); err != nil {
				return streamEvent{}, err
			}
			continue
		}

		if d.pendingCR {
			d.pendingCR = false
			crOff := d.rawOff + int64(d.rawPos) - 2
			if readU16(d.raw[d.rawPos:d.rawPos+2]) == '\n' {
				d.rawPos += 2
				return streamEvent{kind: eventNewline, startOff: crOff, endOff: crOff + 4}, nil
			}
			return streamEvent{kind: eventNewline, startOff: crOff, endOff: crOff + 2}, nil
		}

		u := readU16(d.raw[d.rawPos : d.rawPos+2])
		if u == '\n' {
			off := d.rawOff + int64(d.rawPos)
			d.rawPos += 2
			return streamEvent{kind: eventNewline, startOff: off, endOff: off + 2}, nil
		}
		if u == '\r' {
			off := d.rawOff + int64(d.rawPos)
			d.rawPos += 2
			if d.rawLen-d.rawPos >= 2 {
				if readU16(d.raw[d.rawPos:d.rawPos+2]) == '\n' {
					d.rawPos += 2
					return streamEvent{kind: eventNewline, startOff: off, endOff: off + 4}, nil
				}
				return streamEvent{kind: eventNewline, startOff: off, endOff: off + 2}, nil
			}
			if d.eof {
				return streamEvent{kind: eventNewline, startOff: off, endOff: off + 2}, nil
			}
			d.pendingCR = true
			continue
		}

		startOff := d.rawOff + int64(d.rawPos)
		d.decoded = d.decoded[:0]
		for d.rawLen-d.rawPos >= 2 {
			u := readU16(d.raw[d.rawPos : d.rawPos+2])
			if u == '\n' || u == '\r' {
				break
			}
			if utf16.IsSurrogate(rune(u)) {
				// High surrogate followed by low surrogate?
				if u >= 0xD800 && u <= 0xDBFF {
					if d.rawLen-d.rawPos < 4 {
						if !d.eof && len(d.decoded) > 0 {
							// Wait for the low surrogate in the next refill.
							break
						}
						if !d.eof {
							if err := d.refill(); err != nil {
								return streamEvent{}, err
							}
							continue
						}
						d.rawPos += 2
						d.decoded = utf8.AppendRune(d.decoded, utf8.RuneError)
						continue
					}
					u2 := readU16(d.raw[d.rawPos+2 : d.rawPos+4])
					if u2 >= 0xDC00 && u2 <= 0xDFFF {
						d.rawPos += 4
						d.decoded = utf8.AppendRune(d.decoded, utf16.DecodeRune(rune(u), rune(u2)))
						continue
					}
				}
				d.rawPos += 2
				d.decoded = utf8.AppendRune(d.decoded, utf8.RuneError)
				continue
			}
			d.rawPos += 2
			d.decoded = utf8.AppendRune(d.decoded, rune(u))
		}
		endOff := d.rawOff + int64(d.rawPos)
		if len(d.decoded) > 0 {
			return streamEvent{kind: eventText, startOff: startOff, endOff: endOff, text: d.decoded}, nil
		}
	}
}

// cutOffset chooses a safe raw byte offset <= target within [chunkStart, chunkEnd]
// that does not split a UTF-8 rune, a UTF-16 code unit / surrogate pair, or a
// word when whitespace is within maxWordBacktrack bytes.
func (d *streamDecoder) cutOffset(target, chunkStart, chunkEnd int64) int64 {
	if target > chunkEnd {
		target = chunkEnd
	}
	if target < chunkStart {
		target = chunkStart
	}
	rel := int(target - d.rawOff)
	minRel := int(chunkStart - d.rawOff)
	if rel < minRel {
		rel = minRel
	}
	if rel > d.rawLen {
		rel = d.rawLen
	}

	switch d.enc {
	case EncodingUTF8:
		// Step back out of any multi-byte continuation byte.
		for rel > minRel && rel < d.rawLen && !utf8.RuneStart(d.raw[rel]) {
			rel--
		}
		// Prefer breaking after an ASCII space/tab within maxWordBacktrack.
		floor := max(minRel, rel-maxWordBacktrack)
		for i := rel - 1; i >= floor; i-- {
			if d.raw[i] == ' ' || d.raw[i] == '\t' {
				return d.rawOff + int64(i+1)
			}
		}
		return d.rawOff + int64(rel)

	case EncodingWindows1252:
		floor := max(minRel, rel-maxWordBacktrack)
		for i := rel - 1; i >= floor; i-- {
			if d.raw[i] == ' ' || d.raw[i] == '\t' {
				return d.rawOff + int64(i+1)
			}
		}
		return d.rawOff + int64(rel)

	case EncodingUTF16LE, EncodingUTF16BE:
		le := d.enc == EncodingUTF16LE
		readU16 := func(i int) uint16 {
			if le {
				return binary.LittleEndian.Uint16(d.raw[i : i+2])
			}
			return binary.BigEndian.Uint16(d.raw[i : i+2])
		}
		// Align rel to an even offset from dataStart.
		if (d.rawOff+int64(rel)-d.start)&1 == 1 && rel > minRel {
			rel--
		}
		// Avoid splitting a surrogate pair.
		if rel-2 >= minRel {
			prev := readU16(rel - 2)
			if prev >= 0xD800 && prev <= 0xDBFF {
				rel -= 2
			}
		}
		floor := max(minRel, rel-maxWordBacktrack*2)
		if (d.rawOff+int64(floor)-d.start)&1 == 1 {
			floor++
		}
		for i := rel - 2; i >= floor; i -= 2 {
			u := readU16(i)
			if u == ' ' || u == '\t' {
				return d.rawOff + int64(i+2)
			}
		}
		return d.rawOff + int64(rel)
	}
	return target
}
