package feeds

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/gin-gonic/gin"
)

func seedEntryImage(t *testing.T, database *db.DatabaseSqlc, userID int64, imageKey, originalURL string) int64 {
	t.Helper()
	ctx := context.Background()
	feedRow, err := database.Queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: userID,
		Url:    fmt.Sprintf("https://203.0.113.5/feed-%d-%s.xml", userID, imageKey),
		Title:  "Proxy Test Feed",
	})
	if err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	entryID, err := database.Queries.InsertFeedEntryIfAbsent(ctx, db.InsertFeedEntryIfAbsentParams{
		FeedID:      feedRow.ID,
		Guid:        "guid-" + imageKey,
		Url:         "https://203.0.113.5/post",
		Title:       "Post",
		PublishedAt: sql.NullTime{Time: now, Valid: true},
		FetchedAt:   now,
		Content:     `<p><img data-quark-image="` + imageKey + `"></p>`,
		ContentHash: "hash-" + imageKey,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.InsertFeedEntryImage(ctx, db.InsertFeedEntryImageParams{
		EntryID:     entryID,
		ImageKey:    imageKey,
		OriginalUrl: originalURL,
	}); err != nil {
		t.Fatal(err)
	}
	return entryID
}

func TestProxyEntryImage_AllowsSafeRastersAndStripsReferer(t *testing.T) {
	pngBytes := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 0, 0, 0, 13}
	jpegBytes := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10}
	gifBytes := []byte("GIF89a\x01\x00\x01\x00\x00\x00\x00;")
	webpBytes := []byte("RIFF\x18\x00\x00\x00WEBP" + "VP8 ")
	avifBytes := []byte{0x00, 0x00, 0x00, 0x18, 'f', 't', 'y', 'p', 'a', 'v', 'i', 'f', 0, 0, 0, 0, 'm', 'i', 'f', '1', 'a', 'v', 'i', 'f'}
	bmpBytes := []byte{'B', 'M', 0x1e, 0, 0, 0, 0, 0, 0, 0, 0x0e, 0, 0, 0}
	icoBytes := []byte{0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0}

	var gotReferer string
	var gotCookie string
	var gotAuth string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/redirect":
			http.Redirect(w, r, "http://cdn.example/img.png", http.StatusFound)
		case "/img.png":
			gotReferer = r.Referer()
			gotCookie = r.Header.Get("Cookie")
			gotAuth = r.Header.Get("Authorization")
			w.Header().Set("Content-Type", "image/png; charset=binary")
			_, _ = w.Write(pngBytes)
		case "/img.jpg":
			w.Header().Set("Content-Type", "image/jpeg")
			_, _ = w.Write(jpegBytes)
		case "/img.gif":
			w.Header().Set("Content-Type", "image/gif")
			_, _ = w.Write(gifBytes)
		case "/img.webp":
			w.Header().Set("Content-Type", "image/webp")
			_, _ = w.Write(webpBytes)
		case "/img.avif":
			w.Header().Set("Content-Type", "image/avif")
			_, _ = w.Write(avifBytes)
		case "/img.bmp":
			w.Header().Set("Content-Type", "image/bmp")
			_, _ = w.Write(bmpBytes)
		case "/img.ico":
			w.Header().Set("Content-Type", "image/vnd.microsoft.icon")
			_, _ = w.Write(icoBytes)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(upstream.Close)

	database := dbtest.NewDB(t)
	alice := newAccount(t, database, "alice")
	bob := newAccount(t, database, "bob")
	admin := newAccount(t, database, "admin")

	fetcher := safeFetcher{
		lookup: publicLookup(t, "cdn.example"),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if addr != "203.0.113.5:80" {
				return nil, errors.New("unexpected dial " + addr)
			}
			return (&net.Dialer{}).DialContext(ctx, network, upstream.Listener.Addr().String())
		},
	}

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			switch as {
			case "alice":
				return accessutil.Principal{UserID: alice, IsAdmin: false}
			case "bob":
				return accessutil.Principal{UserID: bob, IsAdmin: false}
			case "admin":
				return accessutil.Principal{UserID: admin, IsAdmin: true}
			default:
				return accessutil.Principal{}
			}
		}),
		testkit.WithRouter(NewRouter(Deps{
			Database:     database,
			imageFetcher: fetcher,
		})),
	)
	srv := testkit.NewServer(t, engine)

	pngEntry := seedEntryImage(t, database, alice, "key-png", "http://cdn.example/redirect?secret=feed-tok")
	cases := []struct {
		key      string
		path     string
		wantType string
		wantBody []byte
	}{
		{"key-jpg", "/img.jpg", "image/jpeg", jpegBytes},
		{"key-gif", "/img.gif", "image/gif", gifBytes},
		{"key-webp", "/img.webp", "image/webp", webpBytes},
		{"key-avif", "/img.avif", "image/avif", avifBytes},
		{"key-bmp", "/img.bmp", "image/bmp", bmpBytes},
		{"key-ico", "/img.ico", "image/vnd.microsoft.icon", icoBytes},
	}

	// Verify PNG over redirect + query parameter ?url=... ignored + security headers.
	req, err := http.NewRequest(
		http.MethodGet,
		fmt.Sprintf("%s/api/v0/feeds/entries/%d/images/key-png?as=alice&url=http://127.0.0.1/evil", srv.URL, pngEntry),
		nil,
	)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Referer", "https://quark.local/feeds")
	req.Header.Set("Cookie", "session=secret-cookie")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(res.Body)
	_ = res.Body.Close()
	if res.StatusCode != http.StatusOK {
		t.Fatalf("GET png = %d %s, want 200", res.StatusCode, body)
	}
	if !bytes.Equal(body, pngBytes) {
		t.Fatalf("png body = %x, want %x", body, pngBytes)
	}
	if got := res.Header.Get("Content-Type"); got != "image/png" {
		t.Fatalf("Content-Type = %q, want image/png", got)
	}
	if got := res.Header.Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("X-Content-Type-Options = %q, want nosniff", got)
	}
	if got := res.Header.Get("Content-Security-Policy"); got != "default-src 'none'; sandbox" {
		t.Fatalf("Content-Security-Policy = %q", got)
	}
	if got := res.Header.Get("Cache-Control"); got != "private, max-age=86400" {
		t.Fatalf("Cache-Control = %q", got)
	}
	if gotReferer != "" || gotCookie != "" || gotAuth != "" {
		t.Fatalf("leaked upstream headers: referer=%q cookie=%q auth=%q", gotReferer, gotCookie, gotAuth)
	}

	// Verify each remaining allowed raster image format.
	for _, tc := range cases {
		eid := seedEntryImage(t, database, alice, tc.key, "http://cdn.example"+tc.path)
		resp, err := http.Get(fmt.Sprintf("%s/api/v0/feeds/entries/%d/images/%s?as=alice", srv.URL, eid, tc.key))
		if err != nil {
			t.Fatal(err)
		}
		gotBody, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s status = %d %s", tc.key, resp.StatusCode, gotBody)
		}
		if resp.Header.Get("Content-Type") != tc.wantType || !bytes.Equal(gotBody, tc.wantBody) {
			t.Fatalf("%s type=%q want=%q body=%x", tc.key, resp.Header.Get("Content-Type"), tc.wantType, gotBody)
		}
	}

	// Isolation: unknown entry, unknown key, another user, and admin all get 404.
	for _, tc := range []struct {
		name string
		path string
	}{
		{"unknown entry", "/api/v0/feeds/entries/999999/images/key-png?as=alice"},
		{"unknown key", fmt.Sprintf("/api/v0/feeds/entries/%d/images/missing?as=alice", pngEntry)},
		{"other user", fmt.Sprintf("/api/v0/feeds/entries/%d/images/key-png?as=bob", pngEntry)},
		{"admin on other user", fmt.Sprintf("/api/v0/feeds/entries/%d/images/key-png?as=admin", pngEntry)},
		{"invalid entry id", "/api/v0/feeds/entries/not-an-int/images/key-png?as=alice"},
	} {
		resp, err := http.Get(srv.URL + tc.path)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("%s = %d, want 404", tc.name, resp.StatusCode)
		}
	}
}

