package feeds

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"html"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// checkAddress accepts an http or https URL whose host resolves only to
// public addresses. The returned URL is what gets stored: lowercase host,
// default port removed, fragment removed, token kept. Its error never
// contains raw.
func checkAddress(ctx context.Context, raw string, lookup IPLookup) (*url.URL, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || len(raw) > maxURLLength || strings.ContainsAny(raw, " \t\r\n\\") {
		return nil, ErrInvalidURL
	}
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Hostname() == "" || parsed.Opaque != "" {
		return nil, ErrInvalidURL
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return nil, ErrInvalidURL
	}
	if port := parsed.Port(); port != "" {
		n, conv := strconv.Atoi(port)
		if conv != nil || n < 1 || n > 65535 {
			return nil, ErrInvalidURL
		}
	}
	host := parsed.Hostname()
	if ip := net.ParseIP(host); ip != nil {
		if blockedIP(ip) {
			return nil, ErrForbiddenAddress
		}
	} else if err := rejectHost(ctx, host, lookup); err != nil {
		return nil, err
	}
	return canonical(parsed), nil
}

func rejectHost(ctx context.Context, host string, lookup IPLookup) error {
	if lookup == nil {
		lookup = defaultLookup
	}
	ips, err := lookup(ctx, host)
	if err != nil || len(ips) == 0 {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return ErrUnresolved
	}
	good := 0
	for _, ip := range ips {
		if ip == nil {
			continue
		}
		if blockedIP(ip) {
			return ErrForbiddenAddress
		}
		good++
	}
	if good == 0 {
		return ErrUnresolved
	}
	return nil
}

// blockedIP reports addresses the box must not fetch. A home Quark can reach
// the LAN, the host itself, and the carrier range a home router sits behind.
func blockedIP(ip net.IP) bool {
	if ip == nil {
		return true
	}
	if v4 := ip.To4(); v4 != nil {
		ip = v4
	}
	if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified() || ip.IsMulticast() {
		return true
	}
	v4 := ip.To4()
	if v4 == nil {
		return false
	}
	// 0.0.0.0/8 connects to this host on Linux. 100.64.0.0/10 is carrier-grade
	// NAT, which is not a public feed and is reachable from a home router.
	if v4[0] == 0 {
		return true
	}
	return v4[0] == 100 && v4[1]&0xc0 == 64
}

func canonical(u *url.URL) *url.URL {
	out := *u
	host := strings.ToLower(out.Hostname())
	port := out.Port()
	if (out.Scheme == "http" && port == "80") || (out.Scheme == "https" && port == "443") {
		port = ""
	}
	switch {
	case port == "" && strings.Contains(host, ":"):
		out.Host = "[" + host + "]"
	case port == "":
		out.Host = host
	default:
		out.Host = net.JoinHostPort(host, port)
	}
	out.Fragment = ""
	out.RawFragment = ""
	return &out
}

func defaultLookup(ctx context.Context, host string) ([]net.IP, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	addrs, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return nil, err
	}
	ips := make([]net.IP, 0, len(addrs))
	for _, addr := range addrs {
		if addr.IP != nil {
			ips = append(ips, addr.IP)
		}
	}
	return ips, nil
}

// errTooManyRedirects stops a redirect chain. It is not returned to a caller.
var errTooManyRedirects = errors.New("too many redirects")

const (
	// DefaultFeedBytesLimit caps a single fetched feed document at 5 MiB so a
	// pathological or malicious feed cannot exhaust memory on ARM devices.
	DefaultFeedBytesLimit int64 = 5 << 20

	defaultPageFetchTimeout = 15 * time.Second
	defaultFeedFetchTimeout = 20 * time.Second
)

type feedFetchRequest struct {
	URL          *url.URL
	ETag         string
	LastModified string
}

type feedFetchResponse struct {
	FinalURL     *url.URL
	StatusCode   int
	NotModified  bool
	ContentType  string
	Body         []byte
	BodyTooLarge bool
	ETag         string
	LastModified string
	CacheMaxAge  time.Duration
	RetryAfter   time.Duration
}

