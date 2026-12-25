package opds

// cspell:ignore XMLNSDC XMLNSOPDS

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/gin-gonic/gin"
)

const (
	contentTypeNavigation  = "application/atom+xml;profile=opds-catalog;kind=navigation;charset=utf-8"
	contentTypeAcquisition = "application/atom+xml;profile=opds-catalog;kind=acquisition;charset=utf-8"
	contentTypeOpenSearch  = "application/opensearchdescription+xml;charset=utf-8"

	relStart       = "start"
	relSelf        = "self"
	relNext        = "next"
	relSearch      = "search"
	relSubsection  = "subsection"
	relAcquisition = "http://opds-spec.org/acquisition"
	relImage       = "http://opds-spec.org/image"
	relThumbnail   = "http://opds-spec.org/image/thumbnail"
	relSortNew     = "http://opds-spec.org/sort/new"

	indexingSubtitle = "Your library is still being indexed."
)

type atomFeed struct {
	XMLName   xml.Name    `xml:"http://www.w3.org/2005/Atom feed"`
	XMLNSDC   string      `xml:"xmlns:dc,attr"`
	XMLNSOPDS string      `xml:"xmlns:opds,attr"`
	ID        string      `xml:"id"`
	Title     string      `xml:"title"`
	Subtitle  string      `xml:"subtitle,omitempty"`
	Updated   string      `xml:"updated"`
	Links     []atomLink  `xml:"link"`
	Entries   []atomEntry `xml:"entry"`
}

type atomLink struct {
	Rel   string `xml:"rel,attr"`
	Href  string `xml:"href,attr"`
	Type  string `xml:"type,attr,omitempty"`
	Title string `xml:"title,attr,omitempty"`
}

type atomEntry struct {
	ID          string         `xml:"id"`
	Title       string         `xml:"title"`
	Updated     string         `xml:"updated"`
	Authors     []atomAuthor   `xml:"author,omitempty"`
	Summary     *atomText      `xml:"summary,omitempty"`
	Content     *atomText      `xml:"content,omitempty"`
	Categories  []atomCategory `xml:"category,omitempty"`
	Language    string         `xml:"dc:language,omitempty"`
	Publisher   string         `xml:"dc:publisher,omitempty"`
	Issued      string         `xml:"dc:issued,omitempty"`
	Identifiers []string       `xml:"dc:identifier,omitempty"`
	Links       []atomLink     `xml:"link"`
}

type atomAuthor struct {
	Name string `xml:"name"`
}

type atomText struct {
	Type string `xml:"type,attr"`
	Body string `xml:",chardata"`
}

type atomCategory struct {
	Term   string `xml:"term,attr"`
	Label  string `xml:"label,attr,omitempty"`
	Scheme string `xml:"scheme,attr,omitempty"`
}

type openSearchDescription struct {
	XMLName     xml.Name        `xml:"http://a9.com/-/spec/opensearch/1.1/ OpenSearchDescription"`
	ShortName   string          `xml:"ShortName"`
	Description string          `xml:"Description"`
	InputEnc    string          `xml:"InputEncoding"`
	OutputEnc   string          `xml:"OutputEncoding"`
	URLs        []openSearchURL `xml:"Url"`
}

type openSearchURL struct {
	Type     string `xml:"type,attr"`
	Template string `xml:"template,attr"`
}

func writeXML(c *gin.Context, status int, contentType string, doc any) {
	var buf bytes.Buffer
	buf.WriteString(xml.Header)
	enc := xml.NewEncoder(&buf)
	if err := enc.Encode(doc); err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Data(status, contentType, buf.Bytes())
}

func navLinks(selfHref, nextHref string) []atomLink {
	links := []atomLink{
		{Rel: relStart, Href: CatalogPrefix, Type: contentTypeNavigation},
		{Rel: relSelf, Href: selfHref, Type: contentTypeNavigation},
		{Rel: relSearch, Href: CatalogPrefix + "/opensearch.xml", Type: contentTypeOpenSearch, Title: "Search Quark Books"},
	}
	if nextHref != "" {
		links = append(links, atomLink{Rel: relNext, Href: nextHref, Type: contentTypeNavigation})
	}
	return links
}

func cursorHref(basePath, cursor string) string {
	if cursor == "" {
		return basePath
	}
	q := url.Values{}
	q.Set("cursor", cursor)
	return basePath + "?" + q.Encode()
}

