package books

// cspell:ignore epubutil mobiutil txtbookutil

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
	"github.com/autobutler-org/quark/pkg/util/mobiutil"
	"github.com/autobutler-org/quark/pkg/util/txtbookutil"
	"golang.org/x/text/unicode/norm"
)

// The bounds of one search request.
const (
	// MaxSearchHits is the most hits one page holds.
	MaxSearchHits = 200
	// MinSearchQuery and MaxSearchQuery bound a query's length in
	// characters, once case, accents and white space are folded.
	MinSearchQuery = 2
	MaxSearchQuery = 100
	// maxSearchScanBytes bounds the chapter stream one request reads, so a
	// long book with few hits is searched over several requests rather
	// than in one that holds a Decode slot for the whole book.
	maxSearchScanBytes = 24 << 20
	// maxSearchChapters bounds the chapters one request opens, so a book
	// of thousands of tiny parts costs no more than a long one.
	maxSearchChapters = 100
	// snippetContext is how many characters a snippet keeps on each side
	// of its match, and snippetMatch the most of the match itself it shows.
	snippetContext = 50
	snippetMatch   = 200
)

var (
	// ErrSearchQuery is a query too short or too long to search for.
	ErrSearchQuery = fmt.Errorf("q must be %d to %d characters, not counting accents or spaces", MinSearchQuery, MaxSearchQuery)
	// ErrSearchCursor is a cursor this book did not hand out.
	ErrSearchCursor = errors.New("cursor is not one this search handed out")
	// errScanStopped stops a chapter stream once the page is full or the
	// request's budget is spent.
	errScanStopped = errors.New("books: search scan stopped")
)

// SearchLocator is a place in a book's text: a chapter of the spine, a
// block of that chapter's GET /books/chapter stream counted from 0 without
// its meta and end lines, and a character offset into the block's text,
// its runs' texts joined. Characters are Unicode code points.
type SearchLocator struct {
	Spine  int `json:"spine"`
	Block  int `json:"block"`
	Offset int `json:"offset"`
}

// SearchHit is one place a phrase occurs.
type SearchHit struct {
	Locator SearchLocator `json:"locator"`
	// Length is the match's length in characters of the block's text,
	// which is longer than the query where the text has accents written
	// as combining marks or runs of white space.
	Length int `json:"length"`
	// Chapter is the title of the contents entry the hit falls under, ""
	// when the book's contents name none.
	Chapter string `json:"chapter"`
	// Snippet is the text around the match on one line, and MatchStart and
	// MatchEnd the match's offsets inside it in characters.
	Snippet    string `json:"snippet"`
	MatchStart int    `json:"matchStart"`
	MatchEnd   int    `json:"matchEnd"`
}

// SearchParams names a book opened by [OpenEPUB] or [OpenBook] and what to find in it.
type SearchParams struct {
	// Ctx ends the scan; when it ends with a deadline the hits so far are
	// answered with a cursor to continue from.
	Ctx    context.Context
	Source io.ReaderAt
	Size   int64
	Book   *epubutil.Book
	// FB2 is set instead of Book when searching a FictionBook file.
	FB2 *fb2util.Book
	// Mobi is set instead of Book when searching a Kindle file.
	Mobi *mobiutil.Book
	// TXT is set instead of Book when searching a plain-text file.
	TXT *txtbookutil.Book
	// Query is the phrase, matched ignoring case, accents and how white
	// space is spelled.
	Query string
	// Cursor is the NextCursor of the page before, "" for the first page.
	Cursor string
}

// SearchResult is one page of hits.
type SearchResult struct {
	Hits []SearchHit `json:"hits"`
	// NextCursor continues the search; absent once the whole book has
	// been searched. A page short of MaxSearchHits can still carry one,
	// when the request's scan budget ran out first.
	NextCursor string `json:"nextCursor,omitempty"`
}

// FoldSearchQuery is the query as it is matched, or [ErrSearchQuery] when
// it is too short or too long.
func FoldSearchQuery(q string) (string, error) {
	var f folder
	f.fold(strings.TrimSpace(q))
	folded := strings.TrimSpace(string(f.text))
	if n := utf8.RuneCountInString(folded); n < MinSearchQuery || n > MaxSearchQuery {
		return "", ErrSearchQuery
	}
	return folded, nil
}

