package docreadutil

// cspell:ignore combinators

import (
	"slices"
	"strconv"
	"strings"
)

// Bounds on a chapter's stylesheets.
const (
	// maxStyleBytes bounds the stylesheets of one chapter together:
	// linked, in <style> and in style attributes.
	maxStyleBytes = 512 << 10
	// maxStylesheets bounds the stylesheets one chapter links.
	maxStylesheets = 16
	// maxStyleRules bounds the rules kept, one per selector.
	maxStyleRules = 4096
	// maxCompounds bounds the compounds of one selector; a longer
	// selector is dropped.
	maxCompounds = 6
	// styleWork bounds the compound comparisons matching may make in one
	// chapter. Past it, stylesheets stop applying and only the elements'
	// own formatting is read.
	styleWork = 1 << 24
)

// newStyleSheet returns an empty stylesheet.
func newStyleSheet() *styleSheet {
	return &styleSheet{
		byID: map[string][]int{}, byCls: map[string][]int{}, byTag: map[string][]int{},
		work: styleWork,
	}
}

// room reports how many more stylesheet bytes may be read.
func (s *styleSheet) room() int { return maxStyleBytes - s.bytes }

// add reads a stylesheet's rules, keeping only selectors of types,
// classes and ids, joined by descendant combinators, and only the
// declarations that change meaning. At-rules are skipped whole: @import is
// never followed, and @media and @font-face hold nothing kept.
func (s *styleSheet) add(css string) {
	if len(css) > s.room() {
		return
	}
	s.bytes += len(css)
	css = stripCSSComments(css)
	for css != "" && len(s.rules) < maxStyleRules {
		i := strings.IndexAny(css, "{;}")
		if i < 0 {
			return
		}
		prelude := strings.TrimSpace(css[:i])
		if css[i] != '{' {
			css = css[i+1:]
			continue
		}
		body, rest := cssBlock(css[i+1:])
		css = rest
		if strings.HasPrefix(prelude, "@") {
			continue
		}
		decl := parseDeclarations(body)
		if decl == (cssDecl{}) {
			continue
		}
		for _, sel := range strings.Split(prelude, ",") {
			if compounds, spec, ok := parseSelector(sel); ok && len(s.rules) < maxStyleRules {
				s.index(cssRule{selector: compounds, spec: spec, decl: decl})
			}
		}
	}
}

// index adds a rule under what its last compound names: its id, else its
// first class, else its type, else every element.
func (s *styleSheet) index(rule cssRule) {
	n := len(s.rules)
	s.rules = append(s.rules, rule)
	last := rule.selector[len(rule.selector)-1]
	switch {
	case last.id != "":
		s.byID[last.id] = append(s.byID[last.id], n)
	case len(last.classes) > 0:
		s.byCls[last.classes[0]] = append(s.byCls[last.classes[0]], n)
	case last.tag != "":
		s.byTag[last.tag] = append(s.byTag[last.tag], n)
	default:
		s.any = append(s.any, n)
	}
}

// compute is what the rules matching f, inside the elements of stack, set
// together: in order of specificity, and of the rules' order where that
// ties.
func (s *styleSheet) compute(stack []*xFrame, f *xFrame) cssDecl {
	candidates := slices.Concat(s.byID[f.id], s.byTag[f.tag], s.any)
	for _, c := range f.classes {
		candidates = append(candidates, s.byCls[c]...)
	}
	matched := candidates[:0]
	for _, i := range candidates {
		if s.matches(s.rules[i].selector, stack, f) {
			matched = append(matched, i)
		}
	}
	slices.SortFunc(matched, func(a, b int) int {
		if d := s.rules[a].spec - s.rules[b].spec; d != 0 {
			return d
		}
		return a - b
	})
	var d cssDecl
	for i, n := range matched {
		// A rule listed under two of the element's classes is applied once.
		if i > 0 && matched[i-1] == n {
			continue
		}
		d = d.over(s.rules[n].decl)
	}
	return d
}

