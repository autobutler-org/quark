package feeds

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/xml"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"golang.org/x/net/html/charset"
)

const (
	maxOPMLBytes              int64 = 2 << 20
	maxOPMLBodyBytes          int64 = maxOPMLBytes + (64 << 10)
	maxOPMLOutlines                 = 2000
	maxOPMLNodes                    = 4000
	maxOPMLDepth                    = 32
	opmlStaggerBatchSize            = DefaultSyncConcurrency
	opmlStaggerInterval             = 10 * time.Second
	opmlValidationConcurrency       = 8
)

var (
	// ErrInvalidOPML reports an uploaded payload that is not a valid OPML 1.0/2.0 document.
	ErrInvalidOPML error = serverutil.NewHttpError(http.StatusBadRequest, "the file is not a valid OPML document")
	// ErrOPMLTooLarge reports an uploaded OPML payload exceeding maxOPMLBytes.
	ErrOPMLTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "the OPML file is too large")
	// ErrOPMLTooManyOutlines reports an OPML document exceeding maxOPMLOutlines.
	ErrOPMLTooManyOutlines error = serverutil.NewHttpError(http.StatusBadRequest, "the OPML file contains too many subscriptions")
)

// OPMLItemStatus describes the preview or import outcome of a single OPML outline.
type OPMLItemStatus string

const (
	// OPMLStatusAdd indicates a valid new feed ready to subscribe in preview.
	OPMLStatusAdd OPMLItemStatus = "add"
	// OPMLStatusAdded indicates a subscription created during import.
	OPMLStatusAdded OPMLItemStatus = "added"
	// OPMLStatusDuplicate indicates a feed skipped because it already exists or appeared earlier in the file.
	OPMLStatusDuplicate OPMLItemStatus = "duplicate"
	// OPMLStatusFailed indicates an entry rejected by validation or storage.
	OPMLStatusFailed OPMLItemStatus = "failed"
)

// OPMLImportItem summarizes one parsed OPML subscription entry in preview or import results.
type OPMLImportItem struct {
	Title    string         `json:"title"`
	URL      string         `json:"url"`
	Folder   string         `json:"folder"`
	SiteLink string         `json:"siteLink,omitempty"`
	Status   OPMLItemStatus `json:"status"`
	Reason   string         `json:"reason,omitempty"`
	FeedID   int64          `json:"feedId,omitempty"`
}

// OPMLPreviewResult summarizes a non-mutating OPML import preview.
type OPMLPreviewResult struct {
	Total      int              `json:"total"`
	ToAdd      int              `json:"toAdd"`
	Duplicates int              `json:"duplicates"`
	Failed     int              `json:"failed"`
	Items      []OPMLImportItem `json:"items"`
}

// OPMLImportResult summarizes a completed OPML import.
type OPMLImportResult struct {
	Total      int              `json:"total"`
	Added      int              `json:"added"`
	Duplicates int              `json:"duplicates"`
	Failed     int              `json:"failed"`
	Items      []OPMLImportItem `json:"items"`
}

// ExportOPMLParams configures ExportOPML.
type ExportOPMLParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Writer  io.Writer
	Now     func() time.Time
}

// OPMLImportParams configures PreviewOPML and ImportOPML.
type OPMLImportParams struct {
	Ctx             context.Context
	Queries         db.Querier
	UserID          int64
	Reader          io.Reader
	ContentType     string
	Lookup          IPLookup
	Now             func() time.Time
	StaggerInterval time.Duration
}

type opmlDocument struct {
	XMLName xml.Name `xml:"opml"`
	Version string   `xml:"version,attr"`
	Head    opmlHead `xml:"head"`
	Body    opmlBody `xml:"body"`
}

type opmlHead struct {
	Title       string `xml:"title"`
	DateCreated string `xml:"dateCreated"`
}

type opmlBody struct {
	Outlines []opmlOutline `xml:"outline"`
}

type opmlOutline struct {
	Text     string        `xml:"text,attr"`
	Title    string        `xml:"title,attr,omitempty"`
	Type     string        `xml:"type,attr,omitempty"`
	XMLURL   string        `xml:"xmlUrl,attr,omitempty"`
	HTMLURL  string        `xml:"htmlUrl,attr,omitempty"`
	Outlines []opmlOutline `xml:"outline,omitempty"`
}