// SearchTXTParams names a plain-text book opened by [OpenTXT] and what to find
// in it.
type SearchTXTParams struct {
	Ctx    context.Context
	Source io.ReaderAt
	Size   int64
	Book   *txtbookutil.Book
	Query  string
	Cursor string
}

// SearchBook finds every place Query occurs in the book's chapters, in
// reading order, from Cursor on. It reads each chapter through
// [epubutil.WriteChapter], the stream the reader shows, so it finds what
// the reader shows and holds one block at a time. A page stops at
// [MaxSearchHits], or when the request has read its budget of chapters or
// bytes, with a cursor to the next place. A chapter that cannot be read is
// skipped. Table cells and picture captions are not searched.
func SearchBook(params SearchParams) (SearchResult, error) {
	switch {
	case params.FB2 != nil:
		return searchChapters(params.Ctx, params.Query, params.Cursor, chapterTitles(len(params.FB2.Spine), params.FB2.Contents),
			func(ctx context.Context, spine int, out io.Writer) error {
				_, err := fb2util.WriteChapter(fb2util.ChapterParams{
					Ctx: ctx, Source: params.Source, Size: params.Size, Book: params.FB2, Spine: spine, Out: out,
				})
				return err
			},
		)
	case params.Mobi != nil:
		return searchChapters(params.Ctx, params.Query, params.Cursor, chapterTitles(len(params.Mobi.Spine), params.Mobi.Contents),
			func(ctx context.Context, spine int, out io.Writer) error {
				_, err := mobiutil.WriteChapter(mobiutil.ChapterParams{
					Ctx: ctx, Source: params.Source, Size: params.Size, Book: params.Mobi, Spine: spine, Out: out,
				})
				return err
			},
		)
	case params.TXT != nil:
		return SearchTXTBook(SearchTXTParams{
			Ctx: params.Ctx, Source: params.Source, Size: params.Size, Book: params.TXT,
			Query: params.Query, Cursor: params.Cursor,
		})
	default:
		return searchChapters(params.Ctx, params.Query, params.Cursor, chapterTitles(len(params.Book.Spine), params.Book.Contents),
			func(ctx context.Context, spine int, out io.Writer) error {
				_, err := epubutil.WriteChapter(epubutil.ChapterParams{
					Ctx: ctx, Source: params.Source, Size: params.Size, Book: params.Book, Spine: spine, Out: out,
				})
				return err
			},
		)
	}
}

// SearchTXTBook finds every place Query occurs in a plain-text book's chapters,
// using the same streaming scanner and folding rules as [SearchBook].
func SearchTXTBook(params SearchTXTParams) (SearchResult, error) {
	return searchChapters(params.Ctx, params.Query, params.Cursor, txtChapterTitles(params.Book),
		func(ctx context.Context, spine int, out io.Writer) error {
			_, err := txtbookutil.WriteChapter(txtbookutil.ChapterParams{
				Ctx: ctx, Source: params.Source, Size: params.Size, Book: params.Book, Spine: spine, Out: out,
			})
			return err
		},
	)
}

func searchChapters(
	ctx context.Context,
	rawQuery, cursor string,
	titles []string,
	writeChapter func(ctx context.Context, spine int, out io.Writer) error,
) (SearchResult, error) {
	query, err := FoldSearchQuery(rawQuery)
	if err != nil {
		return SearchResult{}, err
	}
	from, err := parseSearchCursor(cursor, len(titles))
	if err != nil {
		return SearchResult{}, err
	}
	if ctx == nil {
		ctx = context.Background()
	}
	s := &scanner{
		query:  query,
		titles: titles,
		from:   from,
		result: SearchResult{Hits: []SearchHit{}},
	}
	for spine, opened := from.Spine, 0; spine < len(titles) && !s.stopped; spine++ {
		if opened == maxSearchChapters || s.scanned >= maxSearchScanBytes {
			s.stopAt(SearchLocator{Spine: spine})
			break
		}
		opened++
		s.startChapter(spine)
		writeErr := writeChapter(ctx, spine, s)
		switch {
		case s.stopped, writeErr == nil, isNoChapter(writeErr):
		case ctx.Err() != nil:
			// The scan ran out of time partway: answer what it found, and
			// continue after the last block it searched, unless it searched
			// none.
			if s.searched == 0 {
				return SearchResult{}, ctx.Err()
			}
			s.stopAt(SearchLocator{Spine: spine, Block: s.block})
		case refusalFor(writeErr) != nil:
			slog.Warn("books: search skipped a chapter it could not read", "spine", spine, "err", writeErr)
		default:
			return SearchResult{}, writeErr
		}
	}
	return s.result, nil
}