func acqLinks(selfHref, nextHref string) []atomLink {
	links := []atomLink{
		{Rel: relStart, Href: CatalogPrefix, Type: contentTypeNavigation},
		{Rel: relSelf, Href: selfHref, Type: contentTypeAcquisition},
		{Rel: relSearch, Href: CatalogPrefix + "/opensearch.xml", Type: contentTypeOpenSearch, Title: "Search Quark Books"},
	}
	if nextHref != "" {
		links = append(links, atomLink{Rel: relNext, Href: nextHref, Type: contentTypeAcquisition})
	}
	return links
}

func newFeed(id, title, subtitle string, updated time.Time, links []atomLink, entries []atomEntry) atomFeed {
	if updated.IsZero() {
		updated = time.Now().UTC()
	}
	return atomFeed{
		XMLNSDC:   "http://purl.org/dc/terms/",
		XMLNSOPDS: "http://opds-spec.org/2010/catalog",
		ID:        id,
		Title:     title,
		Subtitle:  subtitle,
		Updated:   updated.UTC().Format(time.RFC3339),
		Links:     links,
		Entries:   entries,
	}
}

func navEntry(id, title, summary, href, linkRel, linkType string, updated time.Time, cover *books.CoverRef) atomEntry {
	if linkRel == "" {
		linkRel = relSubsection
	}
	if linkType == "" {
		linkType = contentTypeAcquisition
	}
	links := []atomLink{{Rel: linkRel, Href: href, Type: linkType}}
	if cover != nil && cover.BookID > 0 {
		v := cover.Version
		if v == "" {
			v = "1"
		}
		links = append(links, atomLink{
			Rel:  relThumbnail,
			Href: fmt.Sprintf("%s/books/%d/thumbnail?v=%s", CatalogPrefix, cover.BookID, url.QueryEscape(v)),
			Type: "image/jpeg",
		})
	}
	entry := atomEntry{
		ID:      id,
		Title:   title,
		Updated: updated.UTC().Format(time.RFC3339),
		Links:   links,
	}
	if summary != "" {
		entry.Content = &atomText{Type: "text", Body: summary}
	}
	return entry
}

func bookUpdated(b books.Book) time.Time {
	u := b.ModTime
	if b.IndexedAt.After(u) {
		u = b.IndexedAt
	}
	if u.IsZero() {
		return time.Now().UTC()
	}
	return u.UTC()
}

func bookCoverVersion(b books.Book) string {
	if v := b.Cover.Version(); v != "" {
		return v
	}
	return strconv.FormatInt(b.ModTime.Unix(), 10)
}

func formatSeriesIndex(idx float64) string {
	return strconv.FormatFloat(idx, 'f', -1, 64)
}

func bookToEntry(lb books.LibraryBook, includeSeriesPrefix bool) atomEntry {
	b := lb.Book
	title := b.Title
	if includeSeriesPrefix && b.SeriesIndex > 0 {
		title = fmt.Sprintf("#%s — %s", formatSeriesIndex(b.SeriesIndex), b.Title)
	}

	authors := make([]atomAuthor, 0, len(b.Authors))
	for _, a := range b.Authors {
		if a != "" {
			authors = append(authors, atomAuthor{Name: a})
		}
	}

	var categories []atomCategory
	if b.Series != "" {
		label := b.Series
		if b.SeriesIndex > 0 {
			label = fmt.Sprintf("%s #%s", b.Series, formatSeriesIndex(b.SeriesIndex))
		}
		categories = append(categories, atomCategory{
			Term:   b.Series,
			Label:  label,
			Scheme: "http://schema.org/Series",
		})
	}
	if b.Format != "" {
		categories = append(categories, atomCategory{
			Term:  string(b.Format),
			Label: strings.ToUpper(string(b.Format)),
		})
	}

	filename := downloadFilename(b.RelPath)
	links := []atomLink{
		{
			Rel:  relAcquisition,
			Href: fmt.Sprintf("%s/books/%d/download/%s", CatalogPrefix, b.ID, url.PathEscape(filename)),
			Type: MIMETypeForBook(b.Format, b.RelPath),
		},
	}
	if b.Cover.Kind != books.CoverNone {
		v := url.QueryEscape(bookCoverVersion(b))
		links = append(links,
			atomLink{
				Rel:  relImage,
				Href: fmt.Sprintf("%s/books/%d/cover?v=%s", CatalogPrefix, b.ID, v),
				Type: "image/jpeg",
			},
			atomLink{
				Rel:  relThumbnail,
				Href: fmt.Sprintf("%s/books/%d/thumbnail?v=%s", CatalogPrefix, b.ID, v),
				Type: "image/jpeg",
			},
		)
	}

	entry := atomEntry{
		ID:          fmt.Sprintf("urn:quark:book:%d", b.ID),
		Title:       title,
		Updated:     bookUpdated(b).Format(time.RFC3339),
		Authors:     authors,
		Categories:  categories,
		Language:    b.Language,
		Publisher:   b.Publisher,
		Issued:      b.Published,
		Identifiers: b.Identifiers,
		Links:       links,
	}
	if b.Description != "" {
		entry.Summary = &atomText{Type: "text", Body: b.Description}
	}
	return entry
}

