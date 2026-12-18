package fb2util

import "github.com/autobutler-org/quark/pkg/util/epubutil"

// MediaTypeFB2 is the media type recorded on FictionBook spine items.
const MediaTypeFB2 = "application/x-fictionbook+xml"

// Book is what a FictionBook (FB2) says about itself, short of its chapter
// text and picture bytes.
type Book struct {
	// Metadata is what <title-info>, <publish-info> and <document-info>
	// say about the book, clipped to the same bounds epubutil uses.
	Metadata epubutil.Metadata
	// Spine is the reading order: body preamble (if any), each section
	// with direct content or a title, and any <body name="notes"> body
	// marked Linear=false.
	Spine []epubutil.SpineItem
	// Contents is the table of contents built from nested <section>
	// elements and their <title> elements.
	Contents []epubutil.ContentsEntry
	// Cover is the <binary> id of the cover picture named by <coverpage>,
	// "" when the book names none that exists as a raster picture.
	Cover string
	// Images are the <binary> elements with a raster image media type,
	// sorted by id: what [OpenImage] serves.
	Images []epubutil.Image

	// chapters is parallel to Spine and tells WriteChapter which body or
	// section to stream for each spine index.
	chapters []chapterSpec
	// anchors maps an element id (section, paragraph, note, etc.) to the
	// spine index that holds it, for resolving internal links and notes.
	anchors map[string]int
	// noteIDs records the ids of <section id="..."> elements inside a
	// <body name="notes"> body.
	noteIDs map[string]bool
	// zipEntry is the .fb2 entry name when the book was opened from a
	// .fb2.zip or .fbz archive, empty for a plain .fb2 file.
	zipEntry string
}

// Image returns the raster picture with the given binary id (matched ignoring
// case, as epubutil.Book.Image matches part names) and whether it exists.
func (b *Book) Image(part string) (epubutil.Image, bool) {
	if b == nil {
		return epubutil.Image{}, false
	}
	for _, img := range b.Images {
		if eqFold(img.Part, part) {
			return img, true
		}
	}
	return epubutil.Image{}, false
}

// chapterKind says what part of the FB2 XML a spine item streams.
type chapterKind uint8

const (
	chapterBodyPreamble chapterKind = iota
	chapterSection
	chapterNotes
)

// chapterSpec locates one spine item inside the FB2 document.
type chapterSpec struct {
	kind       chapterKind
	bodyIndex  int
	sectionSeq int
	level      int
}
