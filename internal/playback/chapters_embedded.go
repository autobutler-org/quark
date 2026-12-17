package playback

// cspell:ignore trak's chpl ebml EBML

import (
	"bytes"
	"errors"
	"fmt"
	"io"
)

// EmbeddedChapterReader reads the chapters a video file carries inside it,
// rather than in a chapter file beside it. GET /playback/chapters asks it only
// when the video has no chapter file the caller can read, so a sidecar always
// wins.
//
// ContainerChapters is the implementation today: small bounded readers in
// this package. It stands in for the track and chapter inventory sprocket
// does not give yet (autobutler-org/sprocket#55). Once sprocket exposes
// chapters and the pin in go.mod moves, an implementation over sprocket
// replaces ContainerChapters in NewRouter, and nothing that calls this
// interface changes.
type EmbeddedChapterReader interface {
	// ReadEmbeddedChapters returns the chapters of the video in src, size
	// bytes long, in start order. A file that carries none, or that is not a
	// container the reader knows, gives an empty list. One whose chapters
	// cannot be read within the reader's bounds is ErrInvalidChapters; any
	// other error is the file failing to read.
	ReadEmbeddedChapters(src io.ReaderAt, size int64) ([]Chapter, error)
}

// ContainerChapters reads the chapters inside MP4 and Matroska files with no
// external program: an MP4's QuickTime chapter text track (the track a
// trak's tref/chap names) or else its Nero chapter list (moov/udta/chpl), and
// a Matroska or WebM file's Chapters element, chosen by the same rules as
// Matroska chapter XML.
//
// It reads at offsets, never the whole file: box and element headers, then
// only the chapter boxes and elements, each held to the bounds below and the
// whole read to maxEmbeddedReadBytes. A 4 GiB film costs megabytes, and a
// truncated or hostile file is ErrInvalidChapters.
type ContainerChapters struct{}

// maxEmbeddedReadBytes bounds how much of a video one read of its chapters
// reads in all: every header, table and title.
const maxEmbeddedReadBytes = 4 << 20

// maxContainerElements bounds how many boxes or elements one read visits, so
// a file of empty boxes cannot spin a walk.
const maxContainerElements = 1 << 16

// maxTextSampleBytes bounds how much of one chapter text sample is read. A
// title is at most maxChapterTitleBytes once decoded; UTF-16 doubles it.
const maxTextSampleBytes = 4 * maxChapterTitleBytes

// maxChapterMs is the latest a chapter may start, maxChapterHours as
// milliseconds.
const maxChapterMs = maxChapterHours * 3600 * 1000

// ebmlMagic opens every Matroska and WebM file: the EBML header's ID.
var ebmlMagic = []byte{0x1A, 0x45, 0xDF, 0xA3}

// mp4FirstBoxes are the box types an MP4 or QuickTime file can open with.
var mp4FirstBoxes = map[string]bool{"ftyp": true, "moov": true, "mdat": true, "wide": true, "free": true, "skip": true}

// ReadEmbeddedChapters implements EmbeddedChapterReader.
func (ContainerChapters) ReadEmbeddedChapters(src io.ReaderAt, size int64) ([]Chapter, error) {
	r := &containerReader{src: src, size: size, budget: maxEmbeddedReadBytes}
	if size < 8 {
		return []Chapter{}, nil
	}
	head, err := r.read(0, 8)
	if err != nil {
		return nil, err
	}
	var chapters []Chapter
	switch {
	case bytes.Equal(head[:4], ebmlMagic):
		chapters, err = r.matroskaChapters()
	case mp4FirstBoxes[string(head[4:8])]:
		chapters, err = r.mp4Chapters()
	default:
		return []Chapter{}, nil
	}
	if err != nil {
		return nil, err
	}
	return finishChapters(chapters)
}

// containerReader reads one video at offsets, counting every byte against
// its budget and every box or element against maxContainerElements.
type containerReader struct {
	src    io.ReaderAt
	size   int64
	budget int64
	visits int
}

// invalid is ErrInvalidChapters saying what was wrong.
func invalid(what string) error {
	return fmt.Errorf("%w: %s", ErrInvalidChapters, what)
}

// read reads n bytes at off. A read past the file's end or over the budget is
// ErrInvalidChapters; a file that ends early (truncated since Stat) is too.
func (r *containerReader) read(off, n int64) ([]byte, error) {
	if n < 0 || off < 0 || off > r.size || n > r.size-off {
		return nil, invalid("read past the end of the file")
	}
	if n > r.budget {
		return nil, invalid("read budget spent")
	}
	r.budget -= n
	b := make([]byte, n)
	got, err := r.src.ReadAt(b, off)
	if got == len(b) {
		return b, nil
	}
	if err == nil || errors.Is(err, io.EOF) {
		return nil, invalid("file ends early")
	}
	return nil, err
}

// isInvalid reports whether err is the file's chapters failing to read,
// rather than the file itself.
func isInvalid(err error) bool {
	return errors.Is(err, ErrInvalidChapters)
}

// orInvalid is err, or ErrInvalidChapters saying what when err is nil.
func orInvalid(err error, what string) error {
	if err != nil {
		return err
	}
	return invalid(what)
}

// visit counts one box or element, refusing one past maxContainerElements.
func (r *containerReader) visit() error {
	r.visits++
	if r.visits > maxContainerElements {
		return invalid("too many boxes")
	}
	return nil
}

// unitsToMs converts units of a timescale with scale units a second into
// milliseconds, false past maxChapterMs or for a zero scale. scale fits in
// 32 bits, so nothing here overflows.
func unitsToMs(units, scale uint64) (int64, bool) {
	if scale == 0 || units/scale > maxChapterMs/1000 {
		return 0, false
	}
	ms := units/scale*1000 + units%scale*1000/scale
	return int64(ms), ms <= maxChapterMs
}
