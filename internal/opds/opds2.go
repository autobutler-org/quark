package opds

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"mime"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/gin-gonic/gin"
)

const (
	mediaTypeOPDS2   = "application/opds+json"
	contentTypeOPDS2 = "application/opds+json; charset=utf-8"

	relPrevious    = "previous"
	schemaBookType = "http://schema.org/Book"

	opds2CursorPrefix     = "v2:"
	maxOPDS2CursorHistory = 16
)

type opds2Feed struct {
	Metadata     opds2FeedMetadata   `json:"metadata"`
	Links        []opds2Link         `json:"links"`
	Navigation   *[]opds2Link        `json:"navigation,omitempty"`
	Publications *[]opds2Publication `json:"publications,omitempty"`
}

type opds2FeedMetadata struct {
	Title         string `json:"title"`
	Subtitle      string `json:"subtitle,omitempty"`
	Modified      string `json:"modified"`
	NumberOfItems *int   `json:"numberOfItems,omitempty"`
	ItemsPerPage  int    `json:"itemsPerPage,omitempty"`
	CurrentPage   int    `json:"currentPage,omitempty"`
}

type opds2Link struct {
	Rel        string               `json:"rel,omitempty"`
	Href       string               `json:"href"`
	Type       string               `json:"type,omitempty"`
	Title      string               `json:"title,omitempty"`
	Templated  bool                 `json:"templated,omitempty"`
	Properties *opds2LinkProperties `json:"properties,omitempty"`
}

type opds2LinkProperties struct {
	NumberOfItems *int `json:"numberOfItems,omitempty"`
}

type opds2Publication struct {
	Metadata opds2PubMetadata `json:"metadata"`
	Links    []opds2Link      `json:"links"`
	Images   []opds2Link      `json:"images,omitempty"`
}

type opds2PubMetadata struct {
	Type          string          `json:"@type"`
	Title         string          `json:"title"`
	Identifier    string          `json:"identifier"`
	Modified      string          `json:"modified"`
	Author        []string        `json:"author,omitempty"`
	Publisher     string          `json:"publisher,omitempty"`
	Language      string          `json:"language,omitempty"`
	NumberOfPages int             `json:"numberOfPages,omitempty"`
	BelongsTo     *opds2BelongsTo `json:"belongsTo,omitempty"`
	Description   string          `json:"description,omitempty"`
}

type opds2BelongsTo struct {
	Series *opds2Series `json:"series,omitempty"`
}

type opds2Series struct {
	Name     string   `json:"name"`
	Position *float64 `json:"position,omitempty"`
}

// opds2Cursor wraps a CatalogService keyset cursor with bounded previous-page
// history and 1-based page number so OPDS 2.0 feeds emit both next and
// previous links alongside currentPage metadata.
type opds2Cursor struct {
	Raw  string   `json:"-"`
	Cur  string   `json:"c"`
	Prev []string `json:"p,omitempty"`
	Page int      `json:"n"`
}

func encodeOPDS2Cursor(cur opds2Cursor) string {
	data, _ := json.Marshal(cur)
	return base64.RawURLEncoding.EncodeToString(append([]byte(opds2CursorPrefix), data...))
}

func decodeOPDS2Cursor(raw string) (opds2Cursor, error) {
	if raw == "" {
		return opds2Cursor{Page: 1}, nil
	}
	decoded, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return opds2Cursor{}, books.ErrInvalidCursor
	}
	if !bytes.HasPrefix(decoded, []byte(opds2CursorPrefix)) {
		// Accept raw CatalogService keyset cursors (for example when a client
		// follows an OPDS 1.2 cursor with Accept: application/opds+json);
		// CatalogService validates the underlying keyset cursor.
		return opds2Cursor{
			Raw:  raw,
			Cur:  raw,
			Prev: []string{""},
			Page: 2,
		}, nil
	}
	var cur opds2Cursor
	if err := json.Unmarshal(decoded[len(opds2CursorPrefix):], &cur); err != nil {
		return opds2Cursor{}, books.ErrInvalidCursor
	}
	if cur.Cur == "" || cur.Page < 2 || len(cur.Prev) > maxOPDS2CursorHistory {
		return opds2Cursor{}, books.ErrInvalidCursor
	}
	for i, p := range cur.Prev {
		if p == "" && i != 0 {
			return opds2Cursor{}, books.ErrInvalidCursor
		}
	}
	cur.Raw = raw
	return cur, nil
}