type feedFetcher interface {
	FetchFeed(ctx context.Context, req feedFetchRequest) (feedFetchResponse, error)
}

type httpStatusError struct {
	code int
}

func (e httpStatusError) Error() string {
	return fmt.Sprintf("server returned HTTP %d", e.code)
}

// safeFetcher fetches a public page or feed. It dials an address it has already
// checked, so a name that starts public and then answers from the LAN is
// still refused. Redirects are checked the same way, and the Referer header
// is removed so a token in the first URL is not sent to the next host.
type safeFetcher struct {
	lookup IPLookup
	// dial, when set, connects to the pinned address. Nil uses net.Dialer.
	// Tests set it. The address is the resolved public IP, not the name.
	dial          func(ctx context.Context, network, addr string) (net.Conn, error)
	maxFeedBytes  int64
	maxImageBytes int64
	timeout       time.Duration
	now           func() time.Time
}

func (f safeFetcher) newClient(timeout time.Duration) *http.Client {
	transport := &http.Transport{
		Proxy:                 nil,
		DialContext:           f.dialChecked,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 10 * time.Second,
		DisableKeepAlives:     true,
		// A compressed body can expand without bound. Ask for identity.
		DisableCompression:     true,
		MaxResponseHeaderBytes: 1 << 20,
		TLSNextProto:           map[string]func(string, *tls.Conn) http.RoundTripper{},
	}
	return &http.Client{
		Transport: transport,
		Timeout:   timeout,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= maxRedirects {
				return errTooManyRedirects
			}
			if _, err := checkAddress(req.Context(), req.URL.String(), f.lookup); err != nil {
				return err
			}
			req.Header.Del("Referer")
			return nil
		},
	}
}

func (f safeFetcher) Fetch(ctx context.Context, page *url.URL) (pageBody, error) {
	checked, err := checkAddress(ctx, page.String(), f.lookup)
	if err != nil {
		return pageBody{}, err
	}
	timeout := f.timeout
	if timeout <= 0 {
		timeout = defaultPageFetchTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	client := f.newClient(timeout)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, checked.String(), nil)
	if err != nil {
		return pageBody{}, ErrInvalidURL
	}
	req.Header.Set("User-Agent", "Quark")
	req.Header.Set("Accept", "text/html, application/xhtml+xml, application/rss+xml, application/atom+xml, */*")

	resp, err := client.Do(req)
	if resp != nil && resp.Body != nil {
		defer resp.Body.Close()
	}
	if err != nil {
		return pageBody{}, scrubFetch(err)
	}
	if resp.StatusCode != http.StatusOK {
		return pageBody{}, ErrFetchFailed
	}
	// The cap is ours, not the server's. Link tags sit in the head, and a
	// page past the cap is parsed from what was kept.
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxPageBytes+1))
	if err != nil {
		return pageBody{}, ErrFetchFailed
	}
	if int64(len(body)) > maxPageBytes {
		body = body[:maxPageBytes]
	}
	final := resp.Request.URL
	if final == nil {
		final = checked
	}
	canon, err := checkAddress(ctx, final.String(), f.lookup)
	if err != nil {
		return pageBody{}, err
	}
	return pageBody{URL: canon, ContentType: resp.Header.Get("Content-Type"), Body: body}, nil
}

