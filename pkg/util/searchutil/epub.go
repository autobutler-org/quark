package searchutil

// cspell:ignore epubutil

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
)

// maxBookChapters bounds the chapters of one book read for its text. Every
// chapter reopens the package, so a book of thousands of empty chapters
// would otherwise cost thousands of reads of its zip directory without ever
// filling MaxExtractBytes. A novel fills the cap in far fewer.
const maxBookChapters = 256

// errBookFull stops a chapter's stream once the book's text has reached
// MaxExtractBytes.
var errBookFull = errors.New("searchutil: the book's text reached the extract cap")

// extractEPUB returns the text of the EPUB held by src, size bytes long: its
// title and authors, then its chapters in reading order, at most
// MaxExtractBytes in all. A long book is indexed for its opening chapters.
// Each chapter is streamed through epubutil and stops at the cap, so a
// 50 MB chapter is never read whole. A DRM-protected book gives its title
// and authors only, and a file that is not a readable EPUB gives "".
func extractEPUB(ctx context.Context, src io.ReaderAt, size int64) string {
	book, err := epubutil.Open(src, size)
	if err != nil {
		return ""
	}
	sink := &bookText{max: MaxExtractBytes}
	sink.add(book.Metadata.Title)
	for _, a := range book.Metadata.Authors {
		sink.add(a.Name)
	}
	if book.Protected {
		return sink.text.String()
	}
	for i := range min(len(book.Spine), maxBookChapters) {
		if sink.full() || ctx.Err() != nil {
			break
		}
		sink.line.Reset()
		result, err := epubutil.WriteChapter(epubutil.ChapterParams{
			Ctx: ctx, Source: src, Size: size, Book: book, Spine: i, Out: sink,
			// The stream is JSON around the text, so twice what is left
			// covers it; the bound also caps the paragraph the reader
			// holds before it writes it.
			Limits: docreadutil.Limits{MaxOutputBytes: 2*int64(sink.remaining()) + 4<<10},
		})
		if errors.Is(err, errBookFull) || (err == nil && result.Truncated) {
			break
		}
		// A chapter that is an image, too large or malformed is skipped;
		// the rest of the book still reads.
	}
	return sink.text.String()
}

// isFB2Name reports whether name carries an FB2 extension (.fb2, .fb2.zip, or .fbz).
func isFB2Name(name string) bool {
	lower := strings.ToLower(name)
	return strings.HasSuffix(lower, ".fb2") || strings.HasSuffix(lower, ".fb2.zip") || strings.HasSuffix(lower, ".fbz")
}

// extractFB2 returns the text of the FB2 held by src, size bytes long: its
// title and authors, then its chapters in reading order, at most
// MaxExtractBytes in all.
func extractFB2(ctx context.Context, src io.ReaderAt, size int64) string {
	book, err := fb2util.Open(src, size)
	if err != nil {
		return ""
	}
	sink := &bookText{max: MaxExtractBytes}
	sink.add(book.Metadata.Title)
	for _, a := range book.Metadata.Authors {
		sink.add(a.Name)
	}
	for i := range min(len(book.Spine), maxBookChapters) {
		if sink.full() || ctx.Err() != nil {
			break
		}
		sink.line.Reset()
		result, err := fb2util.WriteChapter(fb2util.ChapterParams{
			Ctx: ctx, Source: src, Size: size, Book: book, Spine: i, Out: sink,
			Limits: docreadutil.Limits{MaxOutputBytes: 2*int64(sink.remaining()) + 4<<10},
		})
		if errors.Is(err, errBookFull) || (err == nil && result.Truncated) {
			break
		}
	}
	return sink.text.String()
}

// bookText collects the text of a chapter's NDJSON block stream, up to max
// bytes. It is the stream's io.Writer.
type bookText struct {
	max  int
	text strings.Builder
	// line is the stream line not yet ended, at most one block: the
	// conversion's output limit bounds it.
	line bytes.Buffer
}

func (b *bookText) remaining() int { return b.max - b.text.Len() }

func (b *bookText) full() bool { return b.remaining() <= 0 }

// Write takes the stream a piece at a time and reads each line ended so far
// as a block. It fails with errBookFull once the text is full.
func (b *bookText) Write(p []byte) (int, error) {
	b.line.Write(p)
	for !b.full() {
		i := bytes.IndexByte(b.line.Bytes(), '\n')
		if i < 0 {
			return len(p), nil
		}
		var block docreadutil.Block
		if json.Unmarshal(b.line.Next(i+1), &block) == nil {
			b.addBlock(block)
		}
	}
	return len(p), errBookFull
}

// addBlock adds a block's text: its runs, or a table's cells in order. The
// stream's meta and end lines decode to blocks with neither.
func (b *bookText) addBlock(block docreadutil.Block) {
	var s strings.Builder
	for _, r := range block.Runs {
		s.WriteString(r.Text)
	}
	b.add(s.String())
	for _, row := range block.Rows {
		for _, cell := range row.Cells {
			for _, inner := range cell.Blocks {
				b.addBlock(inner)
			}
		}
	}
}

// add appends one piece of text on its own line, cut at a rune boundary
// where it would pass max.
func (b *bookText) add(s string) {
	s = strings.TrimSpace(s)
	if s == "" || b.full() {
		return
	}
	if b.text.Len() > 0 {
		b.text.WriteByte('\n')
	}
	if n := b.remaining(); len(s) > n {
		for n > 0 && !utf8.RuneStart(s[n]) {
			n--
		}
		s = s[:n]
		// Nothing more fits, even when the cut left less than the cap.
		b.max = b.text.Len() + len(s)
	}
	b.text.WriteString(s)
}