// ExportOPML writes all subscriptions owned by UserID as a valid OPML 2.0 XML
// document, grouping feeds assigned to a folder inside folder containers and
// keeping unfiled feeds at the top level. Never includes another account's rows.
func ExportOPML(params ExportOPMLParams) error {
	if params.UserID <= 0 {
		return ErrNotFound
	}
	if params.Queries == nil || params.Writer == nil {
		return ErrStoreFailed
	}

	rows, err := params.Queries.ListFeeds(params.Ctx, params.UserID)
	if err != nil {
		return scrubStore(err)
	}

	byFolder := map[string][]db.Feed{}
	var unfiled []db.Feed
	for _, row := range rows {
		if row.Folder == "" {
			unfiled = append(unfiled, row)
			continue
		}
		byFolder[row.Folder] = append(byFolder[row.Folder], row)
	}

	folderNames := make([]string, 0, len(byFolder))
	for name := range byFolder {
		folderNames = append(folderNames, name)
	}
	slices.SortFunc(folderNames, func(a, b string) int {
		if c := cmp.Compare(strings.ToLower(a), strings.ToLower(b)); c != 0 {
			return c
		}
		return cmp.Compare(a, b)
	})

	sortFeeds := func(items []db.Feed) {
		slices.SortFunc(items, func(a, b db.Feed) int {
			la := feedDisplayLabel(a)
			lb := feedDisplayLabel(b)
			if c := cmp.Compare(strings.ToLower(la), strings.ToLower(lb)); c != 0 {
				return c
			}
			if c := cmp.Compare(la, lb); c != 0 {
				return c
			}
			return cmp.Compare(a.ID, b.ID)
		})
	}

	outlines := make([]opmlOutline, 0, len(folderNames)+len(unfiled))
	for _, folderName := range folderNames {
		children := byFolder[folderName]
		sortFeeds(children)
		childOutlines := make([]opmlOutline, 0, len(children))
		for _, row := range children {
			childOutlines = append(childOutlines, rowToOPMLOutline(row))
		}
		outlines = append(outlines, opmlOutline{
			Text:     folderName,
			Title:    folderName,
			Outlines: childOutlines,
		})
	}
	sortFeeds(unfiled)
	for _, row := range unfiled {
		outlines = append(outlines, rowToOPMLOutline(row))
	}

	doc := opmlDocument{
		Version: "2.0",
		Head: opmlHead{
			Title:       "Quark Feed Subscriptions",
			DateCreated: utcNow(params.Now).Format(time.RFC1123Z),
		},
		Body: opmlBody{Outlines: outlines},
	}

	bw := bufio.NewWriter(params.Writer)
	if _, err := bw.WriteString(xml.Header); err != nil {
		return err
	}
	enc := xml.NewEncoder(bw)
	enc.Indent("", "  ")
	if err := enc.Encode(doc); err != nil {
		return err
	}
	if err := bw.WriteByte('\n'); err != nil {
		return err
	}
	return bw.Flush()
}

func feedDisplayLabel(row db.Feed) string {
	if row.Name != "" {
		return row.Name
	}
	if row.Title != "" {
		return row.Title
	}
	return row.Url
}

func rowToOPMLOutline(row db.Feed) opmlOutline {
	label := row.Name
	if label == "" {
		label = row.Title
	}
	text := label
	if text == "" {
		text = row.Url
	}
	return opmlOutline{
		Text:    text,
		Title:   label,
		Type:    "rss",
		XMLURL:  row.Url,
		HTMLURL: row.SiteLink,
	}
}

// PreviewOPML parses, validates, and checks duplicates for an OPML document
// without modifying the database.
func PreviewOPML(params OPMLImportParams) (OPMLPreviewResult, error) {
	eval, err := evaluateOPML(params)
	if err != nil {
		return OPMLPreviewResult{}, err
	}
	return OPMLPreviewResult{
		Total:      len(eval.items),
		ToAdd:      eval.toAdd,
		Duplicates: eval.duplicates,
		Failed:     eval.failed,
		Items:      eval.items,
	}, nil
}