// FetchFeed performs a polite conditional GET on a subscription feed, honoring
// ETag, Last-Modified, Cache-Control: max-age, Retry-After, and the SSRF
// defenses of safeFetcher.
func (f safeFetcher) FetchFeed(ctx context.Context, req feedFetchRequest) (feedFetchResponse, error) {
	resp, err := f.Open(ctx, ConditionalRequest{
		URL:          req.URL,
		ETag:         req.ETag,
		LastModified: req.LastModified,
		Accept:       "application/rss+xml, application/atom+xml, application/feed+json, application/rdf+xml, application/xml, text/xml;q=0.9, */*;q=0.1",
	})
	if err != nil || resp.NotModified {
		return feedFetchResponse{
			StatusCode:   resp.StatusCode,
			NotModified:  resp.NotModified,
			ETag:         resp.ETag,
			LastModified: resp.LastModified,
			CacheMaxAge:  resp.CacheMaxAge,
			RetryAfter:   resp.RetryAfter,
		}, err
	}
	defer resp.Body.Close()

	limit := f.maxFeedBytes
	if limit <= 0 {
		limit = DefaultFeedBytesLimit
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		if ctx.Err() != nil {
			return feedFetchResponse{}, ctx.Err()
		}
		return feedFetchResponse{}, ErrFetchFailed
	}
	if int64(len(body)) > limit {
		return feedFetchResponse{
			StatusCode:   resp.StatusCode,
			BodyTooLarge: true,
		}, ErrFeedTooLarge
	}
	return feedFetchResponse{
		FinalURL:     resp.FinalURL,
		StatusCode:   resp.StatusCode,
		ContentType:  resp.ContentType,
		Body:         body,
		ETag:         resp.ETag,
		LastModified: resp.LastModified,
		CacheMaxAge:  resp.CacheMaxAge,
	}, nil
}

// ConditionalRequest is one conditional GET of an outside document: the
// address, already accepted by CheckAddress, and the validators the server
// gave last time.
type ConditionalRequest struct {
	URL          *url.URL
	ETag         string
	LastModified string
	// Accept is the Accept header; empty sends */*.
	Accept string
}

// ConditionalResponse is the answer to a ConditionalRequest. Body is set only
// on a 200, streams from the connection, and is the caller's to close and to
// bound; closing it ends the request's time limit too.
type ConditionalResponse struct {
	FinalURL     *url.URL
	StatusCode   int
	NotModified  bool
	ContentType  string
	Body         io.ReadCloser
	ETag         string
	LastModified string
	CacheMaxAge  time.Duration
	RetryAfter   time.Duration
}

// Fetcher opens outside documents under the rules feeds are held to: http or
// https only, never a private, loopback or link-local address, redirects
// checked the same way, a time limit on the whole exchange, and no error that
// repeats the address. Followed calendars read through it (#4882).
type Fetcher interface {
	Open(ctx context.Context, req ConditionalRequest) (ConditionalResponse, error)
}

// NewFetcher returns the production Fetcher. A nil lookup uses the system
// resolver; a timeout of zero or less is the feed fetch timeout.
func NewFetcher(lookup IPLookup, timeout time.Duration) Fetcher {
	return safeFetcher{lookup: lookup, timeout: timeout}
}

// CheckAddress accepts an http or https URL whose host resolves only to
// public addresses, and returns it canonical. Its error never contains raw.
func CheckAddress(ctx context.Context, raw string, lookup IPLookup) (*url.URL, error) {
	return checkAddress(ctx, raw, lookup)
}

// cancelBody closes the response body and releases the request's deadline.
type cancelBody struct {
	io.ReadCloser
	cancel context.CancelFunc
}

func (b cancelBody) Close() error {
	err := b.ReadCloser.Close()
	b.cancel()
	return err
}