// parseSearchCursor reads "spine.block.offset"; "" is the book's start.
func parseSearchCursor(cursor string, spineLen int) (SearchLocator, error) {
	if cursor == "" {
		return SearchLocator{}, nil
	}
	parts := strings.Split(cursor, ".")
	if len(parts) != 3 {
		return SearchLocator{}, ErrSearchCursor
	}
	var n [3]int
	for i, p := range parts {
		v, err := strconv.Atoi(p)
		if err != nil || v < 0 || strconv.Itoa(v) != p {
			return SearchLocator{}, ErrSearchCursor
		}
		n[i] = v
	}
	if n[0] >= spineLen {
		return SearchLocator{}, ErrSearchCursor
	}
	return SearchLocator{Spine: n[0], Block: n[1], Offset: n[2]}, nil
}

func (l SearchLocator) cursor() string {
	return fmt.Sprintf("%d.%d.%d", l.Spine, l.Block, l.Offset)
}

// chapterTitles names each spine index by the contents entry it falls
// under: the first entry that points at it, or else the one before it in
// reading order, so a chapter split over several parts keeps its title.
func chapterTitles(spineLen int, contents []epubutil.ContentsEntry) []string {
	titles := make([]string, spineLen)
	named := make([]bool, spineLen)
	var walk func([]epubutil.ContentsEntry)
	walk = func(entries []epubutil.ContentsEntry) {
		for _, e := range entries {
			if e.Spine >= 0 && e.Spine < len(titles) && !named[e.Spine] {
				titles[e.Spine], named[e.Spine] = e.Title, true
			}
			walk(e.Children)
		}
	}
	walk(contents)
	for i := 1; i < len(titles); i++ {
		if !named[i] {
			titles[i] = titles[i-1]
		}
	}
	return titles
}

func txtChapterTitles(book *txtbookutil.Book) []string {
	titles := make([]string, len(book.Chapters))
	named := make([]bool, len(book.Chapters))
	for _, e := range book.Contents {
		if e.Spine >= 0 && e.Spine < len(titles) && !named[e.Spine] {
			titles[e.Spine], named[e.Spine] = e.Title, true
		}
	}
	for i := 1; i < len(titles); i++ {
		if !named[i] {
			titles[i] = titles[i-1]
		}
	}
	return titles
}

// scanner is the io.Writer a chapter's NDJSON stream goes to: it reads the
// stream a line at a time and searches each text block.
type scanner struct {
	query  string
	titles []string
	// from is where the search starts; blocks of its chapter before it are
	// read but not searched.
	from   SearchLocator
	result SearchResult
	// spine is the chapter being read, block the index of its next block
	// line, and searched the blocks this request searched, not counting
	// those before from that it read through.
	spine, block, searched int
	// line holds a line not yet ended by a newline.
	line []byte
	// scanned is the stream bytes read in this request.
	scanned int64
	stopped bool
	fold    folder
	// text is the block's text as runes.
	text []rune
}

// searchLine is what a block line holds that a search reads. A table's
// rows and a picture's alt text are not decoded.
type searchLine struct {
	Type docreadutil.BlockType `json:"type"`
	Runs []struct {
		Text string `json:"text"`
	} `json:"runs"`
}

func (s *scanner) startChapter(spine int) {
	s.spine, s.block, s.line = spine, 0, s.line[:0]
}

// stopAt ends the page with a cursor to at.
func (s *scanner) stopAt(at SearchLocator) {
	s.stopped = true
	s.result.NextCursor = at.cursor()
}

func (s *scanner) Write(p []byte) (int, error) {
	if s.stopped {
		return 0, errScanStopped
	}
	s.scanned += int64(len(p))
	n := len(p)
	for len(p) > 0 {
		i := bytes.IndexByte(p, '\n')
		if i < 0 {
			s.line = append(s.line, p...)
			break
		}
		line := p[:i]
		if len(s.line) > 0 {
			s.line = append(s.line, line...)
			line = s.line
		}
		if err := s.readLine(line); err != nil {
			return 0, err
		}
		s.line = s.line[:0]
		p = p[i+1:]
	}
	return n, nil
}

