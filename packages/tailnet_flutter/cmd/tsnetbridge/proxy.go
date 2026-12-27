package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// TokenHeader carries the per-start token. The proxy answers 403 to a
// request without it and never forwards it to the upstream.
const TokenHeader = "X-Tailnet-Proxy-Token"

// UnavailableHeader marks an answer the proxy wrote itself because it got no
// answer from the upstream over the tunnel: the dial failed or timed out, or the
// upstream sent no response headers in time (#3884). Its value is "timeout" or
// "unreachable". The app reads it as "remote access path unavailable", not as
// an error from the upstream, which never sets it.
const UnavailableHeader = "X-Tailnet-Proxy-Unavailable"

// Bounds on the tunnel's network leg. The app's own connect timeout covers
// only its connect to 127.0.0.1, which never waits, so without these a
// request over a relayed or recovering path hangs for as long as the tunnel
// does (#3884). Neither caps a response body or an upgraded connection: the
// header wait ends at the first response line, and a 101 is that line.
// Variables so a test can shorten them.
var (
	// tunnelDialTimeout bounds opening a connection to the upstream.
	tunnelDialTimeout = 10 * time.Second
	// responseHeaderTimeout bounds the wait, after the request is written,
	// for the upstream's response headers.
	responseHeaderTimeout = 15 * time.Second
)

// tunnelTLS is the TLS an https upstream is reached with: TLS 1.3 and only the
// hybrid X25519MLKEM768 key exchange, so an upstream that cannot negotiate it is
// refused rather than reached over a classical one (#5245). The WireGuard
// handshake is X25519 alone, and the relays a session crosses are public and
// shared, so without this layer a recording of today's traffic could be
// decrypted once a large quantum computer exists.
//
// The upstream's certificate is self-signed for its LAN name, so no chain or
// host name is checked. Instead the leaf must have the SHA-256 the app pinned
// at home (#2721, #5655). WireGuard authenticates only the peer the control
// server names, so without the pin a hostile control server could name a node
// of its own and read the traffic. An empty certSHA256 checks nothing: the app
// has no pin for an upstream whose certificate a public CA vouches for at home.
//
// VerifyPeerCertificate does not run on a resumed session. There are none
// here: resuming needs a ClientSessionCache, which stays nil.
func tunnelTLS(certSHA256 string) (*tls.Config, error) {
	cfg := &tls.Config{
		MinVersion:         tls.VersionTLS13,
		CurvePreferences:   []tls.CurveID{tls.X25519MLKEM768},
		InsecureSkipVerify: true,
	}
	if certSHA256 == "" {
		return cfg, nil
	}
	want, err := hex.DecodeString(certSHA256)
	if err != nil || len(want) != sha256.Size {
		return nil, errors.New("certSha256 is not a SHA-256 in hex")
	}
	cfg.VerifyPeerCertificate = func(rawCerts [][]byte, _ [][]*x509.Certificate) error {
		if len(rawCerts) == 0 {
			return errors.New("the upstream presented no certificate")
		}
		if got := sha256.Sum256(rawCerts[0]); !bytes.Equal(got[:], want) {
			return errors.New("the upstream's certificate is not the pinned one")
		}
		return nil
	}
	return cfg, nil
}

// serveProxy listens on 127.0.0.1 and forwards each request to upstream over
// dial, holding an https upstream to certSHA256 as tunnelTLS says. Response
// bodies are streamed with io.Copy. Nothing is buffered.
//
// Any app on the phone, and any web page in its browser, can open a socket to
// 127.0.0.1. So the proxy only forwards a request that carries the token it
// returns, which is new on every start and handed to the app alone, and whose
// Host is exactly 127.0.0.1:<port>, which a page that points its own name at
// 127.0.0.1 cannot send.
func serveProxy(upstream, certSHA256 string, dial DialFunc) (int, string, *http.Server, error) {
	if dial == nil {
		return 0, "", nil, errors.New("dial is nil")
	}
	target, err := parseUpstream(upstream)
	if err != nil {
		return 0, "", nil, &codedError{codeInvalidConfig, err}
	}
	tlsConfig, err := tunnelTLS(certSHA256)
	if err != nil {
		return 0, "", nil, &codedError{codeInvalidConfig, err}
	}
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return 0, "", nil, err
	}
	token := hex.EncodeToString(secret)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, "", nil, err
	}
	transport := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			ctx, cancel := context.WithTimeout(ctx, tunnelDialTimeout)
			defer cancel()
			return dial(ctx, network, addr)
		},
		TLSClientConfig:       tlsConfig,
		ResponseHeaderTimeout: responseHeaderTimeout,
		DisableCompression:    true,
		MaxIdleConnsPerHost:   8,
		IdleConnTimeout:       90 * time.Second,
	}
	srv := &http.Server{
		Handler: &forwarder{
			target:    target,
			transport: transport,
			host:      ln.Addr().String(),
			token:     token,
		},
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	go func() { _ = srv.Serve(ln) }()
	return ln.Addr().(*net.TCPAddr).Port, token, srv, nil
}

// forwarder is one upstream. An Upgrade, such as the events websocket, is
// copied in both directions. Every other response body is io.Copy'd to the
// client.
type forwarder struct {
	target    *url.URL
	transport *http.Transport
	// host is the only Host a request may name: 127.0.0.1:<port>.
	host  string
	token string
}

