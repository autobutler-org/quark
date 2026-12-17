package epubutil

// cspell:ignore epubutil idref itemref metas reflowable

// Book is what an EPUB says about itself, short of its chapter text.
type Book struct {
	// Package is the part name of the OPF package document.
	Package  string
	Metadata Metadata
	// Spine is the reading order. An itemref whose manifest item is
	// missing, escapes the package, or names a part the package does not
	// hold is left out.
	Spine []SpineItem
	// Contents is the table of contents, from the EPUB 3 navigation
	// document or else the EPUB 2 NCX; empty when neither can be read.
	Contents []ContentsEntry
	// Cover is the part name of the cover image, "" when the book names
	// none the package holds.
	Cover string
	// Images are the pictures the manifest lists with a raster media type
	// and the package holds, sorted by part name: what [OpenImage] serves.
	Images []Image
	Layout Layout
	// Protected reports DRM: META-INF/encryption.xml encrypts something
	// other than an obfuscated font, or META-INF/rights.xml is present.
	Protected bool
}

// Metadata is what an OPF package document says about its book. Every
// string is cleaned with [Clip] and capped: a field at [MaxFieldBytes], the
// language and date at [MaxLanguageBytes], the description at
// [MaxDescriptionBytes].
type Metadata struct {
	Title string
	// TitleSort is the title's own sort form (EPUB 3 file-as, or
	// calibre:title_sort), "" when the book gives none.
	TitleSort string
	// Authors are the creators whose role is the author or unstated, at
	// most [MaxAuthors].
	Authors []Author
	// Series and SeriesIndex come from Calibre's calibre:series metas, or
	// else the first EPUB 3 belongs-to-collection that is a series. A
	// SeriesIndex of 0 is no place given.
	Series      string
	SeriesIndex float64
	// Language is the first dc:language, a BCP 47 tag.
	Language  string
	Publisher string
	// Published is the publication date as the book writes it: "2001" or
	// "2001-07-01".
	Published string
	// Description is plain text, any markup the book gave it dropped by
	// [PlainDescription], paragraphs apart by a blank line.
	Description string
	// Identifiers are the dc:identifiers, an EPUB 2 opf:scheme prefixed
	// in lowercase ("isbn:9780…"), at most [MaxAuthors].
	Identifiers []string
}

// Author is one of a book's authors.
type Author struct {
	// Name is the name as the book gives it: "Herman Melville".
	Name string
	// FileAs is the book's sort form of the name, "Melville, Herman", or ""
	// when it gives none.
	FileAs string
}

// SpineItem is one part of the reading order.
type SpineItem struct {
	// Part is the part name inside the package.
	Part      string
	MediaType string
	// Linear is false for an itemref marked linear="no": a part read only
	// when something links to it.
	Linear bool
	// Size is the uncompressed size the zip directory declares. It is the
	// entry's own number; a read is still capped.
	Size int64
}

// ContentsEntry is one entry of the table of contents.
type ContentsEntry struct {
	Title string
	// Spine is the index into [Book.Spine] of the part the entry points
	// at, or -1 when it points at nothing in the reading order (a heading
	// with no link, or a link that escapes the package).
	Spine int
	// Fragment is the target's fragment identifier, without the "#".
	Fragment string
	Children []ContentsEntry
}

// Layout is how a book's pages are laid out.
type Layout string

// The layouts.
const (
	// LayoutReflowable is text that flows to fit the screen.
	LayoutReflowable Layout = "reflowable"
	// LayoutFixed is a fixed-layout book (rendition:layout pre-paginated):
	// each part is one page of a set size.
	LayoutFixed Layout = "fixed"
)

// manifestItem is one item of the OPF manifest.
type manifestItem struct {
	href, mediaType, properties string
}

// itemref is one itemref of the OPF spine.
type itemref struct {
	idref  string
	linear bool
}

// opfCreator is one dc:creator and what refines it.
type opfCreator struct {
	id, name, fileAs, role string
}

// opfCollection is one belongs-to-collection meta.
type opfCollection struct {
	id, name, kind, position string
}

// opf is what one pass over a package document gathers.
type opf struct {
	meta     Metadata
	titleID  string
	creators []opfCreator
	// collections is EPUB 3 belongs-to-collection metas, with their
	// refinements.
	collections []opfCollection
	// manifest is the manifest items by id.
	manifest map[string]manifestItem
	// coverImage is the href of the first item with properties
	// cover-image, coverID the EPUB 2 <meta name="cover"> content, and
	// guideCover the guide's cover reference.
	coverImage, coverID, guideCover string
	// navHref is the href of the item with properties nav, and tocID the
	// spine's toc attribute, the NCX's id.
	navHref, tocID string
	spine          []itemref
	layout         Layout
}

// navNode is one table of contents entry while it is being read.
type navNode struct {
	title    string
	href     string
	children []*navNode
	// labeled is set once the entry's title element has been read, so a
	// second <a> or <span> in the same <li> is not its title.
	labeled bool
}

// tocBuilder grows a table of contents tree as entries open and close,
// leaving out what is past maxContents or nested deeper than
// maxContentsDepth.
type tocBuilder struct {
	roots []*navNode
	// open is the entries open around the current token; a nil is one
	// left out, so that its children are left out too.
	open  []*navNode
	count int
}