// Open performs a conditional GET and hands back the body unread. A 304 or an
// error leaves Body nil, with the response's caching headers still read.
func (f safeFetcher) Open(ctx context.Context, req ConditionalRequest) (ConditionalResponse, error) {
	if req.URL == nil {
		return ConditionalResponse{}, ErrInvalidURL
	}
	checked, err := checkAddress(ctx, req.URL.String(), f.lookup)
	if err != nil {
		return ConditionalResponse{}, err
	}
	timeout := f.timeout
	if timeout <= 0 {
		timeout = defaultFeedFetchTimeout
	}
	fetchCtx, cancel := context.WithTimeout(ctx, timeout)

	client := f.newClient(timeout)
	httpReq, err := http.NewRequestWithContext(fetchCtx, http.MethodGet, checked.String(), nil)
	if err != nil {
		cancel()
		return ConditionalResponse{}, ErrInvalidURL
	}
	accept := req.Accept
	if accept == "" {
		accept = "*/*"
	}
	httpReq.Header.Set("User-Agent", "Quark")
	httpReq.Header.Set("Accept", accept)
	if req.ETag != "" {
		httpReq.Header.Set("If-None-Match", req.ETag)
	}
	if req.LastModified != "" {
		httpReq.Header.Set("If-Modified-Since", req.LastModified)
	}

	resp, err := client.Do(httpReq)
	if err != nil {
		if resp != nil && resp.Body != nil {
			_ = resp.Body.Close()
		}
		cancel()
		if ctx.Err() != nil {
			return ConditionalResponse{}, ctx.Err()
		}
		return ConditionalResponse{}, scrubFetch(err)
	}
	body := cancelBody{ReadCloser: resp.Body, cancel: cancel}

	nowFn := f.now
	if nowFn == nil {
		nowFn = time.Now
	}
	out := ConditionalResponse{
		StatusCode:   resp.StatusCode,
		ContentType:  resp.Header.Get("Content-Type"),
		ETag:         strings.TrimSpace(resp.Header.Get("ETag")),
		LastModified: strings.TrimSpace(resp.Header.Get("Last-Modified")),
		CacheMaxAge:  parseCacheControlMaxAge(resp.Header.Get("Cache-Control")),
	}
	switch resp.StatusCode {
	case http.StatusNotModified:
		_ = body.Close()
		out.NotModified = true
		return out, nil
	case http.StatusOK:
	default:
		_ = body.Close()
		out.RetryAfter = parseRetryAfter(resp.Header.Get("Retry-After"), nowFn().UTC())
		out.ETag, out.LastModified = "", ""
		return out, httpStatusError{code: resp.StatusCode}
	}

	final := resp.Request.URL
	if final == nil {
		final = checked
	}
	canon, err := checkAddress(fetchCtx, final.String(), f.lookup)
	if err != nil {
		_ = body.Close()
		if ctx.Err() != nil {
			return ConditionalResponse{}, ctx.Err()
		}
		return ConditionalResponse{}, err
	}
	out.FinalURL = canon
	out.Body = body
	return out, nil
}

const maxParsedSeconds int64 = 365 * 24 * 60 * 60

func parseCacheControlMaxAge(header string) time.Duration {
	if header == "" {
		return 0
	}
	for _, part := range strings.Split(header, ",") {
		part = strings.TrimSpace(part)
		lower := strings.ToLower(part)
		if !strings.HasPrefix(lower, "max-age=") {
			continue
		}
		val := strings.TrimSpace(part[len("max-age="):])
		val = strings.Trim(val, `"`)
		secs, err := strconv.ParseInt(val, 10, 64)
		if err != nil || secs <= 0 {
			return 0
		}
		if secs > maxParsedSeconds {
			secs = maxParsedSeconds
		}
		return time.Duration(secs) * time.Second
	}
	return 0
}

func parseRetryAfter(header string, now time.Time) time.Duration {
	header = strings.TrimSpace(header)
	if header == "" {
		return 0
	}
	if secs, err := strconv.ParseInt(header, 10, 64); err == nil {
		if secs <= 0 {
			return 0
		}
		if secs > maxParsedSeconds {
			secs = maxParsedSeconds
		}
		return time.Duration(secs) * time.Second
	}
	if t, err := http.ParseTime(header); err == nil {
		d := t.UTC().Sub(now.UTC())
		if d <= 0 {
			return 0
		}
		return d
	}
	return 0
}

// DialPublic connects to addr only if its host resolves to nothing but public
// addresses, and to the address it checked, so a name cannot change in
// between. It is an http.Transport DialContext for other packages.
func DialPublic(ctx context.Context, network, addr string) (net.Conn, error) {
	return safeFetcher{}.dialChecked(ctx, network, addr)
}

func (f safeFetcher) dialChecked(ctx context.Context, network, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, ErrForbiddenAddress
	}
	ips, err := f.resolve(ctx, host)
	if err != nil {
		return nil, err
	}
	target := net.JoinHostPort(ips[0].String(), port)
	if f.dial != nil {
		return f.dial(ctx, network, target)
	}
	return (&net.Dialer{Timeout: 5 * time.Second}).DialContext(ctx, network, target)
}