func renderAcquisitionFeed(c *gin.Context, id, title, basePath string, extraQuery url.Values, page PageResult, includeSeriesPrefix bool) {
	entries := make([]atomEntry, 0, len(page.Books))
	var newest time.Time
	for _, lb := range page.Books {
		u := bookUpdated(lb.Book)
		if u.After(newest) {
			newest = u
		}
		entries = append(entries, bookToEntry(lb, includeSeriesPrefix))
	}

	buildHref := func(cursor string) string {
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

	selfHref := buildHref(c.Query("cursor"))
	var nextHref string
	if page.NextCursor != "" {
		nextHref = buildHref(page.NextCursor)
	}
	subtitle := ""
	if page.Indexing {
		subtitle = indexingSubtitle
	}
	writeXML(c, http.StatusOK, contentTypeAcquisition, newFeed(id, title, subtitle, newest, acqLinks(selfHref, nextHref), entries))
}

func bookCountSummary(n int) string {
	if n == 1 {
		return "1 book"
	}
	return fmt.Sprintf("%d books", n)
}

func (h *handler) rootFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	now := time.Now().UTC()
	cols, err := h.catalog.Collections(c.Request.Context(), access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	built, err := h.catalog.BuiltSerials(c.Request.Context())
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	indexing := len(built) == 0
	hasCollections := len(cols) > 0

	if v2 {
		nav := []opds2Link{
			{Title: "Continue reading", Href: CatalogV2Prefix + "/continue", Type: mediaTypeOPDS2, Rel: relSubsection},
			{Title: "Recently added", Href: CatalogV2Prefix + "/recent", Type: mediaTypeOPDS2, Rel: relSortNew},
			{Title: "All books", Href: CatalogV2Prefix + "/all", Type: mediaTypeOPDS2, Rel: relSubsection},
			{Title: "By author", Href: CatalogV2Prefix + "/authors", Type: mediaTypeOPDS2, Rel: relSubsection},
			{Title: "By series", Href: CatalogV2Prefix + "/series", Type: mediaTypeOPDS2, Rel: relSubsection},
		}
		if hasCollections {
			nav = append(nav, opds2Link{Title: "My collections", Href: CatalogV2Prefix + "/collections", Type: mediaTypeOPDS2, Rel: relSubsection})
		}
		nav = append(nav, opds2Link{Title: "By format", Href: CatalogV2Prefix + "/formats", Type: mediaTypeOPDS2, Rel: relSubsection})
		renderOPDS2SimpleNavigationFeed(c, "Quark Books", CatalogV2Prefix, now, indexing, nav)
		return
	}

	entries := []atomEntry{
		navEntry("urn:quark:opds:continue", "Continue reading", "Books you have started reading", CatalogPrefix+"/continue", relSubsection, contentTypeAcquisition, now, nil),
		navEntry("urn:quark:opds:recent", "Recently added", "Newest books added to your library", CatalogPrefix+"/recent", relSortNew, contentTypeAcquisition, now, nil),
		navEntry("urn:quark:opds:all", "All books", "Every book in your library, by title", CatalogPrefix+"/all", relSubsection, contentTypeAcquisition, now, nil),
		navEntry("urn:quark:opds:authors", "By author", "Browse books by author", CatalogPrefix+"/authors", relSubsection, contentTypeNavigation, now, nil),
		navEntry("urn:quark:opds:series", "By series", "Browse books by series", CatalogPrefix+"/series", relSubsection, contentTypeNavigation, now, nil),
	}
	if hasCollections {
		entries = append(entries, navEntry("urn:quark:opds:collections", "My collections", "Your private book collections", CatalogPrefix+"/collections", relSubsection, contentTypeNavigation, now, nil))
	}
	entries = append(entries, navEntry("urn:quark:opds:formats", "By format", "Browse books by file format", CatalogPrefix+"/formats", relSubsection, contentTypeNavigation, now, nil))

	subtitle := ""
	if indexing {
		subtitle = indexingSubtitle
	}
	writeXML(c, http.StatusOK, contentTypeNavigation, newFeed("urn:quark:opds:root", "Quark Books", subtitle, now, navLinks(CatalogPrefix, ""), entries))
}

func (h *handler) continueFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.ContinueReading(c.Request.Context(), access, cursor)
	})
	if !ok {
		return
	}
	if v2 {
		renderOPDS2PublicationFeed(c, "Continue reading", CatalogV2Prefix+"/continue", nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:continue", "Continue reading", CatalogPrefix+"/continue", nil, page, false)
}

func (h *handler) recentFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.RecentlyAdded(c.Request.Context(), access, cursor)
	})
	if !ok {
		return
	}
	if v2 {
		renderOPDS2PublicationFeed(c, "Recently added", CatalogV2Prefix+"/recent", nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:recent", "Recently added", CatalogPrefix+"/recent", nil, page, false)
}

func (h *handler) allFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.AllBooks(c.Request.Context(), access, cursor)
	})
	if !ok {
		return
	}
	if v2 {
		renderOPDS2PublicationFeed(c, "All books", CatalogV2Prefix+"/all", nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:all", "All books", CatalogPrefix+"/all", nil, page, false)
}

func (h *handler) authorsFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	cursor := c.Query("cursor")
	page, err := h.catalog.AuthorsPage(c.Request.Context(), access, cursor)
	if handleCatalogPageErr(c, err) {
		return
	}
	now := time.Now().UTC()
	if v2 {
		nav := make([]opds2Link, 0, len(page.Groups))
		for _, g := range page.Groups {
			count := g.BookCount
			nav = append(nav, opds2Link{
				Title:      g.Name,
				Href:       CatalogV2Prefix + "/authors/" + url.PathEscape(g.Name),
				Type:       mediaTypeOPDS2,
				Rel:        relSubsection,
				Properties: &opds2LinkProperties{NumberOfItems: &count},
			})
		}
		renderOPDS2OffsetNavigationFeed(c, "By author", CatalogV2Prefix+"/authors", cursor, page.NextCursor, page.Total, now, page.Indexing, nav)
		return
	}

	entries := make([]atomEntry, 0, len(page.Groups))
	for _, g := range page.Groups {
		href := CatalogPrefix + "/authors/" + url.PathEscape(g.Name)
		entries = append(entries, navEntry(
			"urn:quark:opds:author:"+strings.ToLower(g.Name),
			g.Name,
			bookCountSummary(g.BookCount),
			href,
			relSubsection,
			contentTypeAcquisition,
			now,
			g.Cover,
		))
	}
	subtitle := ""
	if page.Indexing {
		subtitle = indexingSubtitle
	}
	basePath := CatalogPrefix + "/authors"
	var nextHref string
	if page.NextCursor != "" {
		nextHref = cursorHref(basePath, page.NextCursor)
	}
	writeXML(c, http.StatusOK, contentTypeNavigation, newFeed("urn:quark:opds:authors", "By author", subtitle, now, navLinks(cursorHref(basePath, cursor), nextHref), entries))
}

