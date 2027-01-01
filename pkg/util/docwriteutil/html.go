package docwriteutil

// cspell:ignore Menlo Consolas

import (
	"bufio"
	"fmt"
	"html"
	"io"
	"strconv"
	"strings"
)

// The page's look, written into style attributes so that the file needs
// nothing beside it: no style sheet, font or script.
const (
	htmlBodyStyle  = "font-family:system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;line-height:1.5;max-width:48em;margin:2em auto;padding:0 1em;color:#1F1F1F"
	htmlQuoteStyle = "margin:0.5em 0;padding-left:1em;border-left:3px solid #CCCCCC;color:#555555"
	htmlPreStyle   = "background:#F4F4F4;padding:0.75em 1em;border-radius:4px;overflow-x:auto"
	htmlCodeStyle  = "font-family:ui-monospace,Menlo,Consolas,monospace"
	htmlInlineCode = "font-family:ui-monospace,Menlo,Consolas,monospace;background:#F0F0F0;padding:0 0.2em;border-radius:3px"
	htmlCheckStyle = "list-style:none"
)

// htmlAlignments are the alignments a line may ask for.
var htmlAlignments = map[string]bool{"left": true, "center": true, "right": true, "justify": true}

func newHTMLWriter(out io.Writer, title string) *htmlWriter {
	return &htmlWriter{w: bufio.NewWriter(out), title: title}
}

func (h *htmlWriter) begin() error {
	title := h.title
	if title == "" {
		title = "Document"
	}
	h.put("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n" +
		"<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" +
		"<title>" + html.EscapeString(title) + "</title>\n</head>\n" +
		"<body style=\"" + htmlBodyStyle + "\">\n")
	return nil
}

func (h *htmlWriter) end() error {
	h.closeCode()
	h.closeLists()
	h.put("</body>\n</html>\n")
	return h.w.Flush()
}

// put writes markup. A failed write is kept by the buffer and comes back from
// its Flush, or from the next line.
func (h *htmlWriter) put(s string) { _, _ = h.w.WriteString(s) }

func (h *htmlWriter) line(l line) error {
	a := l.attrs
	list := a.text("list")
	switch {
	case codeBlock(a):
		h.closeLists()
		if !h.inCode {
			h.put(`<pre style="` + htmlPreStyle + `"><code style="` + htmlCodeStyle + `">`)
			h.inCode = true
		}
		for _, r := range l.runs {
			h.put(html.EscapeString(strings.ReplaceAll(r.text, "\u2028", "\n")))
		}
		h.put("\n")
	case list != "":
		h.closeCode()
		h.listItem(l, list)
	default:
		h.closeCode()
		h.closeLists()
		tag := "p"
		style := h.blockStyle(a, true)
		if header := int(a.number("header")); header >= 1 {
			tag = "h" + strconv.Itoa(min(header, 6))
		} else if a.on("blockquote") {
			tag = "blockquote"
			style = htmlQuoteStyle + ";" + style
		}
		h.put("<" + tag + blockAttrs(a, strings.TrimSuffix(style, ";")) + ">")
		h.runs(l.runs)
		if len(l.runs) == 0 {
			h.put("<br>")
		}
		h.put("</" + tag + ">\n")
	}
	_, err := h.w.Write(nil)
	return err
}

// closeCode ends the open code block, if there is one.
func (h *htmlWriter) closeCode() {
	if h.inCode {
		h.put("</code></pre>\n")
		h.inCode = false
	}
}

// closeLists ends every open list.
func (h *htmlWriter) closeLists() {
	for len(h.lists) > 0 {
		h.closeList()
	}
}