// ImportOPML parses, validates, deduplicates, and inserts valid non-duplicate
// subscriptions with staggered next_fetch_at schedules and NULL last_fetched_at.
// Partial failures never abort valid subscriptions.
func ImportOPML(params OPMLImportParams) (OPMLImportResult, error) {
	eval, err := evaluateOPML(params)
	if err != nil {
		return OPMLImportResult{}, err
	}

	now := utcNow(params.Now)
	stagger := params.StaggerInterval
	switch {
	case stagger < 0:
		stagger = 0
	case stagger == 0:
		stagger = opmlStaggerInterval
	}

	res := OPMLImportResult{
		Total:      len(eval.items),
		Duplicates: eval.duplicates,
		Failed:     eval.failed,
		Items:      eval.items,
	}

	var addedIdx int
	for i := range res.Items {
		item := &res.Items[i]
		if item.Status != OPMLStatusAdd {
			continue
		}
		batch := addedIdx / opmlStaggerBatchSize
		nextFetch := now.Add(time.Duration(batch) * stagger)
		row, err := params.Queries.CreateFeedScheduled(params.Ctx, db.CreateFeedScheduledParams{
			UserID:      params.UserID,
			Url:         item.URL,
			Title:       item.Title,
			Name:        "",
			SiteLink:    item.SiteLink,
			Icon:        "",
			Folder:      item.Folder,
			NextFetchAt: sql.NullTime{Time: nextFetch, Valid: true},
		})
		if err != nil {
			if params.Ctx.Err() != nil {
				return OPMLImportResult{}, params.Ctx.Err()
			}
			if sqlutil.IsUniqueConstraintErr(err) {
				item.Status = OPMLStatusDuplicate
				item.Reason = "already subscribed"
				res.Duplicates++
				continue
			}
			item.Status = OPMLStatusFailed
			item.Reason = ErrStoreFailed.Error()
			res.Failed++
			continue
		}
		item.Status = OPMLStatusAdded
		item.FeedID = row.ID
		res.Added++
		addedIdx++
	}

	return res, nil
}

type evaluatedOPML struct {
	items      []OPMLImportItem
	toAdd      int
	duplicates int
	failed     int
}

type rawOPMLEntry struct {
	Title   string
	XMLURL  string
	HTMLURL string
	Folder  string
}

type validatedOPMLEntry struct {
	raw      rawOPMLEntry
	canonURL string
	siteLink string
	reason   string
}

func evaluateOPML(params OPMLImportParams) (evaluatedOPML, error) {
	if params.UserID <= 0 {
		return evaluatedOPML{}, ErrNotFound
	}
	if params.Queries == nil {
		return evaluatedOPML{}, ErrStoreFailed
	}
	if params.Reader == nil {
		return evaluatedOPML{}, ErrInvalidOPML
	}

	rawEntries, err := parseOPML(params.Reader, params.ContentType)
	if err != nil {
		return evaluatedOPML{}, err
	}

	existingRows, err := params.Queries.ListFeeds(params.Ctx, params.UserID)
	if err != nil {
		return evaluatedOPML{}, scrubStore(err)
	}
	existingURLs := make(map[string]bool, len(existingRows)*2)
	for _, row := range existingRows {
		existingURLs[row.Url] = true
		if parsed, parseErr := url.Parse(row.Url); parseErr == nil && parsed.Hostname() != "" {
			existingURLs[canonical(parsed).String()] = true
		}
	}

	if len(rawEntries) == 0 {
		return evaluatedOPML{items: []OPMLImportItem{}}, nil
	}

	validated, err := validateOPMLEntries(params.Ctx, rawEntries, params.Lookup)
	if err != nil {
		return evaluatedOPML{}, err
	}

	out := evaluatedOPML{
		items: make([]OPMLImportItem, 0, len(validated)),
	}
	seenInFile := make(map[string]bool, len(validated))

	for _, v := range validated {
		if v.reason != "" {
			out.failed++
			out.items = append(out.items, OPMLImportItem{
				Title:  v.raw.Title,
				URL:    v.raw.XMLURL,
				Folder: v.raw.Folder,
				Status: OPMLStatusFailed,
				Reason: v.reason,
			})
			continue
		}
		if existingURLs[v.canonURL] {
			out.duplicates++
			out.items = append(out.items, OPMLImportItem{
				Title:    v.raw.Title,
				URL:      v.canonURL,
				Folder:   v.raw.Folder,
				SiteLink: v.siteLink,
				Status:   OPMLStatusDuplicate,
				Reason:   "already subscribed",
			})
			continue
		}
		if seenInFile[v.canonURL] {
			out.duplicates++
			out.items = append(out.items, OPMLImportItem{
				Title:    v.raw.Title,
				URL:      v.canonURL,
				Folder:   v.raw.Folder,
				SiteLink: v.siteLink,
				Status:   OPMLStatusDuplicate,
				Reason:   "duplicate entry in OPML file",
			})
			continue
		}
		seenInFile[v.canonURL] = true
		out.toAdd++
		out.items = append(out.items, OPMLImportItem{
			Title:    v.raw.Title,
			URL:      v.canonURL,
			Folder:   v.raw.Folder,
			SiteLink: v.siteLink,
			Status:   OPMLStatusAdd,
		})
	}

	return out, nil
}

