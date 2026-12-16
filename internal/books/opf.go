package books

// cspell:ignore rootfile rootfiles metas oebps

import (
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// Bounds on reading an OPF package document, a sidecar or an EPUB's own.
const (
	// opfMaxBytes bounds the package document.
	opfMaxBytes = 4 << 20
	// opfMaxElements bounds the elements read from it.
	opfMaxElements = 50_000
	// opfMaxDepth bounds how deeply its elements nest.
	opfMaxDepth = 64
	// epubMaxEntries bounds an EPUB's zip entries.
	epubMaxEntries = 10_000
	// epubMaxUnpacked bounds what one metadata read unpacks from an EPUB.
	epubMaxUnpacked = 16 << 20
)

// errOPF is a package document this reader cannot use.
var errOPF = errors.New("books: unreadable package document")

// opfMeta is what an OPF package document says about its book.
type opfMeta struct {
	Title, TitleSort string
	Authors          []Author
	Series           string
	SeriesIndex      float64
	Language         string
	Publisher        string
	Published        string
	Description      string
	Identifiers      []string
	// Cover is the cover image's href, resolved against the package
	// document by the caller.
	Cover string
}

// opfCreator is one dc:creator and what refines it.
type opfCreator struct {
	id, name, fileAs, role string
}

// opfState gathers fields while the package document streams past.
type opfState struct {
	meta     opfMeta
	titleID  string
	creators []opfCreator
	// collections is EPUB 3 belongs-to-collection metas by id, with their
	// refinements.
	collections []opfCollection
	coverID     string
	coverItem   string
	coverByID   map[string]string
}

// opfCollection is one belongs-to-collection meta.
type opfCollection struct {
	id, name, kind, position string
}

// tokenSource is what parseOPF reads: an officezip.Decoder or an
// xml.Decoder.
type tokenSource interface {
	Token() (xml.Token, error)
}

// readOPF parses a package document from r, at most opfMaxBytes long.
func readOPF(r io.Reader) (opfMeta, error) {
	limited := &io.LimitedReader{R: r, N: opfMaxBytes + 1}
	dec := xml.NewDecoder(limited)
	meta, err := parseOPF(dec)
	if limited.N <= 0 {
		return opfMeta{}, fmt.Errorf("%w: larger than %d bytes", errOPF, opfMaxBytes)
	}
	return meta, err
}

// parseOPF reads the metadata and manifest of a package document. The
// decoder is strict and expands no entity the document declares; the
// element count and depth are bounded here whatever the source.
func parseOPF(dec tokenSource) (opfMeta, error) {
	st := opfState{coverByID: map[string]string{}}
	var (
		depth, elements int
		inMetadata      bool
		// field is the element whose text is being gathered, and text
		// that text.
		field *xml.StartElement
		text  strings.Builder
	)
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return opfMeta{}, fmt.Errorf("%w: %v", errOPF, err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			depth++
			elements++
			if depth > opfMaxDepth || elements > opfMaxElements {
				return opfMeta{}, fmt.Errorf("%w: too many elements", errOPF)
			}
			switch {
			case t.Name.Local == "metadata":
				inMetadata = true
			case t.Name.Local == "item":
				st.manifestItem(t)
			case t.Name.Local == "dc-metadata" || t.Name.Local == "x-metadata":
				// EPUB 2's legacy wrappers around the metadata fields.
			case inMetadata && field == nil:
				if t.Name.Local == "meta" {
					st.metaAttrs(t)
				}
				el := t.Copy()
				field = &el
				text.Reset()
			}
		case xml.CharData:
			if field == nil {
				break
			}
			limit := maxFieldBytes
			if field.Name.Local == "description" {
				limit = maxDescriptionBytes
			}
			if text.Len() < limit {
				text.Write(t[:min(len(t), limit-text.Len())])
			}
		case xml.EndElement:
			depth--
			switch {
			case t.Name.Local == "metadata":
				inMetadata = false
			case t.Name.Local == "manifest":
				return st.finish(), nil
			case field != nil && field.Name == t.Name:
				st.element(*field, strings.TrimSpace(text.String()))
				field = nil
			}
		}
	}
	return st.finish(), nil
}

// attr is the value of the attribute named local, in any namespace.
func attr(el xml.StartElement, local string) string {
	for _, a := range el.Attr {
		if a.Name.Local == local {
			return a.Value
		}
	}
	return ""
}

// metaAttrs reads an EPUB 2 or Calibre <meta name content>.
func (st *opfState) metaAttrs(el xml.StartElement) {
	content := clip(attr(el, "content"))
	switch attr(el, "name") {
	case "cover":
		st.coverID = content
	case "calibre:series":
		st.meta.Series = content
	case "calibre:series_index":
		st.meta.SeriesIndex = seriesIndex(content)
	case "calibre:title_sort":
		st.meta.TitleSort = content
	}
}