// matches reports whether selector matches f: its last compound f itself,
// and each compound before it an element further out than the one after.
func (s *styleSheet) matches(selector []cssCompound, stack []*xFrame, f *xFrame) bool {
	if s.work <= 0 || !s.compound(selector[len(selector)-1], f) {
		return false
	}
	i := len(selector) - 2
	for j := len(stack) - 1; i >= 0 && j >= 0; j-- {
		if s.compound(selector[i], stack[j]) {
			i--
		}
	}
	return i < 0 && s.work > 0
}

// compound reports whether c matches f, spending one unit of work.
func (s *styleSheet) compound(c cssCompound, f *xFrame) bool {
	s.work--
	if (c.tag != "" && c.tag != f.tag) || (c.id != "" && c.id != f.id) {
		return false
	}
	for _, cls := range c.classes {
		if !slices.Contains(f.classes, cls) {
			return false
		}
	}
	return true
}

// over is d with what o sets laid over it.
func (d cssDecl) over(o cssDecl) cssDecl {
	d.run = d.run.over(o.run)
	if o.alignSet {
		d.align, d.alignSet = o.align, true
	}
	if o.hide != optUnset {
		d.hide = o.hide
	}
	if o.breakBefore != optUnset {
		d.breakBefore = o.breakBefore
	}
	return d
}

// stripCSSComments removes /* */ comments, and the <!-- --> and CDATA
// markers a stylesheet inside XHTML may be wrapped in.
func stripCSSComments(css string) string {
	var sb strings.Builder
	for {
		i := strings.Index(css, "/*")
		if i < 0 {
			sb.WriteString(css)
			break
		}
		sb.WriteString(css[:i])
		end := strings.Index(css[i+2:], "*/")
		if end < 0 {
			break
		}
		css = css[i+2+end+2:]
	}
	return strings.NewReplacer("<![CDATA[", " ", "]]>", " ", "<!--", " ", "-->", " ").Replace(sb.String())
}

// cssBlock splits css, just after a {, into the block's body and what
// follows its matching }.
func cssBlock(css string) (body, rest string) {
	depth := 1
	for i := 0; i < len(css); i++ {
		switch css[i] {
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				return css[:i], css[i+1:]
			}
		}
	}
	return css, ""
}

// parseSelector reads one selector of type, class and id compounds joined
// by white space, and its specificity. Anything else, a child combinator,
// an attribute or a pseudo-class, drops the selector.
func parseSelector(sel string) ([]cssCompound, int, bool) {
	parts := strings.Fields(sel)
	if len(parts) == 0 || len(parts) > maxCompounds {
		return nil, 0, false
	}
	compounds := make([]cssCompound, 0, len(parts))
	spec := 0
	for _, part := range parts {
		c, ok := parseCompound(part)
		if !ok {
			return nil, 0, false
		}
		compounds = append(compounds, c)
		if c.id != "" {
			spec += 1 << 20
		}
		spec += len(c.classes) << 10
		if c.tag != "" {
			spec++
		}
	}
	return compounds, spec, true
}

// parseCompound reads a compound selector: a type or *, then classes and
// at most one id.
func parseCompound(s string) (cssCompound, bool) {
	var c cssCompound
	universal := strings.HasPrefix(s, "*")
	if universal {
		s = s[1:]
	} else if n := identLength(s); n > 0 {
		c.tag, s = strings.ToLower(s[:n]), s[n:]
	}
	for s != "" {
		mark := s[0]
		n := identLength(s[1:])
		if n == 0 || (mark != '.' && mark != '#') {
			return cssCompound{}, false
		}
		name := s[1 : 1+n]
		s = s[1+n:]
		switch {
		case mark == '.' && len(c.classes) < maxClasses:
			c.classes = append(c.classes, name)
		case mark == '#' && c.id == "":
			c.id = name
		default:
			return cssCompound{}, false
		}
	}
	return c, universal || c.tag != "" || c.id != "" || len(c.classes) > 0
}