func TestProxyEntryImage_RejectsSSRFAndUnsafeTypesAndOversize(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/svg":
			w.Header().Set("Content-Type", "image/svg+xml")
			_, _ = io.WriteString(w, `<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>`)
		case "/spoofed-svg":
			w.Header().Set("Content-Type", "image/png")
			_, _ = io.WriteString(w, `<svg xmlns="http://www.w3.org/2000/svg"><circle r="10"/></svg>`)
		case "/html":
			w.Header().Set("Content-Type", "text/html")
			_, _ = io.WriteString(w, `<!doctype html><html><body>hi</body></html>`)
		case "/spoofed-html":
			w.Header().Set("Content-Type", "image/jpeg")
			_, _ = io.WriteString(w, `<html><script>alert(1)</script></html>`)
		case "/js":
			w.Header().Set("Content-Type", "application/javascript")
			_, _ = io.WriteString(w, `alert(1)`)
		case "/huge.png":
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'})
			_, _ = w.Write(bytes.Repeat([]byte{0x01}, 256))
		case "/redirect-private":
			http.Redirect(w, r, "http://127.0.0.1/secret.png?token=priv", http.StatusFound)
		}
	}))
	t.Cleanup(upstream.Close)

	database := dbtest.NewDB(t)
	alice := newAccount(t, database, "alice")

	fetcher := safeFetcher{
		lookup: func(ctx context.Context, host string) ([]net.IP, error) {
			switch host {
			case "cdn.example":
				return []net.IP{net.ParseIP("203.0.113.5")}, nil
			case "lan.example":
				return []net.IP{net.ParseIP("10.0.0.8")}, nil
			default:
				return nil, errors.New("unknown host")
			}
		},
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if addr != "203.0.113.5:80" {
				t.Fatalf("attempted dial to blocked/unexpected address %s", addr)
			}
			return (&net.Dialer{}).DialContext(ctx, network, upstream.Listener.Addr().String())
		},
		maxImageBytes: 64,
	}

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: alice}
		}),
		testkit.WithRouter(NewRouter(Deps{
			Database:     database,
			imageFetcher: fetcher,
		})),
	)
	srv := testkit.NewServer(t, engine)

	for _, tc := range []struct {
		key      string
		url      string
		wantCode int
	}{
		{"svg", "http://cdn.example/svg", http.StatusUnsupportedMediaType},
		{"spoof-svg", "http://cdn.example/spoofed-svg", http.StatusUnsupportedMediaType},
		{"html", "http://cdn.example/html", http.StatusUnsupportedMediaType},
		{"spoof-html", "http://cdn.example/spoofed-html", http.StatusUnsupportedMediaType},
		{"js", "http://cdn.example/js", http.StatusUnsupportedMediaType},
		{"huge", "http://cdn.example/huge.png", http.StatusRequestEntityTooLarge},
		{"private-ip", "http://127.0.0.1/secret.png?token=lan-secret", http.StatusBadRequest},
		{"private-host", "http://lan.example/secret.png?token=lan-secret", http.StatusBadRequest},
		{"redirect-private", "http://cdn.example/redirect-private?token=redirect-secret", http.StatusBadRequest},
	} {
		eid := seedEntryImage(t, database, alice, tc.key, tc.url)
		resp, err := http.Get(fmt.Sprintf("%s/api/v0/feeds/entries/%d/images/%s", srv.URL, eid, tc.key))
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != tc.wantCode {
			t.Fatalf("%s status = %d %s, want %d", tc.key, resp.StatusCode, body, tc.wantCode)
		}
		if strings.Contains(string(body), "lan-secret") || strings.Contains(string(body), "redirect-secret") || strings.Contains(string(body), "127.0.0.1") {
			t.Fatalf("%s leaked sensitive address/token: %s", tc.key, body)
		}
	}

	// Also verify FetchImage directly rejects non-http schemes.
	ftpURL, _ := url.Parse("ftp://cdn.example/img.png")
	if _, err := fetcher.FetchImage(context.Background(), ftpURL); !errors.Is(err, ErrInvalidURL) {
		t.Fatalf("ftp FetchImage err = %v, want ErrInvalidURL", err)
	}
}