// readLine searches one line of the stream. The meta and end lines are not
// blocks.
func (s *scanner) readLine(line []byte) error {
	var l searchLine
	if err := json.Unmarshal(line, &l); err != nil {
		return err
	}
	if l.Type == "meta" || l.Type == "end" {
		return nil
	}
	block := s.block
	s.block++
	if s.spine == s.from.Spine && block < s.from.Block {
		return nil
	}
	s.searched++
	from := 0
	if s.spine == s.from.Spine && block == s.from.Block {
		from = s.from.Offset
	}
	s.text = s.text[:0]
	for _, r := range l.Runs {
		for _, c := range r.Text {
			s.text = append(s.text, c)
		}
	}
	if err := s.searchBlock(block, from); err != nil {
		return err
	}
	if s.scanned >= maxSearchScanBytes {
		s.stopAt(SearchLocator{Spine: s.spine, Block: block + 1})
		return errScanStopped
	}
	return nil
}

// searchBlock adds the hits in s.text that start at or after the character
// offset from.
func (s *scanner) searchBlock(block, from int) error {
	if len(s.text) == 0 {
		return nil
	}
	s.fold.reset()
	s.fold.foldRunes(s.text)
	folded := s.fold.text
	for at := 0; ; {
		i := bytes.Index(folded[at:], []byte(s.query))
		if i < 0 {
			return nil
		}
		start := at + i
		end := start + len(s.query)
		at = end
		origStart := int(s.fold.orig[start])
		origEnd := len(s.text)
		if end < len(folded) {
			origEnd = int(s.fold.orig[end])
		}
		if origStart < from {
			continue
		}
		s.result.Hits = append(s.result.Hits, s.hit(block, origStart, origEnd))
		if len(s.result.Hits) == MaxSearchHits {
			s.stopAt(SearchLocator{Spine: s.spine, Block: block, Offset: origEnd})
			return errScanStopped
		}
	}
}

// hit is the match at [start, end) of block's text.
func (s *scanner) hit(block, start, end int) SearchHit {
	from := max(0, start-snippetContext)
	shownEnd := min(end, start+snippetMatch)
	to := min(len(s.text), shownEnd+snippetContext)
	snippet := slices.Clone(s.text[from:to])
	for i, c := range snippet {
		if unicode.IsSpace(c) {
			snippet[i] = ' '
		}
	}
	return SearchHit{
		Locator:    SearchLocator{Spine: s.spine, Block: block, Offset: start},
		Length:     end - start,
		Chapter:    s.titles[s.spine],
		Snippet:    string(snippet),
		MatchStart: start - from,
		MatchEnd:   shownEnd - from,
	}
}

// folder folds text for matching: lower case, accents dropped, curly
// apostrophes and quotes made straight, and every run of white space one
// space. orig maps each byte of the folded text to the index of the
// character of the original it came from.
type folder struct {
	text []byte
	orig []int32
	// space reports that the folded text ends in a space, so the next
	// white space collapses into it.
	space bool
	buf   [utf8.UTFMax]byte
	nfd   []byte
}

func (f *folder) reset() {
	f.text, f.orig, f.space = f.text[:0], f.orig[:0], false
}

func (f *folder) fold(s string) {
	i := 0
	for _, c := range s {
		f.foldRune(c, i)
		i++
	}
}

func (f *folder) foldRunes(rs []rune) {
	for i, c := range rs {
		f.foldRune(c, i)
	}
}

func (f *folder) foldRune(c rune, i int) {
	if unicode.IsSpace(c) {
		if !f.space {
			f.add(' ', i)
			f.space = true
		}
		return
	}
	f.space = false
	switch c {
	case '\u2018', '\u2019', '\u02bc':
		f.add('\'', i)
		return
	case '\u201c', '\u201d':
		f.add('"', i)
		return
	}
	if c < utf8.RuneSelf {
		f.add(unicode.ToLower(c), i)
		return
	}
	n := utf8.EncodeRune(f.buf[:], c)
	f.nfd = norm.NFD.Append(f.nfd[:0], f.buf[:n]...)
	for _, d := range string(f.nfd) {
		if unicode.Is(unicode.Mn, d) {
			continue
		}
		f.add(unicode.ToLower(d), i)
	}
}

func (f *folder) add(c rune, i int) {
	before := len(f.text)
	f.text = utf8.AppendRune(f.text, c)
	for range len(f.text) - before {
		f.orig = append(f.orig, int32(i))
	}
}