func (h *handler) authorBooksFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	author := strings.TrimSpace(c.Param("author"))
	if author == "" {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.BooksByAuthor(c.Request.Context(), access, author, cursor)
	})
	if !ok {
		return
	}
	escaped := url.PathEscape(author)
	if v2 {
		renderOPDS2PublicationFeed(c, author, CatalogV2Prefix+"/authors/"+escaped, nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:author:"+strings.ToLower(author), author, CatalogPrefix+"/authors/"+escaped, nil, page, false)
}

func (h *handler) seriesFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	cursor := c.Query("cursor")
	page, err := h.catalog.SeriesPage(c.Request.Context(), access, cursor)
	if handleCatalogPageErr(c, err) {
		return
	}
	now := time.Now().UTC()
	if v2 {
		nav := make([]opds2Link, 0, len(page.Groups))
		for _, g := range page.Groups {
			count := g.BookCount
			nav = append(nav, opds2Link{
				Title:      g.Name,
				Href:       CatalogV2Prefix + "/series/" + url.PathEscape(g.Name),
				Type:       mediaTypeOPDS2,
				Rel:        relSubsection,
				Properties: &opds2LinkProperties{NumberOfItems: &count},
			})
		}
		renderOPDS2OffsetNavigationFeed(c, "By series", CatalogV2Prefix+"/series", cursor, page.NextCursor, page.Total, now, page.Indexing, nav)
		return
	}

	entries := make([]atomEntry, 0, len(page.Groups))
	for _, g := range page.Groups {
		href := CatalogPrefix + "/series/" + url.PathEscape(g.Name)
		entries = append(entries, navEntry(
			"urn:quark:opds:series:"+strings.ToLower(g.Name),
			g.Name,
			bookCountSummary(g.BookCount),
			href,
			relSubsection,
			contentTypeAcquisition,
			now,
			g.Cover,
		))
	}
	subtitle := ""
	if page.Indexing {
		subtitle = indexingSubtitle
	}
	basePath := CatalogPrefix + "/series"
	var nextHref string
	if page.NextCursor != "" {
		nextHref = cursorHref(basePath, page.NextCursor)
	}
	writeXML(c, http.StatusOK, contentTypeNavigation, newFeed("urn:quark:opds:series", "By series", subtitle, now, navLinks(cursorHref(basePath, cursor), nextHref), entries))
}

