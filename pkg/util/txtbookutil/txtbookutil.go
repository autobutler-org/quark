// Package txtbookutil streams plain-text files as reflowable books for the
// Quark book reader without ever loading a whole file into memory (#4911).
//
// [Open] detects the text encoding (UTF-8 with or without a BOM, UTF-16 LE/BE
// with a BOM, or a Windows-1252 single-byte fallback), scans the file in a
// fixed-size buffer to locate headings and chapter boundaries, and returns a
// [Book] holding each chapter's raw byte range and the table of contents.
// [WriteChapter] streams one chapter's byte range into docreadutil's NDJSON
// block stream: blank lines end paragraphs, short all-caps lines and lines
// starting with "Chapter" become headings, and arbitrarily long unbroken lines
// are split at safe word or rune boundaries so heap usage stays bounded even
// on multi-hundred-megabyte files with no line breaks.
package txtbookutil

// cspell:ignore epubutil reflowable

import (
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// Bounds on how a plain-text file is partitioned and kept in memory.
const (
	// TargetChapterBytes is the target raw byte size of each chapter when a
	// file has no headings or a chapter runs long without headings.
	TargetChapterBytes = 64 << 10 // 64 KiB
	// MaxChapterBytes is the largest raw byte span allowed for a single
	// chapter when scaling up for very large files.
	MaxChapterBytes = 1 << 20 // 1 MiB
	// MaxChapters bounds the spine length, matching epubutil.MaxSpine.
	MaxChapters = epubutil.MaxSpine
	// MaxContents bounds the table-of-contents entries kept.
	MaxContents = epubutil.MaxContents
	// MaxParagraphBytes bounds a single emitted paragraph block so an unbroken
	// line of arbitrary length never grows heap without bound.
	MaxParagraphBytes = 4 << 10 // 4 KiB

	// maxHeadingLineBytes caps how many decoded bytes of one line are buffered
	// during heading detection; anything longer is prose.
	maxHeadingLineBytes = 512
	// maxChapterHeadingRunes caps a "Chapter..." heading's length in runes.
	maxChapterHeadingRunes = 120
	// maxChapterTightRunes caps a "Chapter..." heading's length when it is
	// immediately followed by a non-blank line.
	maxChapterTightRunes = 60
	// maxCapsHeadingRunes caps an all-caps heading's length in runes.
	maxCapsHeadingRunes = 80
	// maxWordBacktrack is how far back a forced mid-line split looks for a
	// space so words are kept whole when possible.
	maxWordBacktrack = 256
	// readBufSize is the fixed streaming buffer size used by Open and
	// WriteChapter.
	readBufSize = 64 << 10
)

var (
	// ErrNoChapter is a spine index the book does not have.
	ErrNoChapter = errors.New("txtbookutil: no such chapter")
	// ErrTooLarge is a plain-text file too large to index within MaxChapters.
	// It aliases officezip.ErrTooLarge so callers can match either sentinel.
	ErrTooLarge = officezip.ErrTooLarge
)

// Encoding names how a plain-text file's bytes decode to Unicode text.
type Encoding string

// The supported plain-text encodings.
const (
	EncodingUTF8        Encoding = "utf-8"
	EncodingUTF16LE     Encoding = "utf-16le"
	EncodingUTF16BE     Encoding = "utf-16be"
	EncodingWindows1252 Encoding = "windows-1252"
)

// Chapter is one slice of a plain-text book in reading order.
type Chapter struct {
	// Part is the chapter's synthetic part name ("chapter-0", ...).
	Part string
	// Start and End are the raw byte offsets in the source file.
	Start int64
	End   int64
	// Continuation reports that this chapter begins mid-line after a
	// size-based split of an unbroken line, so its opening text is never
	// treated as a heading.
	Continuation bool
}

// ContentsEntry is one table-of-contents entry discovered from headings.
type ContentsEntry struct {
	Title string
	// Spine is the index into [Book.Chapters] containing the heading.
	Spine int
	// Fragment is the heading's anchor within its chapter, empty when the
	// heading sits at the very start of the chapter.
	Fragment string
}

// Book is the structure [Open] discovered for a plain-text file: its detected
// encoding, its chapters in reading order, and its table of contents.
type Book struct {
	Encoding Encoding
	Chapters []Chapter
	Contents []ContentsEntry
}

// Open inspects src (size bytes long) in a single streaming pass without
// loading the file whole. It detects the encoding, discovers headings for the
// table of contents, and partitions the file into bounded chapters.
func Open(src io.ReaderAt, size int64) (*Book, error) {
	return OpenContext(context.Background(), src, size)
}

// OpenContext is like [Open], stopping early if ctx is canceled.
func OpenContext(ctx context.Context, src io.ReaderAt, size int64) (*Book, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if size < 0 {
		size = 0
	}
	enc, dataStart, hasBOM, err := detectEncoding(src, size)
	if err != nil {
		return nil, err
	}
	book := &Book{
		Encoding: enc,
		Chapters: []Chapter{},
		Contents: []ContentsEntry{},
	}
	if dataStart >= size {
		return book, nil
	}
	dataSize := size - dataStart
	chapterBytes := int64(TargetChapterBytes)
	if dataSize > int64(MaxChapters)*int64(MaxChapterBytes) {
		return nil, fmt.Errorf("%w: plain text file exceeds maximum readable size", ErrTooLarge)
	}
	if needed := (dataSize + int64(MaxChapters) - 1) / int64(MaxChapters); needed > chapterBytes {
		// Scale chapter size up (bounded by MaxChapterBytes) for multi-hundred-MB
		// files that would otherwise exceed MaxChapters.
		chapterBytes = needed
		if enc == EncodingUTF16LE || enc == EncodingUTF16BE {
			chapterBytes += chapterBytes & 1
		}
	}

	idx := newIndexer(book, dataStart, size, chapterBytes, hasBOM)
	if err := idx.scan(ctx, src); err != nil {
		return nil, err
	}
	return book, nil
}

// pendingHeading holds one candidate heading line (at most maxHeadingLineBytes)
// until the following line or EOF confirms whether it is a heading or prose.
type pendingHeading struct {
	active   bool
	startOff int64
	endOff   int64
	text     string
	kind     headingKind
}

type headingKind uint8

const (
	headingNone headingKind = iota
	headingChapter
	headingCaps
	// headingSingleCaps is a single uppercase letter (e.g. Roman numeral "I")
	// that counts as a heading only when followed by a blank line or EOF.
	headingSingleCaps
)

// classifyHeading inspects a trimmed non-empty line at a block boundary and
// reports whether it is a heading candidate.
func classifyHeading(trimmed string) headingKind {
	if trimmed == "" {
		return headingNone
	}
	first, _ := utf8.DecodeRuneInString(trimmed)
	if !unicode.IsLetter(first) && !unicode.IsDigit(first) {
		return headingNone
	}
	runes := utf8.RuneCountInString(trimmed)
	if runes <= maxChapterHeadingRunes && startsWithChapter(trimmed) {
		return headingChapter
	}
	if runes <= maxCapsHeadingRunes {
		upper, lower := 0, 0
		for _, r := range trimmed {
			if unicode.IsUpper(r) {
				upper++
			} else if unicode.IsLower(r) {
				lower++
			}
		}
		if upper > 0 && lower == 0 {
			if upper == 1 {
				return headingSingleCaps
			}
			return headingCaps
		}
	}
	return headingNone
}

// startsWithChapter reports whether s begins with "chapter" (case-insensitive)
// followed by end-of-string or a non-letter rune.
func startsWithChapter(s string) bool {
	const prefix = "chapter"
	if len(s) < len(prefix) || !strings.EqualFold(s[:len(prefix)], prefix) {
		return false
	}
	if len(s) == len(prefix) {
		return true
	}
	next, _ := utf8.DecodeRuneInString(s[len(prefix):])
	return !unicode.IsLetter(next)
}

// confirmHeading decides whether a buffered candidate heading is actually a
// heading given whether the immediately following line is a boundary (blank,
// EOF, or another heading).
func confirmHeading(p pendingHeading, nextIsBoundary bool) bool {
	switch p.kind {
	case headingCaps:
		return true
	case headingSingleCaps:
		return nextIsBoundary
	case headingChapter:
		if nextIsBoundary {
			return true
		}
		// Immediately followed by non-blank prose: still treat concise lines
		// like "Chapter 1" as headings, but treat wrapped prose sentences
		// starting with "Chapter ..." as paragraphs.
		if utf8.RuneCountInString(p.text) > maxChapterTightRunes {
			return false
		}
		last, _ := utf8.DecodeLastRuneInString(p.text)
		return last != ',' && last != ';'
	default:
		return false
	}
}

// indexer drives the single streaming Open pass over src.
type indexer struct {
	book         *Book
	dataStart    int64
	size         int64
	chapterBytes int64
	hasBOM       bool

	chapterStart int64
	chapterCont  bool
	hasBody      bool
	headingsInCh int
	atBoundary   bool
	pending      pendingHeading
}

func newIndexer(book *Book, dataStart, size, chapterBytes int64, hasBOM bool) *indexer {
	return &indexer{
		book:         book,
		dataStart:    dataStart,
		size:         size,
		chapterBytes: chapterBytes,
		hasBOM:       hasBOM,
		chapterStart: dataStart,
		atBoundary:   true,
	}
}

func (ix *indexer) scan(ctx context.Context, src io.ReaderAt) error {
	dec := newStreamDecoder(src, ix.dataStart, ix.size, ix.book.Encoding, !ix.hasBOM)
	var lineBuf []byte
	lineStart := ix.dataStart
	lineTooLong := false
	inLine := false

	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		ev, err := dec.next()
		if err != nil {
			return err
		}
		if dec.switchedToWin1252 {
			ix.book.Encoding = EncodingWindows1252
		}
		switch ev.kind {
		case eventEOF:
			if inLine {
				ix.finishLine(lineStart, ev.endOff, lineBuf, lineTooLong, true)
			} else if ix.pending.active {
				ix.resolvePending(true)
			}
			if ix.chapterStart < ix.size {
				ix.emitChapter(ix.size)
			}
			return nil

		case eventText:
			if !inLine {
				inLine = true
				lineStart = ev.startOff
				lineBuf = lineBuf[:0]
				lineTooLong = false
			}
			if !lineTooLong {
				if len(lineBuf)+len(ev.text) <= maxHeadingLineBytes {
					lineBuf = append(lineBuf, ev.text...)
				} else {
					lineTooLong = true
					lineBuf = lineBuf[:0]
					if ix.pending.active {
						ix.resolvePending(false)
					}
					ix.hasBody = true
					ix.atBoundary = false
				}
			}
			// If a single unbroken line runs past the chapter size, cut the
			// chapter right at a safe character/word boundary inside this chunk.
			for lineTooLong && ev.endOff-ix.chapterStart >= ix.chapterBytes && len(ix.book.Chapters)+1 < MaxChapters {
				cutOff := dec.cutOffset(ix.chapterStart+ix.chapterBytes, ev.startOff, ev.endOff)
				if cutOff <= ix.chapterStart || cutOff > ev.endOff {
					break
				}
				ix.emitChapter(cutOff)
				ix.chapterStart = cutOff
				ix.chapterCont = true
				ix.hasBody = true
				ix.headingsInCh = 0
				ix.atBoundary = false
			}

		case eventNewline:
			if !inLine {
				lineStart = ev.startOff
				lineBuf = lineBuf[:0]
				lineTooLong = false
			}
			ix.finishLine(lineStart, ev.endOff, lineBuf, lineTooLong, false)
			inLine = false
			lineBuf = lineBuf[:0]
			lineTooLong = false
		}
	}
}

