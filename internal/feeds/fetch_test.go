package feeds

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func publicLookup(t *testing.T, host string) IPLookup {
	t.Helper()
	ip := net.ParseIP("203.0.113.5")
	return func(ctx context.Context, got string) ([]net.IP, error) {
		if got != host {
			return nil, errors.New("lookup " + got)
		}
		return []net.IP{ip}, nil
	}
}

func TestSafeFetchPinsTheAddressAndDropsTheReferer(t *testing.T) {
	var referer string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/start":
			http.Redirect(w, r, "http://feeds.example/next", http.StatusFound)
		default:
			referer = r.Referer()
			w.Header().Set("Content-Type", "text/html")
			_, _ = io.WriteString(w, `<link rel="alternate" type="application/rss+xml" title="T" href="/feed.xml">`+strings.Repeat(" ", 64))
		}
	}))
	t.Cleanup(srv.Close)

	var dialed []string
	fetcher := safeFetcher{
		lookup: publicLookup(t, "feeds.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			dialed = append(dialed, addr)
			if addr != "203.0.113.5:80" {
				return nil, errors.New("dialed " + addr)
			}
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
	}
	pageURL, err := url.Parse("http://feeds.example/start?token=opaque-token")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	page, err := fetcher.Fetch(ctx, pageURL)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(referer, "opaque-token") {
		t.Fatalf("referer = %q", referer)
	}
	if len(dialed) == 0 || dialed[0] != "203.0.113.5:80" {
		t.Fatalf("dialed %v", dialed)
	}
	found := candidatesFromPage(page)
	if len(found.candidates) != 1 || found.candidates[0].URL != "http://feeds.example/feed.xml" {
		t.Fatalf("candidates = %+v", found.candidates)
	}
}

func TestSafeFetchRejectsAPrivateRedirect(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1/admin?token=other-secret", http.StatusFound)
	}))
	t.Cleanup(srv.Close)
	fetcher := safeFetcher{
		lookup: publicLookup(t, "feeds.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
	}
	pageURL, err := url.Parse("http://feeds.example/start?token=opaque-token")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err = fetcher.Fetch(ctx, pageURL)
	if !errors.Is(err, ErrForbiddenAddress) || strings.Contains(err.Error(), "opaque-token") || strings.Contains(err.Error(), "other-secret") || strings.Contains(err.Error(), "127.0.0.1") {
		t.Fatalf("error = %v", err)
	}
}

func TestSafeFetchDoesNotDialAPrivateAnswer(t *testing.T) {
	fetcher := safeFetcher{
		lookup: func(context.Context, string) ([]net.IP, error) {
			return []net.IP{net.ParseIP("10.0.0.1")}, nil
		},
		dial: func(context.Context, string, string) (net.Conn, error) {
			t.Fatal("dialed a private address")
			return nil, errors.New("dialed")
		},
	}
	pageURL, err := url.Parse("http://feeds.example/feed?token=opaque-token")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err = fetcher.Fetch(ctx, pageURL)
	if !errors.Is(err, ErrForbiddenAddress) || strings.Contains(err.Error(), "opaque-token") {
		t.Fatalf("error = %v", err)
	}
}

func TestSafeFetchHidesATransportError(t *testing.T) {
	fetcher := safeFetcher{
		lookup: publicLookup(t, "feeds.example"),
		dial: func(context.Context, string, string) (net.Conn, error) {
			return nil, errors.New("connection refused")
		},
	}
	pageURL, err := url.Parse("http://feeds.example/feed?token=opaque-token")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err = fetcher.Fetch(ctx, pageURL)
	if !errors.Is(err, ErrFetchFailed) || strings.Contains(err.Error(), "opaque-token") || strings.Contains(err.Error(), "feeds.example") {
		t.Fatalf("error = %v", err)
	}
}

