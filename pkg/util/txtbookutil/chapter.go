package txtbookutil

import (
	"fmt"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
)

// WriteChapter streams one chapter of a plain-text book as docreadutil's
// NDJSON block stream, never holding the whole chapter or any arbitrarily long
// line in memory. A spine index the book does not have returns [ErrNoChapter]
// before anything is written.
func WriteChapter(params ChapterParams) (docreadutil.ConvertResult, error) {
	book := params.Book
	if book == nil || params.Spine < 0 || params.Spine >= len(book.Chapters) {
		return docreadutil.ConvertResult{}, fmt.Errorf("%w: %d", ErrNoChapter, params.Spine)
	}
	ch := book.Chapters[params.Spine]
	start := max(int64(0), ch.Start)
	end := min(params.Size, ch.End)
	if start > end {
		start = end
	}

	return docreadutil.WriteStream(docreadutil.StreamParams{
		Ctx:    params.Ctx,
		Format: docreadutil.FormatTXT,
		Out:    params.Out,
		Limits: params.Limits,
	}, func(stream *docreadutil.Stream) error {
		w := &chapterWriter{
			stream:        stream,
			atBoundary:    !ch.Continuation,
			sawNonHeading: ch.Continuation,
		}
		return w.run(newStreamDecoder(params.Source, start, end, book.Encoding, false))
	})
}

// chapterWriter streams decoded events into heading and paragraph blocks while
// keeping both its line and paragraph buffers strictly bounded.
type chapterWriter struct {
	stream        *docreadutil.Stream
	atBoundary    bool
	sawNonHeading bool
	headingsInCh  int
	pending       pendingHeading
	para          []byte
}

func (w *chapterWriter) run(dec *streamDecoder) error {
	var lineBuf []byte
	lineTooLong := false
	inLine := false

	for {
		ev, err := dec.next()
		if err != nil {
			return err
		}
		switch ev.kind {
		case eventEOF:
			if inLine {
				if err := w.finishLine(lineBuf, lineTooLong, true); err != nil {
					return err
				}
			} else if w.pending.active {
				if err := w.resolvePending(true); err != nil {
					return err
				}
			}
			return w.flushParagraph()

		case eventText:
			if !inLine {
				inLine = true
				lineBuf = lineBuf[:0]
				lineTooLong = false
			}
			if !lineTooLong {
				if len(lineBuf)+len(ev.text) <= maxHeadingLineBytes {
					lineBuf = append(lineBuf, ev.text...)
					continue
				}
				// Line grew past heading length: switch immediately to streaming
				// directly into the bounded paragraph buffer.
				lineTooLong = true
				if w.pending.active {
					if err := w.resolvePending(false); err != nil {
						return err
					}
				}
				w.sawNonHeading = true
				w.atBoundary = false
				if err := w.appendLineStart(lineBuf); err != nil {
					return err
				}
				lineBuf = lineBuf[:0]
			}
			if err := w.appendContinuous(ev.text); err != nil {
				return err
			}

		case eventNewline:
			if !inLine {
				lineBuf = lineBuf[:0]
				lineTooLong = false
			}
			if err := w.finishLine(lineBuf, lineTooLong, false); err != nil {
				return err
			}
			inLine = false
			lineBuf = lineBuf[:0]
			lineTooLong = false
		}
	}
}

func (w *chapterWriter) finishLine(raw []byte, tooLong, eof bool) error {
	if tooLong {
		// The line's bytes were already streamed into w.para.
		return nil
	}
	trimmed := cleanLine(raw)
	if trimmed == "" {
		if w.pending.active {
			if err := w.resolvePending(true); err != nil {
				return err
			}
		}
		w.atBoundary = true
		return w.flushParagraph()
	}

	var kind headingKind
	if w.atBoundary {
		kind = classifyHeading(trimmed)
	}
	if w.pending.active {
		if err := w.resolvePending(kind != headingNone); err != nil {
			return err
		}
	}
	if kind != headingNone {
		w.pending = pendingHeading{
			active: true,
			text:   trimmed,
			kind:   kind,
		}
		w.atBoundary = true
		if eof {
			return w.resolvePending(true)
		}
		return nil
	}

	w.sawNonHeading = true
	w.atBoundary = false
	return w.appendLineText(trimmed)
}

func (w *chapterWriter) resolvePending(nextIsBoundary bool) error {
	p := w.pending
	w.pending = pendingHeading{}
	if !confirmHeading(p, nextIsBoundary) {
		w.sawNonHeading = true
		w.atBoundary = false
		return w.appendLineText(p.text)
	}
	if err := w.flushParagraph(); err != nil {
		return err
	}
	var anchors []string
	if w.headingsInCh > 0 || w.sawNonHeading {
		anchors = []string{fmt.Sprintf("h-%d", w.headingsInCh)}
	}
	w.headingsInCh++
	return w.stream.Write(docreadutil.Block{
		Type:    docreadutil.BlockHeading,
		Level:   2,
		Anchors: anchors,
		Runs:    []docreadutil.Run{{Text: p.text}},
	})
}

