package feeds

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"html"
	"net/url"
	"strconv"
	"strings"

	xhtml "golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

const maxSanitizeDepth = 128

type entryImage struct {
	Key         string
	OriginalURL string
}

var droppedSubtreeTags = map[string]bool{
	"applet":   true,
	"base":     true,
	"button":   true,
	"embed":    true,
	"form":     true,
	"head":     true,
	"iframe":   true,
	"input":    true,
	"link":     true,
	"math":     true,
	"meta":     true,
	"noscript": true,
	"object":   true,
	"script":   true,
	"select":   true,
	"style":    true,
	"svg":      true,
	"template": true,
	"textarea": true,
	"title":    true,
}

var allowedHTMLTags = map[string]bool{
	"a":          true,
	"abbr":       true,
	"b":          true,
	"blockquote": true,
	"br":         true,
	"caption":    true,
	"cite":       true,
	"code":       true,
	"dd":         true,
	"del":        true,
	"details":    true,
	"div":        true,
	"dl":         true,
	"dt":         true,
	"em":         true,
	"figcaption": true,
	"figure":     true,
	"h1":         true,
	"h2":         true,
	"h3":         true,
	"h4":         true,
	"h5":         true,
	"h6":         true,
	"hr":         true,
	"i":          true,
	"img":        true,
	"ins":        true,
	"li":         true,
	"mark":       true,
	"ol":         true,
	"p":          true,
	"pre":        true,
	"q":          true,
	"s":          true,
	"small":      true,
	"span":       true,
	"strong":     true,
	"sub":        true,
	"summary":    true,
	"sup":        true,
	"table":      true,
	"tbody":      true,
	"td":         true,
	"tfoot":      true,
	"th":         true,
	"thead":      true,
	"time":       true,
	"tr":         true,
	"u":          true,
	"ul":         true,
}

var voidAllowedTags = map[string]bool{
	"br":  true,
	"hr":  true,
	"img": true,
}

// sanitizeEntryHTML cleans feed entry content on ingest using an HTML allowlist
// and rewrites remote <img> tags to proxy keys without raw third-party src
// attributes. Plain-text inputs are escaped into safe paragraph HTML.
func sanitizeEntryHTML(raw string, isHTML bool, baseURL *url.URL) (string, []entryImage) {
	if strings.TrimSpace(raw) == "" {
		return "", nil
	}
	if !isHTML {
		return sanitizePlainText(raw), nil
	}

	ctxNode := &xhtml.Node{
		Type:     xhtml.ElementNode,
		DataAtom: atom.Div,
		Data:     "div",
	}
	nodes, err := xhtml.ParseFragment(strings.NewReader(raw), ctxNode)
	if err != nil {
		return sanitizePlainText(raw), nil
	}

	s := &htmlSanitizer{
		baseURL:    baseURL,
		seenImages: map[string]bool{},
	}
	var out bytes.Buffer
	for _, n := range nodes {
		for _, clean := range s.cleanNode(n, 0) {
			if err := xhtml.Render(&out, clean); err != nil {
				return sanitizePlainText(raw), nil
			}
		}
	}
	return strings.TrimSpace(out.String()), s.images
}

func sanitizePlainText(raw string) string {
	norm := strings.ReplaceAll(raw, "\r\n", "\n")
	norm = strings.ReplaceAll(norm, "\r", "\n")
	norm = strings.TrimSpace(norm)
	if norm == "" {
		return ""
	}
	lines := strings.Split(norm, "\n")
	var paras []string
	var cur []string
	flush := func() {
		if len(cur) == 0 {
			return
		}
		paras = append(paras, "<p>"+strings.Join(cur, "<br/>")+"</p>")
		cur = nil
	}
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			flush()
			continue
		}
		cur = append(cur, html.EscapeString(trimmed))
	}
	flush()
	return strings.Join(paras, "")
}

type htmlSanitizer struct {
	baseURL    *url.URL
	images     []entryImage
	seenImages map[string]bool
}