func (ix *indexer) finishLine(lineStart, lineEnd int64, raw []byte, tooLong, eof bool) {
	if tooLong {
		if ix.pending.active {
			ix.resolvePending(false)
		}
		ix.hasBody = true
		ix.atBoundary = false
		if lineEnd-ix.chapterStart >= ix.chapterBytes && !eof && len(ix.book.Chapters)+1 < MaxChapters {
			ix.emitChapter(lineEnd)
			ix.chapterStart = lineEnd
			ix.chapterCont = false
			ix.hasBody = false
			ix.headingsInCh = 0
			ix.atBoundary = true
		}
		return
	}

	trimmed := cleanLine(raw)
	if trimmed == "" {
		if ix.pending.active {
			ix.resolvePending(true)
		}
		ix.atBoundary = true
		// Split long chapters cleanly on a blank line (paragraph boundary).
		if ix.hasBody && lineEnd-ix.chapterStart >= ix.chapterBytes && !eof && len(ix.book.Chapters)+1 < MaxChapters {
			ix.emitChapter(lineEnd)
			ix.chapterStart = lineEnd
			ix.chapterCont = false
			ix.hasBody = false
			ix.headingsInCh = 0
			ix.atBoundary = true
		}
		return
	}

	// Non-empty line.
	var kind headingKind
	if ix.atBoundary {
		kind = classifyHeading(trimmed)
	}
	if ix.pending.active {
		ix.resolvePending(kind != headingNone)
	}
	if kind != headingNone {
		ix.pending = pendingHeading{
			active:   true,
			startOff: lineStart,
			endOff:   lineEnd,
			text:     trimmed,
			kind:     kind,
		}
		ix.atBoundary = true
		if eof {
			ix.resolvePending(true)
		}
		return
	}

	ix.hasBody = true
	ix.atBoundary = false
}