func TestSafeFetchCapsTheBody(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, `<link rel="alternate" type="application/atom+xml" href="/a.xml" title="A">`)
		_, _ = io.WriteString(w, strings.Repeat("x", maxPageBytes+4096))
	}))
	t.Cleanup(srv.Close)
	fetcher := safeFetcher{
		lookup: publicLookup(t, "feeds.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
	}
	pageURL, err := url.Parse("http://feeds.example/")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	page, err := fetcher.Fetch(ctx, pageURL)
	if err != nil {
		t.Fatal(err)
	}
	if int64(len(page.Body)) > maxPageBytes {
		t.Fatalf("body = %d bytes", len(page.Body))
	}
	found := candidatesFromPage(page)
	if len(found.candidates) != 1 || found.candidates[0].Title != "A" {
		t.Fatalf("candidates = %+v", found.candidates)
	}
}

func TestSafeFetchFeed_EnforcesLimitAndSSRF(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/huge":
			w.Header().Set("Content-Type", "application/rss+xml")
			_, _ = io.WriteString(w, strings.Repeat("a", 256))
		case "/redirect":
			http.Redirect(w, r, "http://127.0.0.1/secret?token=priv", http.StatusFound)
		}
	}))
	t.Cleanup(srv.Close)

	fetcher := safeFetcher{
		lookup: publicLookup(t, "feeds.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
		maxFeedBytes: 128,
	}
	hugeURL, _ := url.Parse("http://feeds.example/huge?token=feed-secret")
	if _, err := fetcher.FetchFeed(context.Background(), feedFetchRequest{URL: hugeURL}); !errors.Is(err, ErrFeedTooLarge) {
		t.Fatalf("huge err = %v, want ErrFeedTooLarge", err)
	}
	redirectURL, _ := url.Parse("http://feeds.example/redirect?token=feed-secret")
	if _, err := fetcher.FetchFeed(context.Background(), feedFetchRequest{URL: redirectURL}); !errors.Is(err, ErrForbiddenAddress) || strings.Contains(err.Error(), "feed-secret") || strings.Contains(err.Error(), "priv") {
		t.Fatalf("redirect err = %v, want ErrForbiddenAddress without token", err)
	}
}

// Open is what followed calendars read through (#4882): it hands back the
// body unread, sends the validators, answers a 304 without a body, and
// refuses a redirect to a private address as FetchFeed does.
func TestOpenStreamsTheBodyAndChecksRedirects(t *testing.T) {
	var ifNoneMatch string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/private":
			http.Redirect(w, r, "http://169.254.169.254/latest/meta-data", http.StatusFound)
		case "/unchanged":
			w.WriteHeader(http.StatusNotModified)
		default:
			ifNoneMatch = r.Header.Get("If-None-Match")
			w.Header().Set("ETag", `"v2"`)
			_, _ = io.WriteString(w, "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")
		}
	}))
	t.Cleanup(srv.Close)
	fetcher := safeFetcher{
		lookup: publicLookup(t, "cal.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
	}
	open := func(path string) (ConditionalResponse, error) {
		u, err := url.Parse("http://cal.example" + path)
		if err != nil {
			t.Fatal(err)
		}
		return fetcher.Open(context.Background(), ConditionalRequest{URL: u, ETag: `"v1"`})
	}

	resp, err := open("/cal.ics")
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if err != nil || !strings.HasPrefix(string(body), "BEGIN:VCALENDAR") || resp.ETag != `"v2"` || ifNoneMatch != `"v1"` {
		t.Fatalf("body = %q, etag = %q, sent If-None-Match %q, err = %v", body, resp.ETag, ifNoneMatch, err)
	}

	resp, err = open("/unchanged")
	if err != nil || !resp.NotModified || resp.Body != nil {
		t.Fatalf("304 = %+v, %v; want NotModified and no body", resp, err)
	}

	if _, err := open("/private"); !errors.Is(err, ErrForbiddenAddress) {
		t.Fatalf("private redirect = %v, want ErrForbiddenAddress", err)
	}
}