func (s *htmlSanitizer) cleanNode(n *xhtml.Node, depth int) []*xhtml.Node {
	if n == nil || depth > maxSanitizeDepth {
		return nil
	}
	switch n.Type {
	case xhtml.TextNode:
		return []*xhtml.Node{{Type: xhtml.TextNode, Data: n.Data}}
	case xhtml.ElementNode:
		tag := strings.ToLower(n.Data)
		if droppedSubtreeTags[tag] {
			return nil
		}
		if !allowedHTMLTags[tag] {
			return s.cleanChildren(n, depth+1)
		}
		if tag == "img" {
			return s.cleanImg(n)
		}
		if tag == "a" {
			return s.cleanAnchor(n, depth)
		}
		attrs := cleanElementAttrs(tag, n.Attr, s.baseURL)
		elem := &xhtml.Node{
			Type:     xhtml.ElementNode,
			DataAtom: atom.Lookup([]byte(tag)),
			Data:     tag,
			Attr:     attrs,
		}
		if !voidAllowedTags[tag] {
			for _, child := range s.cleanChildren(n, depth+1) {
				elem.AppendChild(child)
			}
		}
		return []*xhtml.Node{elem}
	default:
		return nil
	}
}

func (s *htmlSanitizer) cleanChildren(n *xhtml.Node, depth int) []*xhtml.Node {
	var out []*xhtml.Node
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		out = append(out, s.cleanNode(c, depth)...)
	}
	return out
}

func (s *htmlSanitizer) cleanAnchor(n *xhtml.Node, depth int) []*xhtml.Node {
	rawHref, hasHref := findAttr(n.Attr, "href")
	safeHref := ""
	if hasHref {
		safeHref = resolveEntryLink(s.baseURL, rawHref, true)
	}
	if safeHref == "" {
		return s.cleanChildren(n, depth+1)
	}
	attrs := []xhtml.Attribute{
		{Key: "href", Val: safeHref},
		{Key: "rel", Val: "noopener noreferrer"},
	}
	if title, ok := findAttr(n.Attr, "title"); ok {
		if clean := cleanAttrText(title); clean != "" {
			attrs = append(attrs, xhtml.Attribute{Key: "title", Val: clean})
		}
	}
	elem := &xhtml.Node{
		Type:     xhtml.ElementNode,
		DataAtom: atom.A,
		Data:     "a",
		Attr:     attrs,
	}
	for _, child := range s.cleanChildren(n, depth+1) {
		elem.AppendChild(child)
	}
	return []*xhtml.Node{elem}
}

func (s *htmlSanitizer) cleanImg(n *xhtml.Node) []*xhtml.Node {
	rawSrc, ok := findAttr(n.Attr, "src")
	if !ok {
		return nil
	}
	imgURL := resolveEntryLink(s.baseURL, rawSrc, false)
	if imgURL == "" {
		return nil
	}
	key := imageKeyForURL(imgURL)
	if !s.seenImages[key] {
		s.seenImages[key] = true
		s.images = append(s.images, entryImage{
			Key:         key,
			OriginalURL: imgURL,
		})
	}
	attrs := []xhtml.Attribute{
		{Key: "data-quark-image", Val: key},
	}
	if alt, ok := findAttr(n.Attr, "alt"); ok {
		attrs = append(attrs, xhtml.Attribute{Key: "alt", Val: cleanAttrText(alt)})
	}
	if title, ok := findAttr(n.Attr, "title"); ok {
		if clean := cleanAttrText(title); clean != "" {
			attrs = append(attrs, xhtml.Attribute{Key: "title", Val: clean})
		}
	}
	for _, dim := range []string{"width", "height"} {
		if rawVal, ok := findAttr(n.Attr, dim); ok {
			if px, valid := parsePositiveInt(rawVal, 10000); valid {
				attrs = append(attrs, xhtml.Attribute{Key: dim, Val: strconv.Itoa(px)})
			}
		}
	}
	return []*xhtml.Node{{
		Type:     xhtml.ElementNode,
		DataAtom: atom.Img,
		Data:     "img",
		Attr:     attrs,
	}}
}