func (cur opds2Cursor) prevCursorParam() (string, bool) {
	if cur.Page <= 1 {
		return "", false
	}
	if cur.Page == 2 || len(cur.Prev) == 0 {
		return "", true
	}
	prevBackend := cur.Prev[len(cur.Prev)-1]
	if prevBackend == "" {
		return "", true
	}
	return encodeOPDS2Cursor(opds2Cursor{
		Cur:  prevBackend,
		Prev: cur.Prev[:len(cur.Prev)-1],
		Page: cur.Page - 1,
	}), true
}

func (cur opds2Cursor) nextCursorParam(nextBackend string) string {
	if nextBackend == "" {
		return ""
	}
	var nextPrev []string
	if cur.Page <= 1 {
		nextPrev = []string{""}
	} else {
		nextPrev = append(slices.Clone(cur.Prev), cur.Cur)
		if len(nextPrev) > maxOPDS2CursorHistory {
			nextPrev = nextPrev[len(nextPrev)-maxOPDS2CursorHistory:]
		}
	}
	return encodeOPDS2Cursor(opds2Cursor{
		Cur:  nextBackend,
		Prev: nextPrev,
		Page: max(cur.Page, 1) + 1,
	})
}

func loadBookFeedPage(c *gin.Context, v2 bool, fetch func(cursor string) (PageResult, error)) (PageResult, opds2Cursor, bool) {
	rawCursor := c.Query("cursor")
	if !v2 {
		page, err := fetch(rawCursor)
		if handleCatalogPageErr(c, err) {
			return PageResult{}, opds2Cursor{}, false
		}
		return page, opds2Cursor{}, true
	}
	cur, err := decodeOPDS2Cursor(rawCursor)
	if handleCatalogPageErr(c, err) {
		return PageResult{}, opds2Cursor{}, false
	}
	page, err := fetch(cur.Cur)
	if handleCatalogPageErr(c, err) {
		return PageResult{}, opds2Cursor{}, false
	}
	return page, cur, true
}

// prefersOPDS2 reports whether an HTTP Accept header explicitly requests and
// prefers application/opds+json over Atom 1.2 XML. Wildcards (*/*,
// application/*), browser defaults, and empty headers return false so OPDS 1.2
// e-ink clients never regress.
func prefersOPDS2(accept string) bool {
	if strings.TrimSpace(accept) == "" {
		return false
	}
	var (
		hasOPDS2 bool
		opds2Q   float64
		opds2Pos int
		hasAtom  bool
		atomQ    float64
		atomPos  int
	)
	for idx, part := range strings.Split(accept, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		mediaType, params, err := mime.ParseMediaType(part)
		if err != nil {
			continue
		}
		q := 1.0
		if qStr, ok := params["q"]; ok {
			parsed, err := strconv.ParseFloat(strings.TrimSpace(qStr), 64)
			if err != nil || parsed <= 0 || parsed > 1 {
				continue
			}
			q = parsed
		}
		switch mediaType {
		case mediaTypeOPDS2:
			if !hasOPDS2 || q > opds2Q {
				hasOPDS2 = true
				opds2Q = q
				opds2Pos = idx
			}
		case "application/atom+xml":
			if !hasAtom || q > atomQ {
				hasAtom = true
				atomQ = q
				atomPos = idx
			}
		}
	}
	if !hasOPDS2 {
		return false
	}
	if !hasAtom {
		return true
	}
	if opds2Q != atomQ {
		return opds2Q > atomQ
	}
	return opds2Pos < atomPos
}

func (h *handler) serveFeed(forceV2 bool, fn func(*gin.Context, bool)) gin.HandlerFunc {
	return func(c *gin.Context) {
		v2 := forceV2 || prefersOPDS2(strings.Join(c.Request.Header.Values("Accept"), ", "))
		fn(c, v2)
	}
}

func writeOPDS2(c *gin.Context, status int, feed opds2Feed) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(feed); err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Data(status, contentTypeOPDS2, buf.Bytes())
}