func (ix *indexer) resolvePending(nextIsBoundary bool) {
	p := ix.pending
	ix.pending = pendingHeading{}
	if !confirmHeading(p, nextIsBoundary) {
		ix.hasBody = true
		ix.atBoundary = false
		return
	}

	// Start a new chapter at this heading when the current chapter already has
	// body text and we haven't reached MaxChapters.
	if ix.hasBody && p.startOff > ix.chapterStart && len(ix.book.Chapters)+1 < MaxChapters {
		ix.emitChapter(p.startOff)
		ix.chapterStart = p.startOff
		ix.chapterCont = false
		ix.hasBody = false
		ix.headingsInCh = 0
	}

	spineIdx := len(ix.book.Chapters)
	fragment := ""
	if ix.headingsInCh > 0 || ix.hasBody {
		fragment = fmt.Sprintf("h-%d", ix.headingsInCh)
	}
	ix.headingsInCh++
	if len(ix.book.Contents) < MaxContents {
		ix.book.Contents = append(ix.book.Contents, ContentsEntry{
			Title:    epubutil.Clip(p.text, epubutil.MaxFieldBytes),
			Spine:    spineIdx,
			Fragment: fragment,
		})
	}
}

func (ix *indexer) emitChapter(endOff int64) {
	idx := len(ix.book.Chapters)
	ix.book.Chapters = append(ix.book.Chapters, Chapter{
		Part:         fmt.Sprintf("chapter-%d", idx),
		Start:        ix.chapterStart,
		End:          endOff,
		Continuation: ix.chapterCont,
	})
}

// cleanLine strips non-space control characters, replaces tabs with spaces,
// and trims leading and trailing whitespace.
func cleanLine(raw []byte) string {
	s := string(raw)
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	needsClean := false
	for i := 0; i < len(s); i++ {
		b := s[i]
		if b < 0x20 || b == 0x7f {
			needsClean = true
			break
		}
	}
	if !needsClean {
		return s
	}
	var sb strings.Builder
	sb.Grow(len(s))
	for _, r := range s {
		switch {
		case r == '\t':
			sb.WriteByte(' ')
		case unicode.IsControl(r):
			continue
		default:
			sb.WriteRune(r)
		}
	}
	return strings.TrimSpace(sb.String())
}

// ChapterParams says which chapter [WriteChapter] streams and where.
type ChapterParams struct {
	// Ctx ends the stream early when it is done; nil never does.
	Ctx context.Context
	// Source and Size are the plain-text file, read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] returned for Source.
	Book *Book
	// Spine is the chapter's index in Book.Chapters.
	Spine int
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the conversion; zero uses docreadutil's defaults.
	Limits docreadutil.Limits
}