func validateOPMLEntries(ctx context.Context, raw []rawOPMLEntry, lookup IPLookup) ([]validatedOPMLEntry, error) {
	cached := newCachedLookup(lookup)
	results := make([]validatedOPMLEntry, len(raw))

	workers := min(opmlValidationConcurrency, len(raw))
	jobs := make(chan int)
	var wg sync.WaitGroup

	for range workers {
		wg.Go(func() {
			for idx := range jobs {
				if ctx.Err() != nil {
					continue
				}
				entry := raw[idx]
				checked, err := checkAddress(ctx, entry.XMLURL, cached)
				if err != nil {
					results[idx] = validatedOPMLEntry{
						raw:    entry,
						reason: safeOPMLAddressReason(err),
					}
					continue
				}
				var siteLink string
				if entry.HTMLURL != "" {
					if checkedHTML, htmlErr := checkAddress(ctx, entry.HTMLURL, cached); htmlErr == nil {
						siteLink = checkedHTML.String()
					}
				}
				results[idx] = validatedOPMLEntry{
					raw:      entry,
					canonURL: checked.String(),
					siteLink: siteLink,
				}
			}
		})
	}

dispatch:
	for i := range raw {
		select {
		case <-ctx.Done():
			break dispatch
		case jobs <- i:
		}
	}
	close(jobs)
	wg.Wait()

	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return results, nil
}

func newCachedLookup(base IPLookup) IPLookup {
	if base == nil {
		base = defaultLookup
	}
	type lookupEntry struct {
		done chan struct{}
		ips  []net.IP
		err  error
	}
	var mu sync.Mutex
	cache := map[string]*lookupEntry{}
	return func(ctx context.Context, host string) ([]net.IP, error) {
		key := strings.ToLower(strings.TrimSpace(host))
		mu.Lock()
		entry, ok := cache[key]
		if ok {
			mu.Unlock()
			select {
			case <-entry.done:
				return entry.ips, entry.err
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		entry = &lookupEntry{done: make(chan struct{})}
		cache[key] = entry
		mu.Unlock()

		// Resolve the key, not the caller's spelling: every spelling shares
		// this entry, so the answer must not depend on which one came first.
		entry.ips, entry.err = base(ctx, key)
		close(entry.done)
		return entry.ips, entry.err
	}
}

func safeOPMLAddressReason(err error) string {
	switch {
	case errors.Is(err, ErrForbiddenAddress):
		return ErrForbiddenAddress.Error()
	case errors.Is(err, ErrUnresolved):
		return ErrUnresolved.Error()
	case errors.Is(err, ErrInvalidURL):
		return ErrInvalidURL.Error()
	default:
		return ErrInvalidURL.Error()
	}
}

type opmlParseState struct {
	totalNodes int
	feedCount  int
}

func parseOPML(r io.Reader, contentType string) ([]rawOPMLEntry, error) {
	raw, err := io.ReadAll(io.LimitReader(r, maxOPMLBytes+1))
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge || int64(len(raw)) > maxOPMLBytes {
		return nil, ErrOPMLTooLarge
	}
	if err != nil {
		return nil, ErrInvalidOPML
	}

	normalized, hadPrologEncoding, err := normalizeFeedEncoding(raw, contentType)
	if err != nil || len(bytes.TrimSpace(normalized)) == 0 {
		return nil, ErrInvalidOPML
	}

	var reader io.Reader = bytes.NewReader(normalized)
	if !hadPrologEncoding {
		reader = &xmlControlFilterReader{r: reader}
	}
	dec := xml.NewDecoder(reader)
	dec.Strict = false
	dec.Entity = xml.HTMLEntity
	dec.CharsetReader = func(label string, input io.Reader) (io.Reader, error) {
		cr, err := charset.NewReaderLabel(label, input)
		if err != nil {
			return nil, err
		}
		return &xmlControlFilterReader{r: cr}, nil
	}

	for {
		tok, err := dec.Token()
		if err != nil {
			return nil, ErrInvalidOPML
		}
		se, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		if !strings.EqualFold(se.Name.Local, "opml") {
			return nil, ErrInvalidOPML
		}
		return parseOPMLDocument(dec)
	}
}

func parseOPMLDocument(dec *xml.Decoder) ([]rawOPMLEntry, error) {
	var entries []rawOPMLEntry
	sawBody := false
	var state opmlParseState

	for {
		tok, err := dec.Token()
		if err != nil {
			return nil, ErrInvalidOPML
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "body") {
				sawBody = true
				bodyEntries, bodyErr := parseOPMLBody(dec, &state)
				if bodyErr != nil {
					return nil, bodyErr
				}
				entries = append(entries, bodyEntries...)
			} else if skipErr := dec.Skip(); skipErr != nil {
				return nil, ErrInvalidOPML
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "opml") {
				if !sawBody {
					return nil, ErrInvalidOPML
				}
				return entries, nil
			}
		}
	}
}

func parseOPMLBody(dec *xml.Decoder, state *opmlParseState) ([]rawOPMLEntry, error) {
	var entries []rawOPMLEntry
	for {
		tok, err := dec.Token()
		if err != nil {
			return nil, ErrInvalidOPML
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "outline") {
				childEntries, childErr := parseOPMLOutline(dec, t, nil, 1, state)
				if childErr != nil {
					return nil, childErr
				}
				entries = append(entries, childEntries...)
			} else if skipErr := dec.Skip(); skipErr != nil {
				return nil, ErrInvalidOPML
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "body") {
				return entries, nil
			}
		}
	}
}

