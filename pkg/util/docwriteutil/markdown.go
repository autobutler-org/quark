package docwriteutil

import (
	"fmt"
	"io"
	"regexp"
	"strings"
)

// The kinds of block a Markdown line is written as. Blocks of a kind that runs
// on, list items and code lines, are not parted by a blank line.
const (
	mdNone = iota
	mdParagraph
	mdHeading
	mdList
	mdQuote
	mdCode
)

// mdListIndent is the indent of one list level. Four spaces nest under any
// marker up to "99.", and never start a code block since a level is at most
// one deeper than the item before it.
const mdListIndent = "    "

// mdFence opens and closes a code block.
const mdFence = "```"

// mdEscaped are the characters that would otherwise start formatting inline.
const mdEscaped = "\\`*_[]<>~#|&"

// codeLanguage is the name a code block may carry as its info string.
var codeLanguage = regexp.MustCompile(`^[A-Za-z0-9+#.-]{1,32}$`)

// lineStartNumber is text a reader would take for a numbered item.
var lineStartNumber = regexp.MustCompile(`^[0-9]+[.)]`)

func (m *markdownWriter) begin() error { return nil }

func (m *markdownWriter) end() error {
	if m.prev == mdCode {
		_, err := io.WriteString(m.w, mdFence+"\n")
		return err
	}
	return nil
}

func (m *markdownWriter) line(l line) error {
	var b strings.Builder
	a := l.attrs
	kind := mdParagraph
	list := a.text("list")
	switch {
	case codeBlock(a):
		kind = mdCode
	case list != "":
		kind = mdList
	case len(l.runs) == 0:
		kind = mdNone
	case a.number("header") >= 1:
		kind = mdHeading
	case a.on("blockquote"):
		kind = mdQuote
	}

	if m.prev == mdCode && kind != mdCode {
		b.WriteString(mdFence + "\n")
	}
	if kind != mdList {
		m.numbers, m.listLevel = listNumbers{}, -1
	}
	if kind == mdNone {
		m.prev = kind
		return m.flush(&b)
	}
	if m.written && (kind != m.prev || kind != mdList && kind != mdCode) {
		b.WriteByte('\n')
	}
	m.written = true

	if kind == mdCode {
		if m.prev != mdCode {
			if language, _ := a["code-block"].(string); codeLanguage.MatchString(language) && language != "plain" {
				b.WriteString(mdFence + language + "\n")
			} else {
				b.WriteString(mdFence + "\n")
			}
		}
		for _, r := range l.runs {
			b.WriteString(strings.ReplaceAll(r.text, "\u2028", "\n"))
		}
		b.WriteByte('\n')
		m.prev = kind
		return m.flush(&b)
	}

	var prefix, more string
	switch kind {
	case mdHeading:
		prefix = strings.Repeat("#", min(int(a.number("header")), 6)) + " "
	case mdQuote:
		prefix, more = "> ", "> "
	case mdList:
		level := min(a.level(maxListLevel), m.listLevel+1)
		m.listLevel = level
		indent := strings.Repeat(mdListIndent, level)
		switch list {
		case "ordered":
			prefix = fmt.Sprintf("%s%d. ", indent, m.numbers.next(level))
		case "checked":
			prefix = indent + "- [x] "
		case "unchecked":
			prefix = indent + "- [ ] "
		default:
			prefix = indent + "- "
		}
		more = indent + mdListIndent
	}
	b.WriteString(prefix)
	b.WriteString(markdownInline(l.runs, kind == mdHeading, more))
	b.WriteByte('\n')
	m.prev = kind
	return m.flush(&b)
}

func (m *markdownWriter) flush(b *strings.Builder) error {
	_, err := io.WriteString(m.w, b.String())
	return err
}

// codeBlock reports whether a line is in a code block. The editor marks one
// with true or with the name of its language.
func codeBlock(a attributes) bool {
	v, ok := a["code-block"]
	return ok && v != nil && v != false && v != ""
}

// mdMark is inline formatting that wraps text: its opening and closing
// delimiters. Links come first, so that they hold any emphasis.
type mdMark struct{ open, close string }