func opds2FeedLinks(selfHref, prevHref, nextHref string) []opds2Link {
	links := []opds2Link{
		{Rel: relSelf, Href: selfHref, Type: mediaTypeOPDS2},
		{Rel: relStart, Href: CatalogV2Prefix, Type: mediaTypeOPDS2},
		{
			Rel:       relSearch,
			Href:      CatalogV2Prefix + "/search{?q}",
			Type:      mediaTypeOPDS2,
			Title:     "Search Quark Books",
			Templated: true,
		},
	}
	if prevHref != "" {
		links = append(links, opds2Link{Rel: relPrevious, Href: prevHref, Type: mediaTypeOPDS2})
	}
	if nextHref != "" {
		links = append(links, opds2Link{Rel: relNext, Href: nextHref, Type: mediaTypeOPDS2})
	}
	return links
}

func buildFeedHref(basePath string, extraQuery url.Values, cursor string) string {
	q := url.Values{}
	for k, vs := range extraQuery {
		for _, v := range vs {
			q.Add(k, v)
		}
	}
	if cursor != "" {
		q.Set("cursor", cursor)
	}
	if encoded := q.Encode(); encoded != "" {
		return basePath + "?" + encoded
	}
	return basePath
}

func offsetPaginationLinks(basePath, rawCursor, nextCursor string) (selfHref, prevHref, nextHref string, currentPage int) {
	offset, _ := decodeOffsetCursor(rawCursor)
	currentPage = offset/defaultPageSize + 1
	selfHref = cursorHref(basePath, rawCursor)
	if offset > 0 {
		if offset <= defaultPageSize {
			prevHref = basePath
		} else {
			prevHref = cursorHref(basePath, encodeOffsetCursor(offset-defaultPageSize))
		}
	}
	if nextCursor != "" {
		nextHref = cursorHref(basePath, nextCursor)
	}
	return selfHref, prevHref, nextHref, currentPage
}

func bookToOPDS2Publication(lb books.LibraryBook) opds2Publication {
	b := lb.Book
	title := b.Title
	if title == "" {
		title = downloadFilename(b.RelPath)
	}

	var authors []string
	for _, a := range b.Authors {
		if a != "" {
			authors = append(authors, a)
		}
	}

	var belongsTo *opds2BelongsTo
	if b.Series != "" {
		s := &opds2Series{Name: b.Series}
		if b.SeriesIndex > 0 {
			pos := b.SeriesIndex
			s.Position = &pos
		}
		belongsTo = &opds2BelongsTo{Series: s}
	}

	var pages int
	if b.PageCount > 0 {
		pages = b.PageCount
	}

	filename := downloadFilename(b.RelPath)
	links := []opds2Link{
		{
			Rel:  relAcquisition,
			Href: fmt.Sprintf("%s/books/%d/download/%s", CatalogPrefix, b.ID, url.PathEscape(filename)),
			Type: MIMETypeForBook(b.Format, b.RelPath),
		},
	}

	var images []opds2Link
	if b.Cover.Kind != books.CoverNone {
		v := url.QueryEscape(bookCoverVersion(b))
		images = []opds2Link{
			{
				Rel:  relImage,
				Href: fmt.Sprintf("%s/books/%d/cover?v=%s", CatalogPrefix, b.ID, v),
				Type: "image/jpeg",
			},
			{
				Rel:  relThumbnail,
				Href: fmt.Sprintf("%s/books/%d/thumbnail?v=%s", CatalogPrefix, b.ID, v),
				Type: "image/jpeg",
			},
		}
	}

	return opds2Publication{
		Metadata: opds2PubMetadata{
			Type:          schemaBookType,
			Title:         title,
			Identifier:    fmt.Sprintf("urn:quark:book:%d", b.ID),
			Modified:      bookUpdated(b).Format(time.RFC3339),
			Author:        authors,
			Publisher:     b.Publisher,
			Language:      b.Language,
			NumberOfPages: pages,
			BelongsTo:     belongsTo,
			Description:   b.Description,
		},
		Links:  links,
		Images: images,
	}
}