func (f safeFetcher) resolve(ctx context.Context, host string) ([]net.IP, error) {
	if ip := net.ParseIP(host); ip != nil {
		if blockedIP(ip) {
			return nil, ErrForbiddenAddress
		}
		return []net.IP{ip}, nil
	}
	lookup := f.lookup
	if lookup == nil {
		lookup = defaultLookup
	}
	ips, err := lookup(ctx, host)
	if err != nil || len(ips) == 0 {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, ErrUnresolved
	}
	var good []net.IP
	for _, ip := range ips {
		if ip == nil {
			continue
		}
		if blockedIP(ip) {
			return nil, ErrForbiddenAddress
		}
		good = append(good, ip)
	}
	if len(good) == 0 {
		return nil, ErrUnresolved
	}
	return good, nil
}

const (
	rssType  = "application/rss+xml"
	atomType = "application/atom+xml"
)

// candidatesFromPage reads feed links out of a site page. A page that is
// itself a feed is one candidate, the page's own address, and no site link
// is taken from it. Link tags inside comments and script or style elements
// are ignored.
func candidatesFromPage(page pageBody) pageFeeds {
	if page.URL == nil {
		return pageFeeds{}
	}
	body := bytes.TrimPrefix(page.Body, []byte{0xEF, 0xBB, 0xBF})
	if ok, typ := sniffFeed(page.ContentType, body); ok {
		return pageFeeds{
			candidates:   []Candidate{{URL: page.URL.String(), Type: typ}},
			feedDocument: true,
		}
	}
	var found pageFeeds
	for _, attrs := range scanLinks(body) {
		href := resolveHref(page.URL, attrs["href"])
		if href == nil {
			continue
		}
		tokens := relTokens(attrs["rel"])
		if typ := feedMedia(attrs["type"]); typ != "" && tokens["alternate"] && len(found.candidates) < maxCandidates {
			found.candidates = append(found.candidates, Candidate{
				URL:   href.String(),
				Title: attrs["title"],
				Type:  typ,
			})
		}
		if found.icon == "" && (tokens["icon"] || tokens["apple-touch-icon"]) && !tokens["alternate"] {
			found.icon = href.String()
		}
	}
	return found
}

func sniffFeed(contentType string, body []byte) (bool, string) {
	switch mediaType(contentType) {
	case rssType:
		return true, rssType
	case atomType:
		return true, atomType
	case "text/html", "application/xhtml+xml":
		return false, ""
	}
	n := len(body)
	if n > 2048 {
		n = 2048
	}
	head := strings.ToLower(string(body[:n]))
	if strings.Contains(head, "<html") || strings.Contains(head, "<!doctype html") {
		return false, ""
	}
	if hasElement(head, "<rss") {
		return true, rssType
	}
	if hasElement(head, "<feed") {
		return true, atomType
	}
	return false, ""
}

func hasElement(head, tag string) bool {
	rest := head
	for {
		i := strings.Index(rest, tag)
		if i < 0 {
			return false
		}
		end := i + len(tag)
		if end >= len(rest) {
			return true
		}
		switch rest[end] {
		case '>', '/', ' ', '\n', '\r', '\t':
			return true
		}
		rest = rest[end:]
	}
}

func mediaType(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	mt, _, err := mime.ParseMediaType(raw)
	if err != nil {
		mt = strings.TrimSpace(strings.Split(raw, ";")[0])
	}
	return strings.ToLower(mt)
}

func feedMedia(raw string) string {
	switch mediaType(raw) {
	case rssType, atomType:
		return mediaType(raw)
	default:
		return ""
	}
}

func relTokens(rel string) map[string]bool {
	out := map[string]bool{}
	for _, token := range strings.Fields(strings.ToLower(rel)) {
		out[token] = true
	}
	return out
}