func (h *handler) seriesBooksFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	series := strings.TrimSpace(c.Param("series"))
	if series == "" {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.BooksBySeries(c.Request.Context(), access, series, cursor)
	})
	if !ok {
		return
	}
	escaped := url.PathEscape(series)
	if v2 {
		renderOPDS2PublicationFeed(c, series, CatalogV2Prefix+"/series/"+escaped, nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:series:"+strings.ToLower(series), series, CatalogPrefix+"/series/"+escaped, nil, page, true)
}

func (h *handler) collectionsFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	cursor := c.Query("cursor")
	page, err := h.catalog.CollectionsPage(c.Request.Context(), access, cursor)
	if handleCatalogPageErr(c, err) {
		return
	}
	now := time.Now().UTC()
	if v2 {
		nav := make([]opds2Link, 0, len(page.Collections))
		for _, col := range page.Collections {
			count := col.BookCount
			nav = append(nav, opds2Link{
				Title:      col.Name,
				Href:       fmt.Sprintf("%s/collections/%d", CatalogV2Prefix, col.ID),
				Type:       mediaTypeOPDS2,
				Rel:        relSubsection,
				Properties: &opds2LinkProperties{NumberOfItems: &count},
			})
		}
		renderOPDS2OffsetNavigationFeed(c, "My collections", CatalogV2Prefix+"/collections", cursor, page.NextCursor, page.Total, now, false, nav)
		return
	}

	entries := make([]atomEntry, 0, len(page.Collections))
	for _, col := range page.Collections {
		href := fmt.Sprintf("%s/collections/%d", CatalogPrefix, col.ID)
		entries = append(entries, navEntry(
			fmt.Sprintf("urn:quark:opds:collection:%d", col.ID),
			col.Name,
			bookCountSummary(col.BookCount),
			href,
			relSubsection,
			contentTypeAcquisition,
			col.CreatedAt,
			col.Cover,
		))
	}
	basePath := CatalogPrefix + "/collections"
	var nextHref string
	if page.NextCursor != "" {
		nextHref = cursorHref(basePath, page.NextCursor)
	}
	writeXML(c, http.StatusOK, contentTypeNavigation, newFeed("urn:quark:opds:collections", "My collections", "", now, navLinks(cursorHref(basePath, cursor), nextHref), entries))
}

func (h *handler) collectionBooksFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	cursor := c.Query("cursor")
	name, page, err := h.catalog.CollectionBooksPage(c.Request.Context(), access, id, cursor)
	if errors.Is(err, books.ErrCollectionNotFound) {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	if handleCatalogPageErr(c, err) {
		return
	}
	if v2 {
		renderOPDS2OffsetPublicationFeed(c, name, fmt.Sprintf("%s/collections/%d", CatalogV2Prefix, id), cursor, page)
		return
	}
	renderAcquisitionFeed(
		c,
		fmt.Sprintf("urn:quark:opds:collection:%d", id),
		name,
		fmt.Sprintf("%s/collections/%d", CatalogPrefix, id),
		nil,
		page,
		false,
	)
}