// listItem writes an item, opening and closing lists to bring it to its
// level. An item is at most one level deeper than the one before it.
func (h *htmlWriter) listItem(l line, list string) {
	kind := "ul"
	switch list {
	case "ordered":
		kind = "ol"
	case "checked", "unchecked":
		kind = "check"
	}
	level := min(l.attrs.level(maxListLevel), len(h.lists))
	for len(h.lists) > level+1 {
		h.closeList()
	}
	if len(h.lists) == level+1 && h.lists[level].kind != kind {
		h.closeList()
	}
	if len(h.lists) == level+1 && h.lists[level].itemOpen {
		h.put("</li>\n")
		h.lists[level].itemOpen = false
	}
	if len(h.lists) < level+1 {
		switch kind {
		case "ol":
			h.put("<ol>\n")
		case "check":
			h.put(`<ul style="padding-left:1.25em">` + "\n")
		default:
			h.put("<ul>\n")
		}
		h.lists = append(h.lists, htmlList{kind: kind})
	}
	style := h.blockStyle(l.attrs, false)
	if kind == "check" {
		style = htmlCheckStyle + ";" + style
	}
	h.put("<li" + blockAttrs(l.attrs, strings.TrimSuffix(style, ";")) + ">")
	switch list {
	case "checked":
		h.put(`<input type="checkbox" checked disabled> `)
	case "unchecked":
		h.put(`<input type="checkbox" disabled> `)
	}
	h.runs(l.runs)
	h.lists[len(h.lists)-1].itemOpen = true
}

func (h *htmlWriter) closeList() {
	top := h.lists[len(h.lists)-1]
	if top.itemOpen {
		h.put("</li>\n")
	}
	if top.kind == "ol" {
		h.put("</ol>\n")
	} else {
		h.put("</ul>\n")
	}
	h.lists = h.lists[:len(h.lists)-1]
}

// blockStyle is a line's alignment, line spacing and, outside a list, its
// indent, as CSS declarations each ending in a semicolon.
func (h *htmlWriter) blockStyle(a attributes, indent bool) string {
	var b strings.Builder
	if align := a.text("align"); htmlAlignments[align] {
		b.WriteString("text-align:" + align + ";")
	}
	if height := a.number("line-height"); height > 0 && height <= 10 {
		b.WriteString("line-height:" + strconv.FormatFloat(height, 'f', -1, 64) + ";")
	}
	if level := a.level(maxListLevel); indent && level > 0 {
		fmt.Fprintf(&b, "margin-left:%dem;", level*2)
	}
	return b.String()
}

// blockAttrs are a block's dir and style attributes, with a leading space.
func blockAttrs(a attributes, style string) string {
	var b strings.Builder
	if a.text("direction") == "rtl" {
		b.WriteString(` dir="rtl"`)
	}
	if style != "" {
		b.WriteString(` style="` + html.EscapeString(style) + `"`)
	}
	return b.String()
}

// runs writes a line's text, each run inside the elements its format needs.
func (h *htmlWriter) runs(runs []run) {
	for _, r := range runs {
		a := r.attrs
		var closers []string
		wrap := func(open, end string) {
			h.put(open)
			closers = append(closers, end)
		}
		if link := a.link(); link != "" {
			wrap(`<a href="`+html.EscapeString(link)+`">`, "</a>")
		}
		if style := runStyle(a); style != "" {
			wrap(`<span style="`+style+`">`, "</span>")
		}
		for _, tag := range []struct{ attr, name string }{
			{"bold", "strong"}, {"italic", "em"}, {"underline", "u"}, {"strike", "s"},
		} {
			if a.on(tag.attr) {
				wrap("<"+tag.name+">", "</"+tag.name+">")
			}
		}
		switch a.text("script") {
		case "super":
			wrap("<sup>", "</sup>")
		case "sub":
			wrap("<sub>", "</sub>")
		}
		if a.on("code") {
			wrap(`<code style="`+htmlInlineCode+`">`, "</code>")
		}
		h.put(strings.ReplaceAll(html.EscapeString(r.text), "\u2028", "<br>"))
		for i := len(closers) - 1; i >= 0; i-- {
			h.put(closers[i])
		}
	}
}

// runStyle is a run's text color, highlight and size as CSS. Only colors
// [hexColor] accepts are written, so nothing from the file reaches the style
// as it is.
func runStyle(a attributes) string {
	var b strings.Builder
	if color := hexColor(a.text("color")); color != "" {
		b.WriteString("color:#" + color + ";")
	}
	if color := hexColor(a.text("background")); color != "" {
		b.WriteString("background-color:#" + color + ";")
	}
	switch size := a.text("size"); size {
	case "small":
		b.WriteString("font-size:0.75em;")
	case "large":
		b.WriteString("font-size:1.5em;")
	case "huge":
		b.WriteString("font-size:2.5em;")
	default:
		if px := a.number("size"); px >= 1 && px <= 2184 {
			b.WriteString("font-size:" + strconv.FormatFloat(px, 'f', -1, 64) + "px;")
		}
	}
	return strings.TrimSuffix(b.String(), ";")
}