func (p *forwarder) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	// 403 rather than 401: the app reads a 401 as an expired session.
	if r.Host != p.host || subtle.ConstantTimeCompare([]byte(r.Header.Get(TokenHeader)), []byte(p.token)) != 1 {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	// Transport reads Request.Body on its own goroutine while the response
	// is copied below. Full duplex keeps that read alive across Write so
	// a large response is not cut off.
	if err := http.NewResponseController(w).EnableFullDuplex(); err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}

	upgrade := isUpgrade(r.Header)
	out := *p.target
	out.Path = r.URL.Path
	out.RawPath = r.URL.RawPath
	out.RawQuery = r.URL.RawQuery
	req, err := http.NewRequestWithContext(r.Context(), r.Method, out.String(), r.Body)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	copyHeader(req.Header, r.Header, upgrade)
	req.Header.Del(TokenHeader)
	req.ContentLength = r.ContentLength
	start := time.Now()
	timing := RequestTiming{At: start, Route: routeOf(r.URL.Path)}
	resp, err := p.transport.RoundTrip(req)
	timing.HeadersMs = ms(time.Since(start))
	if err != nil {
		timing.Status = unavailable(w, err)
		recordRequest(timing)
		return
	}
	if resp.StatusCode == http.StatusSwitchingProtocols {
		switchProtocol(w, resp)
		return
	}
	defer resp.Body.Close()
	copyHeader(w.Header(), resp.Header, false)
	w.WriteHeader(resp.StatusCode)
	timing.Bytes, _ = io.Copy(flushOnWrite{ResponseWriter: w}, resp.Body)
	timing.Status, timing.BodyMs = resp.StatusCode, ms(time.Since(start))
	recordRequest(timing)
}

// unavailable answers a request the tunnel could not carry: 504 with reason
// "timeout" when the dial or the header wait ran out, 502 with "unreachable"
// for any other failure to reach the upstream. It returns the status it wrote.
func unavailable(w http.ResponseWriter, err error) int {
	status, reason := http.StatusBadGateway, "unreachable"
	var ne net.Error
	if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &ne) && ne.Timeout()) {
		status, reason = http.StatusGatewayTimeout, "timeout"
	}
	w.Header().Set(UnavailableHeader, reason)
	w.WriteHeader(status)
	return status
}

// flushOnWrite flushes after each chunk so an event stream and a media
// download move as bytes arrive, instead of collecting the body first.
type flushOnWrite struct{ http.ResponseWriter }

func (f flushOnWrite) Write(p []byte) (int, error) {
	n, err := f.ResponseWriter.Write(p)
	if fl, ok := f.ResponseWriter.(http.Flusher); ok {
		fl.Flush()
	}
	return n, err
}

func switchProtocol(w http.ResponseWriter, resp *http.Response) {
	back, ok := resp.Body.(io.ReadWriteCloser)
	if !ok {
		_ = resp.Body.Close()
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	conn, brw, err := http.NewResponseController(w).Hijack()
	if err != nil {
		_ = back.Close()
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	copyHeader(w.Header(), resp.Header, true)
	resp.Header = w.Header()
	resp.Body = nil
	if err := resp.Write(brw); err != nil {
		_ = conn.Close()
		_ = back.Close()
		return
	}
	if err := brw.Flush(); err != nil {
		_ = conn.Close()
		_ = back.Close()
		return
	}
	var once sync.Once
	closeBoth := func() {
		once.Do(func() {
			_ = conn.Close()
			_ = back.Close()
		})
	}
	go func() {
		_, _ = io.Copy(conn, back)
		closeBoth()
	}()
	go func() {
		_, _ = io.Copy(back, conn)
		closeBoth()
	}()
}

func isUpgrade(h http.Header) bool {
	for _, v := range h["Connection"] {
		for _, part := range strings.Split(v, ",") {
			if strings.EqualFold(strings.TrimSpace(part), "upgrade") {
				return true
			}
		}
	}
	return false
}

// hopByHop are the headers RFC 7230 says a proxy does not forward.
var hopByHop = map[string]bool{
	"Connection":          true,
	"Proxy-Connection":    true,
	"Keep-Alive":          true,
	"Proxy-Authenticate":  true,
	"Proxy-Authorization": true,
	"Te":                  true,
	"Trailer":             true,
	"Transfer-Encoding":   true,
	"Upgrade":             true,
}

func copyHeader(dst, src http.Header, keepUpgrade bool) {
	named := map[string]bool{}
	for _, v := range src["Connection"] {
		for _, part := range strings.Split(v, ",") {
			if part = strings.TrimSpace(part); part != "" {
				named[http.CanonicalHeaderKey(part)] = true
			}
		}
	}
	for k, vs := range src {
		keep := keepUpgrade && (k == "Connection" || k == "Upgrade")
		if hopByHop[k] && !keep {
			continue
		}
		if named[k] && !keep {
			continue
		}
		for _, v := range vs {
			dst.Add(k, v)
		}
	}
}

func parseUpstream(s string) (*url.URL, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil, errors.New("upstream is empty")
	}
	if !strings.Contains(s, "://") {
		s = "http://" + s
	}
	u, err := url.Parse(s)
	if err != nil || u.Host == "" {
		return nil, errors.New("upstream is not an address like http://100.64.0.1")
	}
	defaultPort := map[string]string{"http": "80", "https": "443"}[u.Scheme]
	if defaultPort == "" {
		return nil, errors.New("upstream scheme is not supported; use an https:// or http:// address")
	}
	if u.Port() == "" {
		u.Host = net.JoinHostPort(u.Hostname(), defaultPort)
	}
	return &url.URL{Scheme: u.Scheme, Host: u.Host}, nil
}
