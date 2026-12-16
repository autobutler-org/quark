package epubutil

// cspell:ignore ncx navpoint epubutil

import (
	"encoding/xml"
	"errors"
	"io"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// contents reads the table of contents: the EPUB 3 navigation document's
// toc nav, or else the EPUB 2 NCX the spine names (or the first the manifest
// holds). One that cannot be read, or holds no entries, is passed over.
func (st *opf) contents(pkg *officezip.Package, opfPath string, spine []SpineItem) []ContentsEntry {
	index := make(map[string]int, len(spine))
	for i, item := range spine {
		if _, seen := index[strings.ToLower(item.Part)]; !seen {
			index[strings.ToLower(item.Part)] = i
		}
	}
	if part, _, ok := resolveHref(opfPath, st.navHref); ok && st.navHref != "" {
		if entries := readContents(pkg, part, index, readNav); len(entries) > 0 {
			return entries
		}
	}
	ncx, ok := st.manifest[st.tocID]
	if !ok || ncx.mediaType != ncxMediaType {
		ncx = manifestItem{}
		for _, item := range st.manifest {
			if item.mediaType == ncxMediaType && (ncx.href == "" || item.href < ncx.href) {
				ncx = item
			}
		}
	}
	if part, _, ok := resolveHref(opfPath, ncx.href); ok && ncx.href != "" {
		return readContents(pkg, part, index, readNCX)
	}
	return nil
}

// readContents reads one contents part with read and resolves each entry's
// href against the part. A part that fails partway yields nothing rather
// than a table cut short.
func readContents(pkg *officezip.Package, part string, index map[string]int, read func(tokenSource, *tocBuilder) error) []ContentsEntry {
	dec, err := pkg.XML(part)
	if err != nil {
		return nil
	}
	defer func() { _ = dec.Close() }()
	var b tocBuilder
	if err := read(dec, &b); err != nil {
		return nil
	}
	return resolveNodes(b.roots, part, index)
}

// resolveNodes turns the read entries into ContentsEntry values. An entry
// with neither a title nor children is dropped.
func resolveNodes(nodes []*navNode, part string, index map[string]int) []ContentsEntry {
	var out []ContentsEntry
	for _, n := range nodes {
		e := ContentsEntry{Title: clip(n.title), Spine: -1, Children: resolveNodes(n.children, part, index)}
		if e.Title == "" && len(e.Children) == 0 {
			continue
		}
		if target, fragment, ok := resolveHref(part, n.href); ok && n.href != "" {
			if i, inSpine := index[strings.ToLower(target)]; inSpine {
				e.Spine, e.Fragment = i, fragment
			}
		}
		out = append(out, e)
	}
	return out
}

// readNav reads the <nav epub:type="toc"> of an EPUB 3 navigation document.
// Each <li> is an entry; its first <a> or <span> is its title, and the <a>'s
// href its target. An <li> inside another is its child, whatever lists sit
// between them.
func readNav(dec tokenSource, b *tocBuilder) error {
	// navDepth is how deep inside the toc nav the token is, 0 outside it.
	// label is the entry whose title is being read, and labelDepth how deep
	// inside its <a> or <span> the token is.
	var (
		navDepth, labelDepth int
		label                *navNode
	)
	for {
		tok, err := dec.Token()
		if err != nil {
			return eofIsDone(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if navDepth == 0 {
				if t.Name.Local == "nav" && hasToken(attr(t, "type"), "toc") {
					navDepth = 1
				}
				continue
			}
			navDepth++
			switch {
			case label != nil:
				labelDepth++
			case t.Name.Local == "li":
				b.enter()
			case t.Name.Local == "a" || t.Name.Local == "span":
				if n := b.current(); n != nil && !n.labeled {
					label, labelDepth, n.labeled = n, 1, true
					if t.Name.Local == "a" {
						n.href = attr(t, "href")
					}
				}
			}
		case xml.CharData:
			if label != nil && len(label.title) < MaxFieldBytes {
				label.title += string(t[:min(len(t), MaxFieldBytes-len(label.title))])
			}
		case xml.EndElement:
			if navDepth == 0 {
				continue
			}
			navDepth--
			switch {
			case navDepth == 0:
				return nil
			case label != nil:
				if labelDepth--; labelDepth == 0 {
					label = nil
				}
			case t.Name.Local == "li":
				b.leave()
			}
		}
	}
}

// readNCX reads the navMap of an EPUB 2 NCX: each <navPoint> is an entry,
// its <navLabel><text> its title and its <content src> its target.
func readNCX(dec tokenSource, b *tocBuilder) error {
	// inMap is inside <navMap>; text is inside a <text> of the current
	// entry's <navLabel>.
	var inMap, inLabel, text bool
	for {
		tok, err := dec.Token()
		if err != nil {
			return eofIsDone(err)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch {
			case t.Name.Local == "navMap":
				inMap = true
			case !inMap:
			case t.Name.Local == "navPoint":
				b.enter()
			case t.Name.Local == "navLabel":
				inLabel = true
			case t.Name.Local == "text" && inLabel:
				text = true
			case t.Name.Local == "content":
				if n := b.current(); n != nil && n.href == "" {
					n.href = attr(t, "src")
				}
			}
		case xml.CharData:
			if n := b.current(); text && n != nil && len(n.title) < MaxFieldBytes {
				n.title += string(t[:min(len(t), MaxFieldBytes-len(n.title))])
			}
		case xml.EndElement:
			switch t.Name.Local {
			case "navMap":
				return nil
			case "navPoint":
				if inMap {
					b.leave()
				}
			case "navLabel":
				inLabel = false
			case "text":
				text = false
			}
		}
	}
}

// eofIsDone is nil for the end of the part, which ends a reader early but
// well, and err otherwise.
func eofIsDone(err error) error {
	if errors.Is(err, io.EOF) {
		return nil
	}
	return err
}

// enter opens an entry as a child of the innermost open one. One past
// MaxContents, nested deeper than MaxContentsDepth, or inside one left out
// is left out.
func (b *tocBuilder) enter() {
	parent := b.current()
	var n *navNode
	switch {
	case b.count >= MaxContents || len(b.open) >= MaxContentsDepth:
	case len(b.open) == 0:
		n = &navNode{}
		b.roots = append(b.roots, n)
	case parent != nil:
		n = &navNode{}
		parent.children = append(parent.children, n)
	}
	if n != nil {
		b.count++
	}
	b.open = append(b.open, n)
}

// leave closes the innermost open entry.
func (b *tocBuilder) leave() {
	if len(b.open) > 0 {
		b.open = b.open[:len(b.open)-1]
	}
}

// current is the innermost open entry, nil when there is none or it was
// left out.
func (b *tocBuilder) current() *navNode {
	if len(b.open) == 0 {
		return nil
	}
	return b.open[len(b.open)-1]
}
