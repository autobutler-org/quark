package epubutil

// cspell:ignore metas idref itemref epubutil itemrefs

import (
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"path"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// tokenSource is what parseOPF and the contents readers read: an
// officezip.Decoder or an xml.Decoder.
type tokenSource interface {
	Token() (xml.Token, error)
}

// parseOPF reads a package document's metadata, manifest, spine and guide
// in one pass. The decoder is strict and expands no entity the document
// declares; the element count and depth are bounded here whatever the
// source, so a sidecar read from a plain reader is bounded too.
func parseOPF(dec tokenSource) (*opf, error) {
	st := &opf{manifest: map[string]manifestItem{}}
	var (
		depth, elements int
		inMetadata      bool
		// field is the metadata element whose text is being gathered,
		// and text that text.
		field *xml.StartElement
		text  strings.Builder
	)
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return st, nil
		}
		if err != nil {
			return nil, partError("the package document", err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			depth++
			elements++
			if depth > maxDepth || elements > maxElements {
				return nil, fmt.Errorf("%w: the package document holds too many elements", ErrTooLarge)
			}
			switch {
			case t.Name.Local == "metadata":
				inMetadata = true
			case inMetadata && field == nil && t.Name.Local != "dc-metadata" && t.Name.Local != "x-metadata":
				// dc-metadata and x-metadata are EPUB 2's legacy wrappers
				// around the fields, not fields.
				if t.Name.Local == "meta" {
					st.metaAttrs(t)
				}
				el := t.Copy()
				field = &el
				text.Reset()
			case inMetadata:
			case t.Name.Local == "item":
				st.manifestItem(t)
			case t.Name.Local == "spine":
				st.tocID = attr(t, "toc")
			case t.Name.Local == "itemref":
				if idref := attr(t, "idref"); idref != "" && len(st.spine) < MaxSpine {
					st.spine = append(st.spine, itemref{idref: idref, linear: attr(t, "linear") != "no"})
				}
			case t.Name.Local == "reference":
				if st.guideCover == "" && strings.EqualFold(attr(t, "type"), "cover") {
					st.guideCover = attr(t, "href")
				}
			}
		case xml.CharData:
			if field == nil {
				break
			}
			limit := MaxFieldBytes
			if field.Name.Local == "description" {
				limit = MaxDescriptionBytes
			}
			if text.Len() < limit {
				text.Write(t[:min(len(t), limit-text.Len())])
			}
		case xml.EndElement:
			depth--
			switch {
			case t.Name.Local == "metadata":
				inMetadata, field = false, nil
			case field != nil && field.Name == t.Name:
				st.element(*field, strings.TrimSpace(text.String()))
				field = nil
			}
		}
	}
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

// hasToken reports whether a space-separated list holds tok.
func hasToken(list, tok string) bool {
	for _, f := range strings.Fields(list) {
		if f == tok {
			return true
		}
	}
	return false
}

// metaAttrs reads an EPUB 2 or Calibre <meta name content>.
func (st *opf) metaAttrs(el xml.StartElement) {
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
func (st *opf) element(el xml.StartElement, text string) {
	switch el.Name.Local {
	case "title":
		if st.meta.Title == "" {
			st.meta.Title, st.titleID = text, attr(el, "id")
		}
	case "creator":
		if len(st.creators) < MaxAuthors {
			st.creators = append(st.creators, opfCreator{id: attr(el, "id"), name: text, fileAs: clip(attr(el, "file-as")), role: attr(el, "role")})
		}
	case "language":
		if st.meta.Language == "" {
			st.meta.Language = Clip(text, MaxLanguageBytes)
		}
	case "publisher":
		if st.meta.Publisher == "" {
			st.meta.Publisher = clip(text)
		}
	case "date":
		// EPUB 2 may give several dates told apart by opf:event; the
		// publication date is the one with no event or event="publication".
		if event := attr(el, "event"); st.meta.Published == "" && (event == "" || event == "publication") {
			st.meta.Published = Clip(text, MaxLanguageBytes)
		}
	case "description":
		if st.meta.Description == "" {
			st.meta.Description = PlainDescription(text, MaxDescriptionBytes)
		}
	case "identifier":
		if text = clip(text); text != "" && len(st.meta.Identifiers) < MaxAuthors {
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
func (st *opf) refine(el xml.StartElement, text string) {
	property := attr(el, "property")
	target := strings.TrimPrefix(attr(el, "refines"), "#")
	switch {
	case property == "belongs-to-collection":
		if len(st.collections) < MaxAuthors {
			st.collections = append(st.collections, opfCollection{id: attr(el, "id"), name: text})
		}
		return
	case property == "rendition:layout" && target == "":
		if text == "pre-paginated" {
			st.layout = LayoutFixed
		}
		return
	case target == "":
		return
	case target == st.titleID && property == "file-as":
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

// manifestItem keeps one manifest item, and notes it when it is the cover
// image or the navigation document.
func (st *opf) manifestItem(el xml.StartElement) {
	href, id := attr(el, "href"), attr(el, "id")
	if href == "" {
		return
	}
	properties := attr(el, "properties")
	if st.coverImage == "" && hasToken(properties, "cover-image") {
		st.coverImage = href
	}
	if st.navHref == "" && hasToken(properties, "nav") {
		st.navHref = href
	}
	if _, seen := st.manifest[id]; id != "" && !seen && len(st.manifest) < MaxSpine {
		st.manifest[id] = manifestItem{href: href, mediaType: attr(el, "media-type"), properties: properties}
	}
}

// finish settles the metadata: authors are the creators whose role is the
// author or unstated, and a series comes from Calibre's metas or else the
// first EPUB 3 collection that is a series.
func (st *opf) finish() Metadata {
	m := st.meta
	m.Title, m.TitleSort = clip(m.Title), clip(m.TitleSort)
	for _, c := range st.creators {
		if c.name != "" && (c.role == "" || c.role == "aut") {
			m.Authors = append(m.Authors, Author{Name: clip(c.name), FileAs: clip(c.fileAs)})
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

// readingOrder resolves the spine's itemrefs to parts the package holds.
func (st *opf) readingOrder(pkg *officezip.Package, opfPath string) []SpineItem {
	spine := make([]SpineItem, 0, len(st.spine))
	for _, ref := range st.spine {
		item, ok := st.manifest[ref.idref]
		if !ok {
			continue
		}
		part, _, ok := resolveHref(opfPath, item.href)
		if !ok {
			continue
		}
		size, ok := pkg.DeclaredSize(part)
		if !ok {
			continue
		}
		spine = append(spine, SpineItem{Part: part, MediaType: clip(item.mediaType), Linear: ref.linear, Size: size})
	}
	return spine
}

// cover finds the cover image: the manifest item with properties
// cover-image, then the item the EPUB 2 cover meta names, then the guide's
// cover reference, which is the image itself or a page showing it. The first
// that names an image the package holds is the cover.
func (st *opf) cover(pkg *officezip.Package, opfPath string) string {
	if part, ok := st.existing(pkg, opfPath, st.coverImage); ok {
		return part
	}
	if item, ok := st.manifest[st.coverID]; ok {
		if part, ok := st.existing(pkg, opfPath, item.href); ok {
			return part
		}
	}
	page, ok := st.existing(pkg, opfPath, st.guideCover)
	if !ok {
		return ""
	}
	if strings.HasPrefix(st.mediaType(opfPath, page), "image/") {
		return page
	}
	return coverOnPage(pkg, page)
}

// existing resolves href against the package document and reports whether
// the package holds the part.
func (st *opf) existing(pkg *officezip.Package, opfPath, href string) (string, bool) {
	if href == "" {
		return "", false
	}
	part, _, ok := resolveHref(opfPath, href)
	return part, ok && pkg.Has(part)
}

// mediaType is the manifest's media type for a part, and else what its
// extension says.
func (st *opf) mediaType(opfPath, part string) string {
	for _, item := range st.manifest {
		if p, _, ok := resolveHref(opfPath, item.href); ok && strings.EqualFold(p, part) {
			return item.mediaType
		}
	}
	switch strings.ToLower(path.Ext(part)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	case ".svg":
		return "image/svg+xml"
	}
	return ""
}

// coverOnPage is the first image a cover page shows, an <img src> or an SVG
// <image href>, when the package holds it.
func coverOnPage(pkg *officezip.Package, page string) string {
	dec, err := pkg.XML(page)
	if err != nil {
		return ""
	}
	defer func() { _ = dec.Close() }()
	for {
		tok, err := dec.Token()
		if err != nil {
			return ""
		}
		el, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		src := ""
		switch el.Name.Local {
		case "img":
			src = attr(el, "src")
		case "image":
			src = attr(el, "href")
		default:
			continue
		}
		if part, _, ok := resolveHref(page, src); ok && pkg.Has(part) {
			return part
		}
		return ""
	}
}

// resolveHref resolves an href against the part that holds it into a part
// name and a fragment. An href with a URL scheme, or one that climbs out of
// the package after percent-decoding, resolves to nothing; an href that is
// only a fragment is the part itself.
func resolveHref(base, href string) (part, fragment string, ok bool) {
	href, fragment, _ = strings.Cut(href, "#")
	href, _, _ = strings.Cut(href, "?")
	if i := strings.IndexAny(href, ":/"); i >= 0 && href[i] == ':' {
		return "", "", false
	}
	fragment = clip(fragment)
	if href == "" {
		return base, fragment, base != ""
	}
	part, ok = officezip.ResolveTarget(base, href)
	return part, fragment, ok
}
