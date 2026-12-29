package docwriteutil

import (
	"fmt"
	"io"
	"strings"
)

func (t *textWriter) begin() error { return nil }

func (t *textWriter) end() error { return nil }

func (t *textWriter) line(l line) error {
	var b strings.Builder
	level := l.attrs.level(maxListLevel)
	list := l.attrs.text("list")
	if list != "" {
		b.WriteString(strings.Repeat("  ", level))
	}
	switch list {
	case "":
		t.numbers = listNumbers{}
	case "ordered":
		fmt.Fprintf(&b, "%d. ", t.numbers.next(level))
	case "checked":
		b.WriteString("[x] ")
	case "unchecked":
		b.WriteString("[ ] ")
	default:
		b.WriteString("- ")
	}
	for i, r := range l.runs {
		b.WriteString(strings.ReplaceAll(r.text, "\u2028", "\n"))
		link := r.attrs.link()
		if link == "" || (i+1 < len(l.runs) && l.runs[i+1].attrs.link() == link) {
			continue
		}
		address := strings.TrimPrefix(strings.TrimPrefix(link, "mailto:"), "https://")
		if !strings.Contains(linkText(l.runs[:i+1], link), address) {
			b.WriteString(" (" + link + ")")
		}
	}
	b.WriteByte('\n')
	_, err := io.WriteString(t.w, b.String())
	return err
}

// linkText is the text of the link the last of runs ends, which formatting may
// have split into several.
func linkText(runs []run, link string) string {
	first := len(runs)
	for first > 0 && runs[first-1].attrs.link() == link {
		first--
	}
	var b strings.Builder
	for _, r := range runs[first:] {
		b.WriteString(r.text)
	}
	return b.String()
}

// next is the number of the next item at level. Deeper levels start over.
func (n *listNumbers) next(level int) int {
	for i := level + 1; i < len(n); i++ {
		n[i] = 0
	}
	n[level]++
	return n[level]
}
