package epubutil

// cspell:ignore epubutil

import (
	"regexp"
	"strings"
	"unicode/utf8"

	"golang.org/x/net/html"
)

// blankLine splits plain text into paragraphs.
var blankLine = regexp.MustCompile(`\n[ \t\r]*\n`)

// paragraphTags end a paragraph of a description: a book's HTML lays its
// description out with them.
var paragraphTags = map[string]bool{
	"blockquote": true, "br": true, "div": true, "dd": true, "dt": true, "h1": true, "h2": true, "h3": true,
	"h4": true, "h5": true, "h6": true, "hr": true, "li": true, "ol": true, "p": true, "tr": true, "ul": true,
}

// PlainDescription turns a book's description, plain text or HTML as the book
// gives it, into plain text a client shows as it is (#4884, #4896): tags are
// dropped, entities decoded, and what a script or style element holds is
// left out. Each paragraph is cleaned as [Clip] cleans a field, and
// paragraphs are joined by a blank line. The result is at most n bytes, cut
// on a rune boundary.
func PlainDescription(s string, n int) string {
	var paragraphs []string
	var current strings.Builder
	flush := func() {
		if p := Clip(current.String(), n); p != "" {
			paragraphs = append(paragraphs, p)
		}
		current.Reset()
	}
	z := html.NewTokenizer(strings.NewReader(s))
	hidden := 0
	for {
		tt := z.Next()
		switch tt {
		case html.ErrorToken:
			flush()
			return cut(strings.Join(paragraphs, "\n\n"), n)
		case html.TextToken:
			if hidden > 0 {
				continue
			}
			for i, part := range blankLine.Split(string(z.Text()), -1) {
				if i > 0 {
					flush()
				}
				current.WriteString(part)
			}
		case html.StartTagToken, html.EndTagToken, html.SelfClosingTagToken:
			name, _ := z.TagName()
			switch tag := string(name); {
			case tag == "script" || tag == "style":
				if tt == html.StartTagToken {
					hidden++
				} else if tt == html.EndTagToken && hidden > 0 {
					hidden--
				}
			case paragraphTags[tag]:
				flush()
			}
		}
	}
}

// cut caps s at n bytes on a rune boundary.
func cut(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return strings.TrimSpace(s[:n])
}