func parseOPMLOutline(dec *xml.Decoder, start xml.StartElement, folderPath []string, depth int, state *opmlParseState) ([]rawOPMLEntry, error) {
	state.totalNodes++
	if state.totalNodes > maxOPMLNodes {
		return nil, ErrOPMLTooManyOutlines
	}
	if depth > maxOPMLDepth {
		return nil, ErrInvalidOPML
	}

	xmlURL := strings.TrimSpace(attrValue(start.Attr, "xmlUrl"))
	hasXMLURL := hasAttr(start.Attr, "xmlUrl")
	htmlURL := strings.TrimSpace(attrValue(start.Attr, "htmlUrl"))
	titleAttr := strings.TrimSpace(attrValue(start.Attr, "title"))
	textAttr := strings.TrimSpace(attrValue(start.Attr, "text"))
	typeAttr := strings.TrimSpace(attrValue(start.Attr, "type"))

	var entries []rawOPMLEntry
	isFeed := xmlURL != "" || hasXMLURL
	if isFeed {
		state.feedCount++
		if state.feedCount > maxOPMLOutlines {
			return nil, ErrOPMLTooManyOutlines
		}
		entries = append(entries, rawOPMLEntry{
			Title:   cleanTitle(firstNonEmpty(titleAttr, textAttr)),
			XMLURL:  xmlURL,
			HTMLURL: htmlURL,
			Folder:  joinFolderPath(folderPath),
		})
	}

	childPath := folderPath
	if !isFeed {
		if seg := cleanFolderSegment(firstNonEmpty(textAttr, titleAttr)); seg != "" {
			next := make([]string, len(folderPath)+1)
			copy(next, folderPath)
			next[len(folderPath)] = seg
			childPath = next
		}
	}

	sawChildOutline := false
	for {
		tok, err := dec.Token()
		if err != nil {
			return nil, ErrInvalidOPML
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if strings.EqualFold(t.Name.Local, "outline") {
				sawChildOutline = true
				childEntries, childErr := parseOPMLOutline(dec, t, childPath, depth+1, state)
				if childErr != nil {
					return nil, childErr
				}
				entries = append(entries, childEntries...)
			} else if skipErr := dec.Skip(); skipErr != nil {
				return nil, ErrInvalidOPML
			}
		case xml.EndElement:
			if strings.EqualFold(t.Name.Local, "outline") {
				if !isFeed && !sawChildOutline && isFeedOutlineType(typeAttr) {
					state.feedCount++
					if state.feedCount > maxOPMLOutlines {
						return nil, ErrOPMLTooManyOutlines
					}
					entries = append(entries, rawOPMLEntry{
						Title:   cleanTitle(firstNonEmpty(titleAttr, textAttr)),
						XMLURL:  "",
						HTMLURL: htmlURL,
						Folder:  joinFolderPath(folderPath),
					})
				}
				return entries, nil
			}
		}
	}
}

func hasAttr(attrs []xml.Attr, local string) bool {
	for _, a := range attrs {
		if strings.EqualFold(a.Name.Local, local) {
			return true
		}
	}
	return false
}

func isFeedOutlineType(typ string) bool {
	switch strings.ToLower(strings.TrimSpace(typ)) {
	case "rss", "atom", "feed":
		return true
	default:
		return false
	}
}

func firstNonEmpty(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

func cleanFolderSegment(s string) string {
	return cleanControlChars(s)
}

func joinFolderPath(parts []string) string {
	if len(parts) == 0 {
		return ""
	}
	return strings.TrimSpace(cleanTitle(strings.Join(parts, "/")))
}