// identLength is the length of the CSS identifier s starts with.
func identLength(s string) int {
	for i := 0; i < len(s); i++ {
		b := s[i]
		if b != '-' && b != '_' && b < 0x80 && (b < '0' || b > '9') && (b|0x20 < 'a' || b|0x20 > 'z') {
			return i
		}
	}
	return len(s)
}

// parseDeclarations reads the declarations of a rule or a style attribute
// that change meaning: emphasis, weight, decoration, small caps, raised
// and lowered text, centered and right-aligned text, hidden elements and
// page breaks. Colors, fonts, sizes, floats and positions are the reader's
// settings, not the book's, and are dropped.
func parseDeclarations(body string) cssDecl {
	var d cssDecl
	for _, declaration := range strings.Split(body, ";") {
		name, value, ok := strings.Cut(declaration, ":")
		if !ok {
			continue
		}
		name = strings.ToLower(strings.TrimSpace(name))
		value = strings.ToLower(strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(value), "!important")))
		words := strings.Fields(value)
		switch name {
		case "font-style":
			d.run.italic = onIf(value, []string{"italic", "oblique"}, []string{"normal"})
		case "font-weight":
			d.run.bold = weight(value)
		case "font":
			if value == "inherit" || value == "initial" || value == "unset" {
				continue
			}
			d.run.italic = optOf(slices.Contains(words, "italic") || slices.Contains(words, "oblique"))
			d.run.bold = optOff
			for _, w := range words {
				if weight(w) == optOn {
					d.run.bold = optOn
				}
			}
			d.run.smallCaps = optOf(slices.Contains(words, "small-caps"))
		case "text-decoration", "text-decoration-line":
			if slices.Contains(words, "none") {
				d.run.underline, d.run.strike = optOff, optOff
			}
			if slices.Contains(words, "underline") {
				d.run.underline = optOn
			}
			if slices.Contains(words, "line-through") {
				d.run.strike = optOn
			}
		case "font-variant", "font-variant-caps":
			d.run.smallCaps = onIf(value, []string{"small-caps", "all-small-caps", "petite-caps", "all-petite-caps"}, []string{"normal", "none"})
		case "vertical-align":
			switch value {
			case "super":
				d.run.sup, d.run.sub = optOn, optOff
			case "sub":
				d.run.sup, d.run.sub = optOff, optOn
			case "baseline":
				d.run.sup, d.run.sub = optOff, optOff
			}
		case "text-align":
			switch value {
			case "center":
				d.align, d.alignSet = "center", true
			case "right", "end":
				d.align, d.alignSet = "right", true
			case "left", "start", "justify":
				d.align, d.alignSet = "", true
			}
		case "display":
			d.hide = onIf(value, []string{"none"}, nil)
			if d.hide == optUnset && value != "" {
				d.hide = optOff
			}
		case "page-break-before", "break-before":
			d.breakBefore = onIf(value, []string{"always", "page", "left", "right", "recto", "verso"}, []string{"auto", "avoid"})
		}
	}
	return d
}

// onIf is on when value is one of on, off when it is one of off, and
// unset otherwise.
func onIf(value string, on, off []string) opt {
	switch {
	case slices.Contains(on, value):
		return optOn
	case slices.Contains(off, value):
		return optOff
	}
	return optUnset
}

// weight reads a font-weight: bold from 600 up.
func weight(value string) opt {
	switch value {
	case "bold", "bolder":
		return optOn
	case "normal", "lighter":
		return optOff
	}
	n, err := strconv.Atoi(value)
	switch {
	case err != nil:
		return optUnset
	case n >= 600:
		return optOn
	}
	return optOff
}

// optOf is on for true and off for false.
func optOf(b bool) opt {
	if b {
		return optOn
	}
	return optOff
}