func (h *handler) formatsFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	buckets, indexing, err := h.catalog.AvailableFormats(c.Request.Context(), access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	now := time.Now().UTC()
	if v2 {
		nav := make([]opds2Link, 0, len(buckets))
		for _, b := range buckets {
			nav = append(nav, opds2Link{
				Title: b.Title,
				Href:  CatalogV2Prefix + "/formats/" + b.Slug,
				Type:  mediaTypeOPDS2,
				Rel:   relSubsection,
			})
		}
		renderOPDS2SimpleNavigationFeed(c, "By format", CatalogV2Prefix+"/formats", now, indexing, nav)
		return
	}

	entries := make([]atomEntry, 0, len(buckets))
	for _, b := range buckets {
		href := CatalogPrefix + "/formats/" + b.Slug
		entries = append(entries, navEntry(
			"urn:quark:opds:format:"+b.Slug,
			b.Title,
			"",
			href,
			relSubsection,
			contentTypeAcquisition,
			now,
			nil,
		))
	}
	subtitle := ""
	if indexing {
		subtitle = indexingSubtitle
	}
	writeXML(c, http.StatusOK, contentTypeNavigation, newFeed("urn:quark:opds:formats", "By format", subtitle, now, navLinks(CatalogPrefix+"/formats", ""), entries))
}

func (h *handler) formatBooksFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	bucket, valid := FormatBucketBySlug(c.Param("format"))
	if !valid {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.BooksByFormat(c.Request.Context(), access, bucket.Format, cursor)
	})
	if !ok {
		return
	}
	if v2 {
		renderOPDS2PublicationFeed(c, bucket.Title, CatalogV2Prefix+"/formats/"+bucket.Slug, nil, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:format:"+bucket.Slug, bucket.Title, CatalogPrefix+"/formats/"+bucket.Slug, nil, page, false)
}

func (h *handler) opensearchXML(c *gin.Context) {
	desc := openSearchDescription{
		ShortName:   "Quark Books",
		Description: "Search books in your Quark library by title, author, or series.",
		InputEnc:    "UTF-8",
		OutputEnc:   "UTF-8",
		URLs: []openSearchURL{
			{
				Type:     contentTypeAcquisition,
				Template: CatalogPrefix + "/search?q={searchTerms}",
			},
		},
	}
	writeXML(c, http.StatusOK, contentTypeOpenSearch, desc)
}

func (h *handler) searchFeed(c *gin.Context, v2 bool) {
	access, ok := requestAccess(c)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	credKey := fmt.Sprintf("pw:%d", requestPasswordID(c))
	if !h.deps.SearchLimiter.Allow(credKey) {
		c.Header("Retry-After", "1")
		c.AbortWithStatus(http.StatusTooManyRequests)
		return
	}
	q := strings.TrimSpace(c.Query("q"))
	if utf8.RuneCountInString(q) > maxSearchQueryLen {
		c.AbortWithStatus(http.StatusBadRequest)
		return
	}
	page, cur, ok := loadBookFeedPage(c, v2, func(cursor string) (PageResult, error) {
		return h.catalog.Search(c.Request.Context(), access, q, cursor)
	})
	if !ok {
		return
	}
	extra := url.Values{}
	if q != "" {
		extra.Set("q", q)
	}
	title := "Search results"
	if q != "" {
		title = fmt.Sprintf("Search: %s", q)
	}
	if v2 {
		renderOPDS2PublicationFeed(c, title, CatalogV2Prefix+"/search", extra, page, cur)
		return
	}
	renderAcquisitionFeed(c, "urn:quark:opds:search:"+url.QueryEscape(q), title, CatalogPrefix+"/search", extra, page, false)
}

func handleCatalogPageErr(c *gin.Context, err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, books.ErrInvalidCursor) || errors.Is(err, books.ErrInvalidSort) || errors.Is(err, books.ErrInvalidStatus) {
		c.AbortWithStatus(http.StatusBadRequest)
		return true
	}
	c.AbortWithStatus(http.StatusInternalServerError)
	return true
}