// element takes one metadata element's text.
func (st *opfState) element(el xml.StartElement, text string) {
	switch el.Name.Local {
	case "title":
		if st.meta.Title == "" {
			st.meta.Title, st.titleID = text, attr(el, "id")
		}
	case "creator":
		if len(st.creators) < maxAuthors {
			st.creators = append(st.creators, opfCreator{id: attr(el, "id"), name: text, fileAs: clip(attr(el, "file-as")), role: attr(el, "role")})
		}
	case "language":
		if st.meta.Language == "" {
			st.meta.Language = clipTo(text, maxLanguageBytes)
		}
	case "publisher":
		if st.meta.Publisher == "" {
			st.meta.Publisher = clip(text)
		}
	case "date":
		// EPUB 2 may give several dates told apart by opf:event; the
		// publication date is the one with no event or event="publication".
		if event := attr(el, "event"); st.meta.Published == "" && (event == "" || event == "publication") {
			st.meta.Published = clipTo(text, maxLanguageBytes)
		}
	case "description":
		if st.meta.Description == "" {
			st.meta.Description = clipTo(text, maxDescriptionBytes)
		}
	case "identifier":
		if text = clip(text); text != "" && len(st.meta.Identifiers) < maxAuthors {
			if scheme := attr(el, "scheme"); scheme != "" && !strings.Contains(text, ":") {
				text = clip(strings.ToLower(scheme) + ":" + text)
			}
			st.meta.Identifiers = append(st.meta.Identifiers, text)
		}
	case "meta":
		st.refine(el, text)
	}
}

// refine applies an EPUB 3 <meta property refines>.
func (st *opfState) refine(el xml.StartElement, text string) {
	property := attr(el, "property")
	target := strings.TrimPrefix(attr(el, "refines"), "#")
	if property == "belongs-to-collection" {
		if len(st.collections) < maxAuthors {
			st.collections = append(st.collections, opfCollection{id: attr(el, "id"), name: text})
		}
		return
	}
	if target == "" {
		return
	}
	if target == st.titleID && property == "file-as" {
		st.meta.TitleSort = text
	}
	for i := range st.creators {
		if st.creators[i].id != target {
			continue
		}
		switch property {
		case "file-as":
			st.creators[i].fileAs = text
		case "role":
			st.creators[i].role = text
		}
	}
	for i := range st.collections {
		if st.collections[i].id != target {
			continue
		}
		switch property {
		case "collection-type":
			st.collections[i].kind = text
		case "group-position":
			st.collections[i].position = text
		}
	}
}

// manifestItem notes an item that may be the cover image.
func (st *opfState) manifestItem(el xml.StartElement) {
	href := attr(el, "href")
	if href == "" || st.coverItem != "" {
		return
	}
	if strings.Contains(" "+attr(el, "properties")+" ", " cover-image ") {
		st.coverItem = href
	} else if id := attr(el, "id"); id != "" && len(st.coverByID) < opfMaxElements {
		st.coverByID[id] = href
	}
}

// finish settles what was gathered: authors are the creators whose role is
// the author or unstated, and a series comes from Calibre's metas or else
// the first EPUB 3 collection that is a series.
func (st *opfState) finish() opfMeta {
	m := st.meta
	m.Title, m.TitleSort = clip(m.Title), clip(m.TitleSort)
	for _, c := range st.creators {
		if c.name != "" && (c.role == "" || c.role == "aut") {
			m.Authors = append(m.Authors, Author{Name: clip(c.name), SortName: clip(c.fileAs)})
		}
	}
	if m.Series == "" {
		for _, c := range st.collections {
			if c.name != "" && (c.kind == "" || c.kind == "series") {
				m.Series, m.SeriesIndex = clip(c.name), seriesIndex(c.position)
				break
			}
		}
	}
	m.Cover = st.coverItem
	if m.Cover == "" && st.coverID != "" {
		m.Cover = st.coverByID[st.coverID]
	}
	return m
}

// seriesIndex reads a series position, 0 when it is not a number.
func seriesIndex(s string) float64 {
	f, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil || f < 0 || f > 1e6 {
		return 0
	}
	return f
}

// xContainer is an EPUB's META-INF/container.xml.
type xContainer struct {
	Rootfiles []struct {
		FullPath  string `xml:"full-path,attr"`
		MediaType string `xml:"media-type,attr"`
	} `xml:"rootfiles>rootfile"`
}

// epubLimits are the officezip bounds for reading an EPUB's metadata.
var epubLimits = officezip.Limits{
	MaxEntries:    epubMaxEntries,
	MaxPartBytes:  opfMaxBytes,
	MaxTotalBytes: epubMaxUnpacked,
	MaxElements:   opfMaxElements,
	MaxDepth:      opfMaxDepth,
}

// readEPUBMeta reads the package document named by an EPUB's
// container.xml. The cover comes back as a part name inside the package.
func readEPUBMeta(src io.ReaderAt, size int64) (opfMeta, error) {
	pkg, err := officezip.Open(src, size, epubLimits)
	if err != nil {
		return opfMeta{}, err
	}
	var container xContainer
	dec, err := pkg.XML("META-INF/container.xml")
	if err != nil {
		return opfMeta{}, err
	}
	err = dec.Decode(&container)
	_ = dec.Close()
	if err != nil {
		return opfMeta{}, fmt.Errorf("%w: container.xml: %v", errOPF, err)
	}
	opfPath := ""
	for _, rf := range container.Rootfiles {
		if rf.MediaType == "application/oebps-package+xml" || opfPath == "" {
			if p, ok := officezip.ResolveTarget("", rf.FullPath); ok {
				opfPath = p
			}
		}
	}
	if opfPath == "" {
		return opfMeta{}, fmt.Errorf("%w: container.xml names no package document", errOPF)
	}
	dec, err = pkg.XML(opfPath)
	if err != nil {
		return opfMeta{}, err
	}
	meta, err := parseOPF(dec)
	_ = dec.Close()
	if err != nil {
		return opfMeta{}, err
	}
	if part, ok := officezip.ResolveTarget(opfPath, meta.Cover); ok && meta.Cover != "" && pkg.Has(part) {
		meta.Cover = part
	} else {
		meta.Cover = ""
	}
	return meta, nil
}