func cleanElementAttrs(tag string, raw []xhtml.Attribute, baseURL *url.URL) []xhtml.Attribute {
	var attrs []xhtml.Attribute
	switch tag {
	case "time":
		if dt, ok := findAttr(raw, "datetime"); ok {
			if clean := cleanAttrText(dt); clean != "" && len(clean) <= 64 {
				attrs = append(attrs, xhtml.Attribute{Key: "datetime", Val: clean})
			}
		}
	case "abbr":
		if title, ok := findAttr(raw, "title"); ok {
			if clean := cleanAttrText(title); clean != "" {
				attrs = append(attrs, xhtml.Attribute{Key: "title", Val: clean})
			}
		}
	case "ol":
		if start, ok := findAttr(raw, "start"); ok {
			if n, err := strconv.Atoi(strings.TrimSpace(start)); err == nil && n >= 0 && n <= 1000000 {
				attrs = append(attrs, xhtml.Attribute{Key: "start", Val: strconv.Itoa(n)})
			}
		}
		if _, ok := findAttr(raw, "reversed"); ok {
			attrs = append(attrs, xhtml.Attribute{Key: "reversed", Val: ""})
		}
		if typ, ok := findAttr(raw, "type"); ok {
			switch strings.TrimSpace(typ) {
			case "1", "a", "A", "i", "I":
				attrs = append(attrs, xhtml.Attribute{Key: "type", Val: strings.TrimSpace(typ)})
			}
		}
	case "td", "th":
		for _, spanAttr := range []string{"colspan", "rowspan"} {
			if v, ok := findAttr(raw, spanAttr); ok {
				if n, valid := parsePositiveInt(v, 100); valid {
					attrs = append(attrs, xhtml.Attribute{Key: spanAttr, Val: strconv.Itoa(n)})
				}
			}
		}
		if tag == "th" {
			if scope, ok := findAttr(raw, "scope"); ok {
				switch strings.ToLower(strings.TrimSpace(scope)) {
				case "col", "row", "colgroup", "rowgroup":
					attrs = append(attrs, xhtml.Attribute{Key: "scope", Val: strings.ToLower(strings.TrimSpace(scope))})
				}
			}
		}
	case "details":
		if _, ok := findAttr(raw, "open"); ok {
			attrs = append(attrs, xhtml.Attribute{Key: "open", Val: ""})
		}
	case "blockquote", "q":
		if cite, ok := findAttr(raw, "cite"); ok {
			if safe := resolveEntryLink(baseURL, cite, false); safe != "" {
				attrs = append(attrs, xhtml.Attribute{Key: "cite", Val: safe})
			}
		}
	}
	return attrs
}

func findAttr(attrs []xhtml.Attribute, key string) (string, bool) {
	for _, a := range attrs {
		if a.Namespace == "" && strings.EqualFold(a.Key, key) {
			return a.Val, true
		}
	}
	return "", false
}

func cleanAttrText(s string) string {
	return strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, strings.TrimSpace(s))
}

func parsePositiveInt(raw string, maxVal int) (int, bool) {
	n, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil || n < 1 || n > maxVal {
		return 0, false
	}
	return n, true
}

func resolveEntryLink(base *url.URL, raw string, allowMailto bool) string {
	raw = strings.TrimSpace(raw)
	if raw == "" || strings.HasPrefix(raw, "#") || len(raw) > maxURLLength || hasControlOrBackslash(raw) {
		return ""
	}
	ref, err := url.Parse(raw)
	if err != nil || (ref.Opaque != "" && (!allowMailto || !strings.EqualFold(ref.Scheme, "mailto"))) {
		return ""
	}
	if ref.Scheme != "" {
		scheme := strings.ToLower(ref.Scheme)
		ref.Scheme = scheme
		switch scheme {
		case "http", "https":
			if ref.Hostname() == "" {
				return ""
			}
			return canonical(ref).String()
		case "mailto":
			if !allowMailto || strings.TrimSpace(ref.Opaque) == "" {
				return ""
			}
			return ref.String()
		default:
			return ""
		}
	}
	if base == nil {
		return ""
	}
	hadUser := ref.User != nil
	abs := base.ResolveReference(ref)
	if !hadUser {
		abs.User = nil
	}
	abs.Scheme = strings.ToLower(abs.Scheme)
	if (abs.Scheme != "http" && abs.Scheme != "https") || abs.Hostname() == "" {
		return ""
	}
	return canonical(abs).String()
}

func hasControlOrBackslash(s string) bool {
	for _, r := range s {
		if r < 0x20 || r == 0x7f || r == '\\' {
			return true
		}
	}
	return false
}

func imageKeyForURL(rawURL string) string {
	sum := sha256.Sum256([]byte(rawURL))
	return hex.EncodeToString(sum[:16])
}