// resolveHref makes href absolute against base. A relative link does not
// inherit the base URL's userinfo, so a token on the site address is not
// copied onto the feed address.
func resolveHref(base *url.URL, href string) *url.URL {
	href = strings.TrimSpace(href)
	if href == "" || strings.HasPrefix(href, "#") || strings.ContainsAny(href, " \t\r\n\\") {
		return nil
	}
	ref, err := url.Parse(href)
	if err != nil {
		return nil
	}
	if ref.Scheme != "" && ref.Scheme != "http" && ref.Scheme != "https" {
		return nil
	}
	hadUser := ref.User != nil
	abs := base.ResolveReference(ref)
	if !hadUser {
		abs.User = nil
	}
	if (abs.Scheme != "http" && abs.Scheme != "https") || abs.Host == "" {
		return nil
	}
	return canonical(abs)
}

func scanLinks(body []byte) []map[string]string {
	lower := bytes.ToLower(body)
	var out []map[string]string
	for i := 0; i < len(body); {
		switch {
		case bytes.HasPrefix(lower[i:], []byte("<!--")):
			j := bytes.Index(lower[i+4:], []byte("-->"))
			if j < 0 {
				return out
			}
			i += 4 + j + 3
		case startsTag(lower, i, "script"):
			i = skipEnd(lower, i, "script")
		case startsTag(lower, i, "style"):
			i = skipEnd(lower, i, "style")
		case startsTag(lower, i, "link"):
			raw, next := readTag(body, i)
			if next <= i {
				i++
				continue
			}
			out = append(out, parseAttrs(raw))
			i = next
		default:
			i++
		}
	}
	return out
}

func startsTag(lower []byte, i int, name string) bool {
	if i >= len(lower) || lower[i] != '<' {
		return false
	}
	end := i + 1 + len(name)
	if end > len(lower) || string(lower[i+1:end]) != name {
		return false
	}
	if end == len(lower) {
		return true
	}
	switch lower[end] {
	case ' ', '\t', '\n', '\r', '/', '>':
		return true
	default:
		return false
	}
}

func skipEnd(lower []byte, i int, name string) int {
	j := bytes.Index(lower[i:], []byte("</"+name))
	if j < 0 {
		return len(lower)
	}
	k := i + j + 2 + len(name)
	for k < len(lower) && lower[k] != '>' {
		k++
	}
	if k < len(lower) {
		k++
	}
	return k
}

func readTag(body []byte, i int) (string, int) {
	var quote byte
	for j := i + 1; j < len(body); j++ {
		c := body[j]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
			continue
		}
		if c == '"' || c == '\'' {
			quote = c
			continue
		}
		if c == '>' {
			return string(body[i : j+1]), j + 1
		}
	}
	return "", i
}

func parseAttrs(tag string) map[string]string {
	attrs := map[string]string{}
	i := 0
	if strings.HasPrefix(tag, "<") {
		i = 1
		for i < len(tag) && !isSpace(tag[i]) && tag[i] != '>' {
			i++
		}
	}
	for i < len(tag) {
		for i < len(tag) && isSpace(tag[i]) {
			i++
		}
		if i >= len(tag) || tag[i] == '/' || tag[i] == '>' {
			break
		}
		start := i
		for i < len(tag) && !isSpace(tag[i]) && tag[i] != '=' && tag[i] != '>' && tag[i] != '/' {
			i++
		}
		name := strings.ToLower(tag[start:i])
		for i < len(tag) && isSpace(tag[i]) {
			i++
		}
		val := ""
		if i < len(tag) && tag[i] == '=' {
			i++
			for i < len(tag) && isSpace(tag[i]) {
				i++
			}
			switch {
			case i < len(tag) && (tag[i] == '"' || tag[i] == '\''):
				q := tag[i]
				i++
				vstart := i
				for i < len(tag) && tag[i] != q {
					i++
				}
				val = tag[vstart:i]
				if i < len(tag) {
					i++
				}
			default:
				vstart := i
				for i < len(tag) && !isSpace(tag[i]) && tag[i] != '>' {
					i++
				}
				val = tag[vstart:i]
			}
		}
		if name != "" {
			attrs[name] = html.UnescapeString(strings.TrimSpace(val))
		}
	}
	return attrs
}

func isSpace(c byte) bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}
