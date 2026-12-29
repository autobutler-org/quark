package docwriteutil

// cspell:ignore twips dxa rels numbering

import (
	"archive/zip"
	"bufio"
	"encoding/xml"
	"fmt"
	"io"
	"math"
	"strings"
)

const (
	// maxListLevel is the deepest list level Word has, counting from 0.
	maxListLevel = 8
	// maxLinks bounds the addresses held until the part that lists them. Any
	// past it are written as plain text.
	maxLinks = 10_000
	// indentTwips is one step of indent, half an inch.
	indentTwips = 720
	// bodyHalfPoints is the size of body text, 11 pt.
	bodyHalfPoints = 22
)

// The numbering definitions in numbering.xml. A bulleted or checked list uses
// its definition's number directly; each numbered list gets a number of its
// own, from firstOrderedNum, so that it starts from one.
const (
	numBullet = iota + 1
	numUnchecked
	numChecked
	firstOrderedNum
)

func newDocxWriter(out io.Writer) *docxWriter {
	return &docxWriter{zw: zip.NewWriter(out), links: map[string]string{}}
}

func (d *docxWriter) begin() error {
	part, err := d.zw.Create("word/document.xml")
	if err != nil {
		return err
	}
	d.body = bufio.NewWriter(part)
	d.put(xmlHeader + `<w:document xmlns:w="` + nsWord + `" xmlns:r="` + nsRelationships + `"><w:body>`)
	return nil
}

func (d *docxWriter) end() error {
	d.put(`<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>` +
		`<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/>` +
		`</w:sectPr></w:body></w:document>`)
	if err := d.body.Flush(); err != nil {
		return err
	}
	for _, part := range []struct {
		name  string
		write func(w *bufio.Writer)
	}{
		{"word/_rels/document.xml.rels", d.writeRels},
		{"word/numbering.xml", d.writeNumbering},
		{"word/styles.xml", func(w *bufio.Writer) { _, _ = w.WriteString(stylesPart) }},
		{"_rels/.rels", func(w *bufio.Writer) { _, _ = w.WriteString(rootRelsPart) }},
		{"[Content_Types].xml", func(w *bufio.Writer) { _, _ = w.WriteString(contentTypesPart) }},
	} {
		f, err := d.zw.Create(part.name)
		if err != nil {
			return err
		}
		w := bufio.NewWriter(f)
		part.write(w)
		if err := w.Flush(); err != nil {
			return err
		}
	}
	return d.zw.Close()
}

// put writes markup. A failed write is kept by the buffer and comes back from
// its Flush.
func (d *docxWriter) put(s string) { _, _ = d.body.WriteString(s) }

// line writes a paragraph. The elements inside w:pPr go in the order the
// schema has them, which Word insists on.
func (d *docxWriter) line(l line) error {
	a := l.attrs
	style, num, level := "", 0, 0
	switch header, list := int(a.number("header")), a.text("list"); {
	case header >= 1:
		style = fmt.Sprintf("Heading%d", min(header, 6))
	case list != "":
		style, level = "ListParagraph", a.level(maxListLevel)
		num = d.listNum(list)
	case a.on("blockquote"):
		style = "Quote"
	case a["code-block"] != nil && a["code-block"] != false:
		style = "Code"
	}
	d.inList = num != 0

	d.put(`<w:p><w:pPr>`)
	if style != "" {
		d.put(`<w:pStyle w:val="` + style + `"/>`)
	}
	if num != 0 {
		d.put(fmt.Sprintf(`<w:numPr><w:ilvl w:val="%d"/><w:numId w:val="%d"/></w:numPr>`, level, num))
	}
	if a.text("direction") == "rtl" {
		d.put(`<w:bidi/>`)
	}
	if height := a.number("line-height"); height > 0 && height <= 10 {
		d.put(fmt.Sprintf(`<w:spacing w:line="%d" w:lineRule="auto"/>`, int(math.Round(height*240))))
	}
	if indent := a.level(maxListLevel); indent > 0 && num == 0 {
		d.put(fmt.Sprintf(`<w:ind w:left="%d"/>`, indent*indentTwips))
	}
	if jc, ok := alignments[a.text("align")]; ok {
		d.put(`<w:jc w:val="` + jc + `"/>`)
	}
	d.put(`</w:pPr>`)
	for _, r := range l.runs {
		d.run(r)
	}
	d.put(`</w:p>`)
	// The first failed write to the buffer is kept, and a long document stops
	// here rather than reading on to the end.
	_, err := d.body.Write(nil)
	return err
}

