package feeds

import (
	"bytes"
	"encoding/json"
	"encoding/xml"
	"html"
	"io"
	"mime"
	"regexp"
	"strings"
	"time"

	"golang.org/x/net/html/charset"
)

type parsedFeed struct {
	Title    string
	SiteLink string
	Icon     string
	Author   string
	Entries  []parsedEntry
}

type parsedEntry struct {
	GUID        string
	URL         string
	Title       string
	Author      string
	PublishedAt *time.Time
	Content     string
	IsHTML      bool
}

var xmlDeclEncodingRe = regexp.MustCompile(`(?is)^(\s*<\?xml\b[^?>]*?)\s+encoding\s*=\s*(?:"[^"]*"|'[^']*')([^?>]*\?>)`)

// parseFeedDocument parses RSS 2.0, Atom 1.0, RDF/RSS 1.0, or JSON Feed 1.0/1.1.
// Malformed XML is tolerated where possible (HTML entities, unescaped &,
// auto-closed HTML tags, BOMs, and non-UTF-8 charsets); unrecoverable or
// unrecognized documents return ErrParseFailed.
func parseFeedDocument(body []byte, contentType string) (parsedFeed, error) {
	raw, hadPrologEncoding, err := normalizeFeedEncoding(body, contentType)
	if err != nil {
		return parsedFeed{}, ErrParseFailed
	}

	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return parsedFeed{}, ErrParseFailed
	}

	if looksLikeJSONFeed(trimmed, contentType) {
		return parseJSONFeed(trimmed)
	}
	return parseXMLFeed(raw, hadPrologEncoding)
}

func normalizeFeedEncoding(body []byte, contentType string) ([]byte, bool, error) {
	if len(body) == 0 {
		return nil, false, ErrParseFailed
	}
	// Strip UTF-8 BOM.
	body = bytes.TrimPrefix(body, []byte{0xEF, 0xBB, 0xBF})

	// Transcode UTF-16 BOM documents to UTF-8 up front and strip any
	// encoding="..." from the XML prolog so xml.Decoder does not re-decode.
	var utf16Label string
	switch {
	case bytes.HasPrefix(body, []byte{0xFE, 0xFF}):
		utf16Label = "utf-16be"
		body = body[2:]
	case bytes.HasPrefix(body, []byte{0xFF, 0xFE}):
		utf16Label = "utf-16le"
		body = body[2:]
	}
	if utf16Label != "" {
		r, err := charset.NewReaderLabel(utf16Label, bytes.NewReader(body))
		if err != nil {
			return nil, false, err
		}
		decoded, err := io.ReadAll(r)
		if err != nil {
			return nil, false, err
		}
		decoded = bytes.TrimPrefix(decoded, []byte{0xEF, 0xBB, 0xBF})
		decoded = xmlDeclEncodingRe.ReplaceAll(decoded, []byte("$1$2"))
		return decoded, false, nil
	}

	hadPrologEncoding := hasXMLEncodingProlog(body)
	if !hadPrologEncoding {
		if label := charsetFromContentType(contentType); label != "" && !isUTF8Charset(label) {
			r, err := charset.NewReaderLabel(label, bytes.NewReader(body))
			if err != nil {
				return nil, false, err
			}
			decoded, err := io.ReadAll(r)
			if err != nil {
				return nil, false, err
			}
			return decoded, false, nil
		}
	}
	return body, hadPrologEncoding, nil
}

func hasXMLEncodingProlog(body []byte) bool {
	head := body
	if len(head) > 512 {
		head = head[:512]
	}
	return xmlDeclEncodingRe.Match(head)
}

func charsetFromContentType(contentType string) string {
	if strings.TrimSpace(contentType) == "" {
		return ""
	}
	_, params, err := mime.ParseMediaType(contentType)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(params["charset"])
}

func isUTF8Charset(label string) bool {
	lower := strings.ToLower(strings.TrimSpace(label))
	return lower == "utf-8" || lower == "utf8"
}