// appendLineStart begins appending a line that just exceeded maxHeadingLineBytes.
func (w *chapterWriter) appendLineStart(prefix []byte) error {
	trimmed := strings.TrimLeft(cleanChunk(prefix), " \t")
	if len(w.para) > 0 && len(trimmed) > 0 && w.para[len(w.para)-1] != ' ' {
		w.para = append(w.para, ' ')
	}
	return w.appendContinuous([]byte(trimmed))
}

// appendLineText appends a normal wrapped line to the current paragraph,
// joining with a single space and flushing bounded chunks if needed.
func (w *chapterWriter) appendLineText(line string) error {
	if line == "" {
		return nil
	}
	if len(w.para) > 0 && w.para[len(w.para)-1] != ' ' {
		w.para = append(w.para, ' ')
	}
	return w.appendContinuous([]byte(line))
}

// appendContinuous appends decoded UTF-8 bytes directly to w.para and flushes
// bounded paragraph blocks whenever w.para reaches MaxParagraphBytes.
func (w *chapterWriter) appendContinuous(data []byte) error {
	// Clean control bytes in-place into w.para without unbounded growth.
	for len(data) > 0 {
		room := MaxParagraphBytes - len(w.para)
		if room <= 0 {
			if err := w.flushBoundedChunk(); err != nil {
				return err
			}
			continue
		}
		take := min(room, len(data))
		// Keep UTF-8 runes intact when taking a prefix of data.
		if take < len(data) {
			for take > 0 && !utf8.RuneStart(data[take]) {
				take--
			}
			if take == 0 {
				// Current w.para is within 3 bytes of MaxParagraphBytes; flush first.
				if err := w.flushBoundedChunk(); err != nil {
					return err
				}
				continue
			}
		}
		w.appendCleaned(data[:take])
		data = data[take:]
		if len(w.para) >= MaxParagraphBytes {
			if err := w.flushBoundedChunk(); err != nil {
				return err
			}
		}
	}
	return nil
}

func (w *chapterWriter) appendCleaned(src []byte) {
	// Fast path: no control characters.
	clean := true
	for _, b := range src {
		if b < 0x20 || b == 0x7f {
			clean = false
			break
		}
	}
	if clean {
		w.para = append(w.para, src...)
		return
	}
	for _, b := range src {
		switch {
		case b == '\t':
			w.para = append(w.para, ' ')
		case b < 0x20 || b == 0x7f:
			continue
		default:
			w.para = append(w.para, b)
		}
	}
}

// flushBoundedChunk emits at most MaxParagraphBytes from w.para at a safe word
// or UTF-8 rune boundary, keeping any remaining tail in w.para.
func (w *chapterWriter) flushBoundedChunk() error {
	if len(w.para) == 0 {
		return nil
	}
	cut := min(len(w.para), MaxParagraphBytes)
	for cut > 0 && cut < len(w.para) && !utf8.RuneStart(w.para[cut]) {
		cut--
	}
	// Prefer breaking at a space within the trailing maxWordBacktrack bytes.
	floor := max(1, cut-maxWordBacktrack)
	spaceCut := -1
	for i := cut - 1; i >= floor; i-- {
		if w.para[i] == ' ' {
			spaceCut = i
			break
		}
	}
	var text string
	var restStart int
	if spaceCut > 0 {
		text = strings.TrimRight(string(w.para[:spaceCut]), " ")
		restStart = spaceCut + 1
		for restStart < len(w.para) && w.para[restStart] == ' ' {
			restStart++
		}
	} else {
		if cut == 0 {
			// Ensure progress even if a single rune starts at index 0.
			_, cut = utf8.DecodeRune(w.para)
		}
		text = string(w.para[:cut])
		restStart = cut
	}
	remaining := copy(w.para, w.para[restStart:])
	w.para = w.para[:remaining]
	if text == "" {
		return nil
	}
	return w.stream.Write(docreadutil.Block{
		Type: docreadutil.BlockParagraph,
		Runs: []docreadutil.Run{{Text: text}},
	})
}

func (w *chapterWriter) flushParagraph() error {
	text := strings.TrimSpace(string(w.para))
	w.para = w.para[:0]
	if text == "" {
		return nil
	}
	return w.stream.Write(docreadutil.Block{
		Type: docreadutil.BlockParagraph,
		Runs: []docreadutil.Run{{Text: text}},
	})
}

func cleanChunk(raw []byte) string {
	var sb strings.Builder
	sb.Grow(len(raw))
	for _, b := range raw {
		switch {
		case b == '\t':
			sb.WriteByte(' ')
		case b < 0x20 || b == 0x7f:
			continue
		default:
			sb.WriteByte(b)
		}
	}
	return sb.String()
}