// listNum is the numbering a list item uses. Numbered items share one until a
// line that is not in a list ends it.
func (d *docxWriter) listNum(list string) int {
	switch list {
	case "ordered":
		if !d.inList || d.orderedLists == 0 {
			d.orderedLists++
		}
		return firstOrderedNum + d.orderedLists - 1
	case "checked":
		return numChecked
	case "unchecked":
		return numUnchecked
	}
	return numBullet
}

var alignments = map[string]string{
	"left": "left", "center": "center", "right": "right", "justify": "both",
}

// run writes a run of text, inside its link when it has one. The elements
// inside w:rPr go in the order the schema has them.
func (d *docxWriter) run(r run) {
	a := r.attrs
	id := d.linkID(a.link())
	if id != "" {
		d.put(`<w:hyperlink r:id="` + id + `">`)
	}
	d.put(`<w:r><w:rPr>`)
	switch {
	case id != "":
		d.put(`<w:rStyle w:val="Hyperlink"/>`)
	case a.on("code"):
		d.put(`<w:rStyle w:val="InlineCode"/>`)
	}
	if a.on("bold") {
		d.put(`<w:b/><w:bCs/>`)
	}
	if a.on("italic") {
		d.put(`<w:i/><w:iCs/>`)
	}
	if a.on("strike") {
		d.put(`<w:strike/>`)
	}
	if color := hexColor(a.text("color")); color != "" {
		d.put(`<w:color w:val="` + color + `"/>`)
	}
	if size := halfPoints(a); size > 0 {
		d.put(fmt.Sprintf(`<w:sz w:val="%d"/><w:szCs w:val="%d"/>`, size, size))
	}
	if a.on("underline") {
		d.put(`<w:u w:val="single"/>`)
	}
	if color := hexColor(a.text("background")); color != "" {
		d.put(`<w:shd w:val="clear" w:color="auto" w:fill="` + color + `"/>`)
	}
	switch a.text("script") {
	case "super":
		d.put(`<w:vertAlign w:val="superscript"/>`)
	case "sub":
		d.put(`<w:vertAlign w:val="subscript"/>`)
	}
	d.put(`</w:rPr>`)
	d.text(r.text)
	d.put(`</w:r>`)
	if id != "" {
		d.put(`</w:hyperlink>`)
	}
}

// text writes a run's text. A tab and a line break inside a paragraph are
// elements of their own.
func (d *docxWriter) text(s string) {
	for s != "" {
		i := strings.IndexAny(s, "\t\u2028")
		piece := s
		if i >= 0 {
			piece = s[:i]
		}
		if piece != "" {
			d.put(`<w:t xml:space="preserve">`)
			_ = xml.EscapeText(d.body, []byte(piece))
			d.put(`</w:t>`)
		}
		if i < 0 {
			return
		}
		if s[i] == '\t' {
			d.put(`<w:tab/>`)
			s = s[i+1:]
		} else {
			d.put(`<w:br/>`)
			s = s[i+len("\u2028"):]
		}
	}
}

// linkID is the relationship id for an address, "" for none.
func (d *docxWriter) linkID(url string) string {
	if url == "" {
		return ""
	}
	id, ok := d.links[url]
	if !ok {
		if len(d.urls) == maxLinks {
			return ""
		}
		d.urls = append(d.urls, url)
		id = fmt.Sprintf("link%d", len(d.urls))
		d.links[url] = id
	}
	return id
}

// halfPoints is a run's text size in Word's unit, 0 to keep its style's. The
// editor's sizes are names or pixels.
func halfPoints(a attributes) int {
	switch a.text("size") {
	case "small":
		return bodyHalfPoints * 3 / 4
	case "large":
		return bodyHalfPoints * 3 / 2
	case "huge":
		return bodyHalfPoints * 5 / 2
	}
	// 96 pixels and 144 half points to the inch.
	if size := a.number("size") * 1.5; size >= 2 && size <= 3276 {
		return int(math.Round(size))
	}
	return 0
}

// hexColor is a #RRGGBB or #AARRGGBB color as Word's RRGGBB, "" for anything
// else and for one that is fully transparent.
func hexColor(color string) string {
	hex, ok := strings.CutPrefix(color, "#")
	if !ok || strings.Trim(hex, "0123456789abcdefABCDEF") != "" {
		return ""
	}
	switch {
	case len(hex) == 3:
		hex = string([]byte{hex[0], hex[0], hex[1], hex[1], hex[2], hex[2]})
	case len(hex) == 8 && hex[:2] != "00":
		hex = hex[2:]
	case len(hex) != 6:
		return ""
	}
	return strings.ToUpper(hex)
}