// markdownInline writes a line's runs. A line break inside the line becomes
// a hard break, continued with more, or a space in a heading.
func markdownInline(runs []run, heading bool, more string) string {
	var b strings.Builder
	var open []mdMark
	pending := ""
	for _, r := range mergeMarkdownRuns(runs) {
		core := strings.TrimLeft(r.text, " \t")
		lead := r.text[:len(r.text)-len(core)]
		trimmed := strings.TrimRight(core, " \t")
		trail := core[len(trimmed):]
		if trimmed == "" {
			pending += r.text
			continue
		}
		want := markdownMarks(r.attrs)
		same := 0
		for same < len(open) && same < len(want) && open[same] == want[same] {
			same++
		}
		for i := len(open) - 1; i >= same; i-- {
			b.WriteString(open[i].close)
		}
		b.WriteString(pending + lead)
		for _, mark := range want[same:] {
			b.WriteString(mark.open)
		}
		open, pending = want, trail
		if r.attrs.on("code") {
			b.WriteString(codeSpan(strings.ReplaceAll(trimmed, "\u2028", " ")))
			continue
		}
		breakWith := "\\\n" + more
		if heading {
			breakWith = " "
		}
		b.WriteString(strings.ReplaceAll(escapeMarkdown(trimmed), "\u2028", breakWith))
	}
	for i := len(open) - 1; i >= 0; i-- {
		b.WriteString(open[i].close)
	}
	return escapeLineStart(strings.TrimLeft(b.String(), " \t"))
}

// markdownMarks is the formatting a run carries in Markdown, outermost first.
func markdownMarks(a attributes) []mdMark {
	var marks []mdMark
	if link := a.link(); link != "" {
		marks = append(marks, mdMark{"[", "](" + markdownURL(link) + ")"})
	}
	if a.on("bold") {
		marks = append(marks, mdMark{"**", "**"})
	}
	if a.on("italic") {
		marks = append(marks, mdMark{"*", "*"})
	}
	if a.on("strike") {
		marks = append(marks, mdMark{"~~", "~~"})
	}
	return marks
}

// mergeMarkdownRuns joins neighboring runs that differ only in what Markdown
// drops, such as color, so that a code span is not cut in two.
func mergeMarkdownRuns(runs []run) []run {
	merged := make([]run, 0, len(runs))
	for _, r := range runs {
		if n := len(merged); n > 0 && sameMarkdown(merged[n-1].attrs, r.attrs) {
			merged[n-1].text += r.text
			continue
		}
		merged = append(merged, r)
	}
	return merged
}

func sameMarkdown(a, b attributes) bool {
	return a.link() == b.link() && a.on("bold") == b.on("bold") && a.on("italic") == b.on("italic") &&
		a.on("strike") == b.on("strike") && a.on("code") == b.on("code")
}

// escapeMarkdown keeps text from being read as formatting.
func escapeMarkdown(s string) string {
	var b strings.Builder
	for _, c := range s {
		if strings.ContainsRune(mdEscaped, c) {
			b.WriteByte('\\')
		}
		b.WriteRune(c)
	}
	return b.String()
}

// escapeLineStart keeps the start of a line from being read as a list item,
// a rule or a heading underline.
func escapeLineStart(s string) string {
	if s != "" && strings.ContainsRune("-+=", rune(s[0])) {
		return "\\" + s
	}
	if loc := lineStartNumber.FindStringIndex(s); loc != nil {
		return s[:loc[1]-1] + "\\" + s[loc[1]-1:]
	}
	return s
}

// codeSpan is text as inline code, between enough backticks that none inside
// ends it.
func codeSpan(s string) string {
	longest, current := 0, 0
	for _, c := range s {
		if c == '`' {
			current++
			longest = max(longest, current)
		} else {
			current = 0
		}
	}
	fence := strings.Repeat("`", longest+1)
	if strings.HasPrefix(s, "`") || strings.HasSuffix(s, "`") {
		s = " " + s + " "
	}
	return fence + s + fence
}

// markdownURL is an address as a link destination: in angle brackets when it
// holds anything that would end a bare one.
func markdownURL(url string) string {
	if !strings.ContainsAny(url, " ()<>") {
		return url
	}
	return "<" + strings.NewReplacer("<", "%3C", ">", "%3E").Replace(url) + ">"
}
