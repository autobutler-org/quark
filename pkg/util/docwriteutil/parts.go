package docwriteutil

// cspell:ignore twips Calibri Consolas hanging hint lvl rels

import (
	"bufio"
	"encoding/xml"
	"fmt"
)

const (
	nsWord          = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
	nsRelationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	nsPackageRels   = "http://schemas.openxmlformats.org/package/2006/relationships"
	contentTypeWord = "application/vnd.openxmlformats-officedocument.wordprocessingml."
	xmlHeader       = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n"
)

const rootRelsPart = xmlHeader + `<Relationships xmlns="` + nsPackageRels + `">` +
	`<Relationship Id="rId1" Type="` + nsRelationships + `/officeDocument" Target="word/document.xml"/>` +
	`</Relationships>`

const contentTypesPart = xmlHeader + `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` +
	`<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>` +
	`<Default Extension="xml" ContentType="application/xml"/>` +
	`<Override PartName="/word/document.xml" ContentType="` + contentTypeWord + `document.main+xml"/>` +
	`<Override PartName="/word/styles.xml" ContentType="` + contentTypeWord + `styles+xml"/>` +
	`<Override PartName="/word/numbering.xml" ContentType="` + contentTypeWord + `numbering+xml"/>` +
	`</Types>`

// stylesPart names Word's own styles, so that its navigation pane, table of
// contents and style gallery work on an exported document.
var stylesPart = xmlHeader + `<w:styles xmlns:w="` + nsWord + `">` +
	`<w:docDefaults><w:rPrDefault><w:rPr>` +
	`<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/>` +
	fmt.Sprintf(`<w:sz w:val="%d"/><w:szCs w:val="%d"/>`, bodyHalfPoints, bodyHalfPoints) +
	`</w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="80" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>` +
	`<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>` +
	headingStyle(1, 40) + headingStyle(2, 32) + headingStyle(3, 28) +
	headingStyle(4, 24) + headingStyle(5, 22) + headingStyle(6, 20) +
	`<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:qFormat/>` +
	`<w:pPr><w:spacing w:after="0"/></w:pPr></w:style>` +
	`<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/>` +
	`<w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="10" w:color="C0C0C0"/></w:pBdr><w:ind w:left="360"/></w:pPr>` +
	`<w:rPr><w:color w:val="595959"/></w:rPr></w:style>` +
	`<w:style w:type="paragraph" w:customStyle="1" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/><w:qFormat/>` +
	`<w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>` +
	`<w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/><w:sz w:val="20"/></w:rPr></w:style>` +
	`<w:style w:type="character" w:customStyle="1" w:styleId="InlineCode"><w:name w:val="Inline Code"/>` +
	`<w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/><w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/></w:rPr></w:style>` +
	`<w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/>` +
	`<w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>` +
	`</w:styles>`

func headingStyle(level, size int) string {
	return fmt.Sprintf(`<w:style w:type="paragraph" w:styleId="Heading%d"><w:name w:val="heading %d"/>`+
		`<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>`+
		`<w:pPr><w:keepNext/><w:spacing w:before="240" w:after="80"/><w:outlineLvl w:val="%d"/></w:pPr>`+
		`<w:rPr><w:b/><w:bCs/><w:sz w:val="%d"/><w:szCs w:val="%d"/></w:rPr></w:style>`,
		level, level, level-1, size, size)
}

// writeRels lists what the document part refers to.
func (d *docxWriter) writeRels(w *bufio.Writer) {
	_, _ = w.WriteString(xmlHeader + `<Relationships xmlns="` + nsPackageRels + `">` +
		`<Relationship Id="styles" Type="` + nsRelationships + `/styles" Target="styles.xml"/>` +
		`<Relationship Id="numbering" Type="` + nsRelationships + `/numbering" Target="numbering.xml"/>`)
	for _, url := range d.urls {
		_, _ = w.WriteString(`<Relationship Id="` + d.links[url] + `" Type="` + nsRelationships + `/hyperlink" Target="`)
		_ = xml.EscapeText(w, []byte(url))
		_, _ = w.WriteString(`" TargetMode="External"/>`)
	}
	_, _ = w.WriteString(`</Relationships>`)
}

// writeNumbering defines the lists: bullets, empty and ticked boxes, and a
// number for every numbered list in the document.
func (d *docxWriter) writeNumbering(w *bufio.Writer) {
	_, _ = w.WriteString(xmlHeader + `<w:numbering xmlns:w="` + nsWord + `">`)
	bullets := []string{"•", "◦", "▪"}
	formats := []string{"decimal", "lowerLetter", "lowerRoman"}
	for num := numBullet; num <= firstOrderedNum; num++ {
		_, _ = fmt.Fprintf(w, `<w:abstractNum w:abstractNumId="%d"><w:multiLevelType w:val="hybridMultilevel"/>`, num)
		for level := range maxListLevel + 1 {
			format, text := "bullet", ""
			switch num {
			case numBullet:
				text = bullets[level%len(bullets)]
			case numUnchecked:
				text = "☐"
			case numChecked:
				text = "☑"
			default:
				format, text = formats[level%len(formats)], fmt.Sprintf("%%%d.", level+1)
			}
			_, _ = fmt.Fprintf(w, `<w:lvl w:ilvl="%d"><w:start w:val="1"/><w:numFmt w:val="%s"/><w:lvlText w:val="%s"/>`+
				`<w:lvlJc w:val="left"/><w:pPr><w:ind w:left="%d" w:hanging="360"/></w:pPr>`,
				level, format, text, (level+1)*indentTwips)
			if num == numUnchecked || num == numChecked {
				_, _ = w.WriteString(`<w:rPr><w:rFonts w:ascii="Segoe UI Symbol" w:hAnsi="Segoe UI Symbol" w:eastAsia="Segoe UI Symbol" w:cs="Segoe UI Symbol"/></w:rPr>`)
			}
			_, _ = w.WriteString(`</w:lvl>`)
		}
		_, _ = w.WriteString(`</w:abstractNum>`)
	}
	for num := numBullet; num < firstOrderedNum; num++ {
		_, _ = fmt.Fprintf(w, `<w:num w:numId="%d"><w:abstractNumId w:val="%d"/></w:num>`, num, num)
	}
	for i := range d.orderedLists {
		_, _ = fmt.Fprintf(w, `<w:num w:numId="%d"><w:abstractNumId w:val="%d"/>`+
			`<w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride></w:num>`, firstOrderedNum+i, firstOrderedNum)
	}
	_, _ = w.WriteString(`</w:numbering>`)
}