func looksLikeJSONFeed(trimmed []byte, contentType string) bool {
	mt := mediaType(contentType)
	if mt == "application/feed+json" || mt == "application/json" || strings.HasSuffix(mt, "+json") {
		return true
	}
	if strings.Contains(mt, "xml") || strings.Contains(mt, "html") {
		return false
	}
	return len(trimmed) > 0 && trimmed[0] == '{'
}

type jsonFeedDoc struct {
	Version     string           `json:"version"`
	Title       string           `json:"title"`
	HomePageURL string           `json:"home_page_url"`
	Icon        string           `json:"icon"`
	Favicon     string           `json:"favicon"`
	Author      *jsonFeedAuthor  `json:"author"`
	Authors     []jsonFeedAuthor `json:"authors"`
	Items       []jsonFeedItem   `json:"items"`
}

type jsonFeedAuthor struct {
	Name string `json:"name"`
}

type jsonFeedItem struct {
	ID            string           `json:"id"`
	URL           string           `json:"url"`
	ExternalURL   string           `json:"external_url"`
	Title         string           `json:"title"`
	ContentHTML   string           `json:"content_html"`
	ContentText   string           `json:"content_text"`
	Summary       string           `json:"summary"`
	DatePublished string           `json:"date_published"`
	DateModified  string           `json:"date_modified"`
	Author        *jsonFeedAuthor  `json:"author"`
	Authors       []jsonFeedAuthor `json:"authors"`
}

func parseJSONFeed(body []byte) (parsedFeed, error) {
	var doc jsonFeedDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return parsedFeed{}, ErrParseFailed
	}
	ver := strings.TrimSpace(doc.Version)
	if !strings.HasPrefix(ver, "https://jsonfeed.org/version/1") && !strings.HasPrefix(ver, "http://jsonfeed.org/version/1") {
		return parsedFeed{}, ErrParseFailed
	}
	feedAuthor := jsonAuthorName(doc.Author, doc.Authors)
	icon := strings.TrimSpace(doc.Icon)
	if icon == "" {
		icon = strings.TrimSpace(doc.Favicon)
	}
	out := parsedFeed{
		Title:    strings.TrimSpace(doc.Title),
		SiteLink: strings.TrimSpace(doc.HomePageURL),
		Icon:     icon,
		Author:   feedAuthor,
		Entries:  make([]parsedEntry, 0, len(doc.Items)),
	}
	for _, item := range doc.Items {
		itemURL := strings.TrimSpace(item.URL)
		if itemURL == "" {
			itemURL = strings.TrimSpace(item.ExternalURL)
		}
		author := jsonAuthorName(item.Author, item.Authors)
		if author == "" {
			author = feedAuthor
		}
		pub := parseFeedTime(item.DatePublished)
		if pub == nil {
			pub = parseFeedTime(item.DateModified)
		}
		var content string
		var isHTML bool
		switch {
		case strings.TrimSpace(item.ContentHTML) != "":
			content = item.ContentHTML
			isHTML = true
		case strings.TrimSpace(item.ContentText) != "":
			content = item.ContentText
		case strings.TrimSpace(item.Summary) != "":
			content = item.Summary
		}
		out.Entries = append(out.Entries, parsedEntry{
			GUID:        strings.TrimSpace(item.ID),
			URL:         itemURL,
			Title:       strings.TrimSpace(item.Title),
			Author:      author,
			PublishedAt: pub,
			Content:     content,
			IsHTML:      isHTML,
		})
	}
	return out, nil
}

func jsonAuthorName(single *jsonFeedAuthor, many []jsonFeedAuthor) string {
	for _, a := range many {
		if name := strings.TrimSpace(a.Name); name != "" {
			return name
		}
	}
	if single != nil {
		return strings.TrimSpace(single.Name)
	}
	return ""
}

// feedXMLAutoClose mirrors xml.HTMLAutoClose except "link", because RSS 2.0
// and RDF/RSS 1.0 carry URLs as text content inside <link>...</link>.
var feedXMLAutoClose = func() []string {
	out := make([]string, 0, len(xml.HTMLAutoClose))
	for _, tag := range xml.HTMLAutoClose {
		if tag != "link" {
			out = append(out, tag)
		}
	}
	return out
}()