func booksToOPDS2Publications(list []books.LibraryBook) ([]opds2Publication, time.Time) {
	pubs := make([]opds2Publication, 0, len(list))
	var newest time.Time
	for _, lb := range list {
		u := bookUpdated(lb.Book)
		if u.After(newest) {
			newest = u
		}
		pubs = append(pubs, bookToOPDS2Publication(lb))
	}
	if newest.IsZero() {
		newest = time.Now().UTC()
	}
	return pubs, newest
}

func renderOPDS2SimpleNavigationFeed(c *gin.Context, title, selfHref string, modified time.Time, indexing bool, nav []opds2Link) {
	if modified.IsZero() {
		modified = time.Now().UTC()
	}
	if nav == nil {
		nav = []opds2Link{}
	}
	meta := opds2FeedMetadata{
		Title:    title,
		Modified: modified.UTC().Format(time.RFC3339),
	}
	if indexing {
		meta.Subtitle = indexingSubtitle
	} else {
		n := len(nav)
		meta.NumberOfItems = &n
	}
	writeOPDS2(c, http.StatusOK, opds2Feed{
		Metadata:   meta,
		Links:      opds2FeedLinks(selfHref, "", ""),
		Navigation: &nav,
	})
}

func renderOPDS2OffsetNavigationFeed(c *gin.Context, title, basePath, rawCursor, nextCursor string, total *int, modified time.Time, indexing bool, nav []opds2Link) {
	if modified.IsZero() {
		modified = time.Now().UTC()
	}
	if nav == nil {
		nav = []opds2Link{}
	}
	selfHref, prevHref, nextHref, currentPage := offsetPaginationLinks(basePath, rawCursor, nextCursor)
	meta := opds2FeedMetadata{
		Title:         title,
		Modified:      modified.UTC().Format(time.RFC3339),
		NumberOfItems: total,
		ItemsPerPage:  defaultPageSize,
		CurrentPage:   currentPage,
	}
	if indexing {
		meta.Subtitle = indexingSubtitle
	}
	writeOPDS2(c, http.StatusOK, opds2Feed{
		Metadata:   meta,
		Links:      opds2FeedLinks(selfHref, prevHref, nextHref),
		Navigation: &nav,
	})
}

func renderOPDS2PublicationFeed(c *gin.Context, title, basePath string, extraQuery url.Values, page PageResult, cur opds2Cursor) {
	pubs, newest := booksToOPDS2Publications(page.Books)
	selfHref := buildFeedHref(basePath, extraQuery, cur.Raw)
	var prevHref string
	if prevParam, hasPrev := cur.prevCursorParam(); hasPrev {
		prevHref = buildFeedHref(basePath, extraQuery, prevParam)
	}
	var nextHref string
	if nextParam := cur.nextCursorParam(page.NextCursor); nextParam != "" {
		nextHref = buildFeedHref(basePath, extraQuery, nextParam)
	}

	meta := opds2FeedMetadata{
		Title:         title,
		Modified:      newest.UTC().Format(time.RFC3339),
		NumberOfItems: page.Total,
		ItemsPerPage:  defaultPageSize,
		CurrentPage:   max(cur.Page, 1),
	}
	if page.Indexing {
		meta.Subtitle = indexingSubtitle
	}
	writeOPDS2(c, http.StatusOK, opds2Feed{
		Metadata:     meta,
		Links:        opds2FeedLinks(selfHref, prevHref, nextHref),
		Publications: &pubs,
	})
}

func renderOPDS2OffsetPublicationFeed(c *gin.Context, title, basePath, rawCursor string, page PageResult) {
	pubs, newest := booksToOPDS2Publications(page.Books)
	selfHref, prevHref, nextHref, currentPage := offsetPaginationLinks(basePath, rawCursor, page.NextCursor)
	meta := opds2FeedMetadata{
		Title:         title,
		Modified:      newest.UTC().Format(time.RFC3339),
		NumberOfItems: page.Total,
		ItemsPerPage:  defaultPageSize,
		CurrentPage:   currentPage,
	}
	if page.Indexing {
		meta.Subtitle = indexingSubtitle
	}
	writeOPDS2(c, http.StatusOK, opds2Feed{
		Metadata:     meta,
		Links:        opds2FeedLinks(selfHref, prevHref, nextHref),
		Publications: &pubs,
	})
}