func parseXMLFeed(body []byte, hadPrologEncoding bool) (parsedFeed, error) {
	var reader io.Reader = bytes.NewReader(body)
	if !hadPrologEncoding {
		reader = &xmlControlFilterReader{r: reader}
	}
	dec := xml.NewDecoder(reader)
	dec.Strict = false
	dec.AutoClose = feedXMLAutoClose
	dec.Entity = xml.HTMLEntity
	dec.CharsetReader = func(label string, input io.Reader) (io.Reader, error) {
		r, err := charset.NewReaderLabel(label, input)
		if err != nil {
			return nil, err
		}
		return &xmlControlFilterReader{r: r}, nil
	}

	for {
		tok, err := dec.Token()
		if err != nil {
			return parsedFeed{}, ErrParseFailed
		}
		se, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		switch strings.ToLower(se.Name.Local) {
		case "rss":
			return parseRSS2(dec)
		case "feed":
			return parseAtom1(dec)
		case "rdf":
			return parseRDF1(dec)
		default:
			return parsedFeed{}, ErrParseFailed
		}
	}
}

func parseRSS2(dec *xml.Decoder) (parsedFeed, error) {
	var out parsedFeed
	sawChannel := false
	for {
		tok, err := dec.Token()
		if err != nil {
			if err == io.EOF && sawChannel {
				return out, nil
			}
			return parsedFeed{}, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "channel") {
				sawChannel = true
				if err := parseRSSChannel(dec, &out); err != nil {
					return parsedFeed{}, err
				}
			} else if err := dec.Skip(); err != nil {
				return parsedFeed{}, ErrParseFailed
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "rss") {
				if !sawChannel {
					return parsedFeed{}, ErrParseFailed
				}
				return out, nil
			}
		}
	}
}

func parseRSSChannel(dec *xml.Decoder, out *parsedFeed) error {
	var atomAltLink string
	var itunesIcon string
	for {
		tok, err := dec.Token()
		if err != nil {
			return ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch {
			case local == "item":
				entry, err := parseRSSItem(dec, t)
				if err != nil {
					return err
				}
				out.Entries = append(out.Entries, entry)
			case local == "title" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.Title == "" {
					out.Title = text
				}
			case local == "link" && isAtomSpace(t.Name.Space):
				rel := strings.ToLower(attrValue(t.Attr, "rel"))
				href := attrValue(t.Attr, "href")
				if (rel == "" || rel == "alternate") && href != "" && atomAltLink == "" {
					atomAltLink = href
				}
				if err := dec.Skip(); err != nil {
					return ErrParseFailed
				}
			case local == "link" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.SiteLink == "" && text != "" {
					out.SiteLink = text
				}
			case local == "image" && !isPrefixedExt(t.Name):
				imgURL, err := parseRSSImage(dec)
				if err != nil {
					return err
				}
				if out.Icon == "" && imgURL != "" {
					out.Icon = imgURL
				}
			case local == "image" && isITunesSpace(t.Name.Space):
				if href := attrValue(t.Attr, "href"); href != "" && itunesIcon == "" {
					itunesIcon = href
				}
				if err := dec.Skip(); err != nil {
					return ErrParseFailed
				}
			case (local == "creator" && isDCSpace(t.Name.Space)) || (local == "managingeditor" && !isPrefixedExt(t.Name)):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.Author == "" {
					out.Author = text
				}
			default:
				if err := dec.Skip(); err != nil {
					return ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "channel") {
				if out.SiteLink == "" {
					out.SiteLink = atomAltLink
				}
				if out.Icon == "" {
					out.Icon = itunesIcon
				}
				for i := range out.Entries {
					if out.Entries[i].Author == "" {
						out.Entries[i].Author = out.Author
					}
				}
				return nil
			}
		}
	}
}

func parseRSSImage(dec *xml.Decoder) (string, error) {
	var urlVal string
	for {
		tok, err := dec.Token()
		if err != nil {
			return "", ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "url") {
				text, err := readElementText(dec)
				if err != nil {
					return "", err
				}
				if urlVal == "" {
					urlVal = text
				}
			} else if err := dec.Skip(); err != nil {
				return "", ErrParseFailed
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "image") {
				return urlVal, nil
			}
		}
	}
}

func parseRSSItem(dec *xml.Decoder, start xml.StartElement) (parsedEntry, error) {
	var entry parsedEntry
	entry.IsHTML = true
	about := attrValue(start.Attr, "about")
	var dcCreator, rssAuthor, dcDate, encodedContent, description, atomAltLink string
	var guidIsPermaLink = true

	for {
		tok, err := dec.Token()
		if err != nil {
			return parsedEntry{}, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch {
			case local == "guid":
				if strings.EqualFold(attrValue(t.Attr, "isPermaLink"), "false") {
					guidIsPermaLink = false
				}
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.GUID == "" {
					entry.GUID = text
				}
			case local == "link" && isAtomSpace(t.Name.Space):
				rel := strings.ToLower(attrValue(t.Attr, "rel"))
				href := attrValue(t.Attr, "href")
				if (rel == "" || rel == "alternate") && href != "" && atomAltLink == "" {
					atomAltLink = href
				}
				if err := dec.Skip(); err != nil {
					return parsedEntry{}, ErrParseFailed
				}
			case local == "link" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.URL == "" {
					entry.URL = text
				}
			case local == "title" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.Title == "" {
					entry.Title = text
				}
			case local == "creator" && isDCSpace(t.Name.Space):
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if dcCreator == "" {
					dcCreator = text
				}
			case local == "author" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if rssAuthor == "" {
					rssAuthor = text
				}
			case local == "pubdate":
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.PublishedAt == nil {
					entry.PublishedAt = parseFeedTime(text)
				}
			case local == "date" && isDCSpace(t.Name.Space):
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if dcDate == "" {
					dcDate = text
				}
			case local == "encoded" && isContentSpace(t.Name.Space):
				body, _, err := readElementContent(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if encodedContent == "" {
					encodedContent = body
				}
			case local == "description" && !isPrefixedExt(t.Name):
				body, _, err := readElementContent(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if description == "" {
					description = body
				}
			default:
				if err := dec.Skip(); err != nil {
					return parsedEntry{}, ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "item") {
				if entry.URL == "" {
					entry.URL = atomAltLink
				}
				if entry.GUID == "" && about != "" {
					entry.GUID = about
				}
				if entry.URL == "" && about != "" {
					entry.URL = about
				}
				if entry.URL == "" && guidIsPermaLink && (strings.HasPrefix(entry.GUID, "http://") || strings.HasPrefix(entry.GUID, "https://")) {
					entry.URL = entry.GUID
				}
				if dcCreator != "" {
					entry.Author = dcCreator
				} else {
					entry.Author = rssAuthor
				}
				if entry.PublishedAt == nil && dcDate != "" {
					entry.PublishedAt = parseFeedTime(dcDate)
				}
				if strings.TrimSpace(encodedContent) != "" {
					entry.Content = encodedContent
				} else {
					entry.Content = description
				}
				return entry, nil
			}
		}
	}
}

func parseAtom1(dec *xml.Decoder) (parsedFeed, error) {
	var out parsedFeed
	var links []atomLink
	var logo string

	for done := false; !done; {
		tok, err := dec.Token()
		if err != nil {
			if err == io.EOF {
				break
			}
			return parsedFeed{}, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch local {
			case "entry":
				entry, err := parseAtomEntry(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				out.Entries = append(out.Entries, entry)
			case "title":
				text, err := readElementText(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				if out.Title == "" {
					out.Title = text
				}
			case "link":
				links = append(links, readAtomLink(t))
				if err := dec.Skip(); err != nil {
					return parsedFeed{}, ErrParseFailed
				}
			case "icon":
				text, err := readElementText(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				if out.Icon == "" {
					out.Icon = text
				}
			case "logo":
				text, err := readElementText(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				if logo == "" {
					logo = text
				}
			case "author":
				author, err := parseAtomAuthor(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				if out.Author == "" {
					out.Author = author
				}
			default:
				if err := dec.Skip(); err != nil {
					return parsedFeed{}, ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "feed") {
				done = true
			}
		}
	}
	out.SiteLink = pickAtomLink(links)
	if out.Icon == "" {
		out.Icon = logo
	}
	for i := range out.Entries {
		if out.Entries[i].Author == "" {
			out.Entries[i].Author = out.Author
		}
	}
	return out, nil
}

func parseAtomEntry(dec *xml.Decoder) (parsedEntry, error) {
	var entry parsedEntry
	var links []atomLink
	var publishedAt, updatedAt *time.Time
	var contentText, summaryText string
	var contentHTML, summaryHTML, hasContent, hasSummary bool

	for {
		tok, err := dec.Token()
		if err != nil {
			return parsedEntry{}, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch local {
			case "id":
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.GUID == "" {
					entry.GUID = text
				}
			case "title":
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.Title == "" {
					entry.Title = text
				}
			case "link":
				links = append(links, readAtomLink(t))
				if err := dec.Skip(); err != nil {
					return parsedEntry{}, ErrParseFailed
				}
			case "author":
				author, err := parseAtomAuthor(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if entry.Author == "" {
					entry.Author = author
				}
			case "published":
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if publishedAt == nil {
					publishedAt = parseFeedTime(text)
				}
			case "updated":
				text, err := readElementText(dec)
				if err != nil {
					return parsedEntry{}, err
				}
				if updatedAt == nil {
					updatedAt = parseFeedTime(text)
				}
			case "content":
				body, isHTML, err := readAtomBody(dec, attrValue(t.Attr, "type"))
				if err != nil {
					return parsedEntry{}, err
				}
				if !hasContent {
					contentText = body
					contentHTML = isHTML
					hasContent = true
				}
			case "summary":
				body, isHTML, err := readAtomBody(dec, attrValue(t.Attr, "type"))
				if err != nil {
					return parsedEntry{}, err
				}
				if !hasSummary {
					summaryText = body
					summaryHTML = isHTML
					hasSummary = true
				}
			default:
				if err := dec.Skip(); err != nil {
					return parsedEntry{}, ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "entry") {
				entry.URL = pickAtomLink(links)
				if publishedAt != nil {
					entry.PublishedAt = publishedAt
				} else {
					entry.PublishedAt = updatedAt
				}
				if strings.TrimSpace(contentText) != "" {
					entry.Content = contentText
					entry.IsHTML = contentHTML
				} else {
					entry.Content = summaryText
					entry.IsHTML = summaryHTML
				}
				return entry, nil
			}
		}
	}
}

func parseAtomAuthor(dec *xml.Decoder) (string, error) {
	var name string
	for {
		tok, err := dec.Token()
		if err != nil {
			return "", ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "name") {
				text, err := readElementText(dec)
				if err != nil {
					return "", err
				}
				if name == "" {
					name = text
				}
			} else if err := dec.Skip(); err != nil {
				return "", ErrParseFailed
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "author") {
				return name, nil
			}
		}
	}
}

type atomLink struct {
	rel  string
	typ  string
	href string
}

func readAtomLink(se xml.StartElement) atomLink {
	return atomLink{
		rel:  strings.ToLower(strings.TrimSpace(attrValue(se.Attr, "rel"))),
		typ:  mediaType(attrValue(se.Attr, "type")),
		href: strings.TrimSpace(attrValue(se.Attr, "href")),
	}
}

func pickAtomLink(links []atomLink) string {
	var fallback string
	for _, l := range links {
		if l.href == "" {
			continue
		}
		if l.rel == "alternate" && (l.typ == "" || l.typ == "text/html" || l.typ == "application/xhtml+xml") {
			return l.href
		}
		if l.rel == "alternate" && fallback == "" {
			fallback = l.href
		}
	}
	if fallback != "" {
		return fallback
	}
	for _, l := range links {
		if l.href != "" && l.rel == "" {
			return l.href
		}
	}
	return ""
}

func readAtomBody(dec *xml.Decoder, typ string) (string, bool, error) {
	body, sawChildren, err := readElementContent(dec)
	if err != nil {
		return "", false, err
	}
	switch strings.ToLower(strings.TrimSpace(typ)) {
	case "html", "xhtml", "text/html", "application/xhtml+xml":
		return body, true, nil
	case "text", "text/plain":
		return body, false, nil
	default:
		return body, sawChildren, nil
	}
}

func parseRDF1(dec *xml.Decoder) (parsedFeed, error) {
	var out parsedFeed
	sawChannel := false
	for done := false; !done; {
		tok, err := dec.Token()
		if err != nil {
			if err == io.EOF && (sawChannel || len(out.Entries) > 0) {
				break
			}
			return parsedFeed{}, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch local {
			case "channel":
				sawChannel = true
				if err := parseRDFChannel(dec, &out); err != nil {
					return parsedFeed{}, err
				}
			case "image":
				imgURL, err := parseRSSImage(dec)
				if err != nil {
					return parsedFeed{}, err
				}
				if out.Icon == "" && imgURL != "" {
					out.Icon = imgURL
				}
			case "item":
				entry, err := parseRSSItem(dec, t)
				if err != nil {
					return parsedFeed{}, err
				}
				out.Entries = append(out.Entries, entry)
			default:
				if err := dec.Skip(); err != nil {
					return parsedFeed{}, ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "rdf") {
				done = true
			}
		}
	}
	if !sawChannel && len(out.Entries) == 0 {
		return parsedFeed{}, ErrParseFailed
	}
	for i := range out.Entries {
		if out.Entries[i].Author == "" {
			out.Entries[i].Author = out.Author
		}
	}
	return out, nil
}

func parseRDFChannel(dec *xml.Decoder, out *parsedFeed) error {
	for {
		tok, err := dec.Token()
		if err != nil {
			return ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(t.Name.Local)
			switch {
			case local == "title" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.Title == "" {
					out.Title = text
				}
			case local == "link" && !isPrefixedExt(t.Name):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.SiteLink == "" {
					out.SiteLink = text
				}
			case local == "creator" && isDCSpace(t.Name.Space):
				text, err := readElementText(dec)
				if err != nil {
					return err
				}
				if out.Author == "" {
					out.Author = text
				}
			default:
				if err := dec.Skip(); err != nil {
					return ErrParseFailed
				}
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "channel") {
				return nil
			}
		}
	}
}

func readElementText(dec *xml.Decoder) (string, error) {
	var buf strings.Builder
	depth := 1
	for depth > 0 {
		tok, err := dec.Token()
		if err != nil {
			return "", ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			depth++
		case xml.EndElement:
			depth--
		case xml.CharData:
			buf.Write(t)
		}
	}
	return strings.TrimSpace(buf.String()), nil
}

var htmlVoidElements = map[string]bool{
	"area": true, "base": true, "br": true, "col": true, "embed": true,
	"hr": true, "img": true, "input": true, "link": true, "meta": true,
	"source": true, "track": true, "wbr": true,
}

func readElementContent(dec *xml.Decoder) (string, bool, error) {
	var rawBuf strings.Builder
	var htmlBuf strings.Builder
	sawChildren := false
	depth := 1

	for depth > 0 {
		tok, err := dec.Token()
		if err != nil {
			return "", false, ErrParseFailed
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if !sawChildren {
				sawChildren = true
				htmlBuf.WriteString(html.EscapeString(rawBuf.String()))
			}
			depth++
			tag := strings.ToLower(t.Name.Local)
			htmlBuf.WriteByte('<')
			htmlBuf.WriteString(tag)
			for _, a := range t.Attr {
				if strings.EqualFold(a.Name.Local, "xmlns") || strings.EqualFold(a.Name.Space, "xmlns") {
					continue
				}
				htmlBuf.WriteByte(' ')
				htmlBuf.WriteString(a.Name.Local)
				htmlBuf.WriteString(`="`)
				htmlBuf.WriteString(html.EscapeString(a.Value))
				htmlBuf.WriteByte('"')
			}
			htmlBuf.WriteByte('>')
		case xml.EndElement:
			depth--
			if depth > 0 {
				tag := strings.ToLower(t.Name.Local)
				if !htmlVoidElements[tag] {
					htmlBuf.WriteString("</")
					htmlBuf.WriteString(tag)
					htmlBuf.WriteByte('>')
				}
			}
		case xml.CharData:
			if sawChildren {
				htmlBuf.WriteString(html.EscapeString(string(t)))
			} else {
				rawBuf.Write(t)
			}
		}
	}
	if sawChildren {
		return htmlBuf.String(), true, nil
	}
	return rawBuf.String(), false, nil
}

func attrValue(attrs []xml.Attr, local string) string {
	for _, a := range attrs {
		if strings.EqualFold(a.Name.Local, local) {
			return a.Value
		}
	}
	return ""
}

func isAtomSpace(space string) bool {
	s := strings.ToLower(space)
	return s == "http://www.w3.org/2005/atom" || s == "atom"
}

func isDCSpace(space string) bool {
	s := strings.ToLower(space)
	return s == "dc" || strings.Contains(s, "purl.org/dc/")
}

func isContentSpace(space string) bool {
	s := strings.ToLower(space)
	return s == "content" || strings.Contains(s, "purl.org/rss/1.0/modules/content")
}

func isITunesSpace(space string) bool {
	s := strings.ToLower(space)
	return s == "itunes" || strings.Contains(s, "itunes.com/dtds/podcast")
}

func isPrefixedExt(name xml.Name) bool {
	s := strings.ToLower(strings.TrimSuffix(name.Space, "/"))
	if s == "" || isAtomSpace(s) || s == "http://purl.org/rss/1.0" {
		return false
	}
	return true
}

// xmlControlFilterReader replaces ASCII control bytes forbidden by XML 1.0
// (except tab, LF, CR) with spaces so broken real-world feeds do not abort
// xml.Decoder.
type xmlControlFilterReader struct {
	r io.Reader
}

func (f *xmlControlFilterReader) Read(p []byte) (int, error) {
	n, err := f.r.Read(p)
	for i := 0; i < n; i++ {
		b := p[i]
		if b < 0x20 && b != '\t' && b != '\n' && b != '\r' {
			p[i] = ' '
		}
	}
	return n, err
}

var feedTimeLayouts = []string{
	time.RFC3339Nano,
	time.RFC3339,
	time.RFC1123Z,
	time.RFC1123,
	time.RFC822Z,
	time.RFC822,
	time.RFC850,
	time.ANSIC,
	time.UnixDate,
	time.RubyDate,
	"Mon, 2 Jan 2006 15:04:05 -0700",
	"Mon, 2 Jan 2006 15:04:05 MST",
	"Mon, 2 Jan 2006 15:04:05 -0700 (MST)",
	"Mon, 02 Jan 2006 15:04:05 -0700 (MST)",
	"Mon, 2 Jan 2006 15:04 -0700",
	"Mon, 2 Jan 2006 15:04 MST",
	"2 Jan 2006 15:04:05 -0700",
	"2 Jan 2006 15:04:05 MST",
	"2006-01-02T15:04:05-0700",
	"2006-01-02T15:04:05",
	"2006-01-02 15:04:05Z07:00",
	"2006-01-02 15:04:05 -0700",
	"2006-01-02 15:04:05-07:00",
	"2006-01-02 15:04:05 MST",
	"2006-01-02 15:04:05",
	"2006-01-02",
}

func parseFeedTime(raw string) *time.Time {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil
	}
	if strings.HasSuffix(s, " UT") {
		s = strings.TrimSuffix(s, " UT") + " +0000"
	}
	for _, layout := range feedTimeLayouts {
		if t, err := time.Parse(layout, s); err == nil {
			utc := t.UTC()
			return &utc
		}
	}
	return nil
}
