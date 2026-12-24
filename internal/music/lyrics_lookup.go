package music

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/time/rate"

	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
)

// The lookup asks one service, LRCLIB: a free lyrics database whose server is
// MIT-licensed and whose API takes no account and no key. Its documentation
// asks a client to name itself in User-Agent and to honor Retry-After.
const (
	// LyricsLookupServiceName is the service's name, as Settings shows it.
	LyricsLookupServiceName = "LRCLIB"
	// LyricsLookupHost is the only host a lookup contacts.
	LyricsLookupHost = "lrclib.net"

	lyricsLookupBaseURL = "https://" + LyricsLookupHost
	// lyricsLookupTimeout bounds one whole request, connecting included.
	lyricsLookupTimeout = 5 * time.Second
	// maxLyricsLookupFieldBytes caps a title, artist or album sent out.
	maxLyricsLookupFieldBytes = 512
	// lyricsLookupMaxDurationSeconds is the longest track length the service
	// accepts; a longer or unknown length is left out of the request.
	lyricsLookupMaxDurationSeconds = 3600
	// lyricsLookupNotFoundTTL is how long "no lyrics found" is remembered
	// before the same question may be asked again: the service adds songs.
	lyricsLookupNotFoundTTL = 7 * 24 * time.Hour
	// lyricsLookupDefaultRetryAfter and lyricsLookupMaxRetryAfter bound the
	// pause after the service says it is busy.
	lyricsLookupDefaultRetryAfter = time.Minute
	lyricsLookupMaxRetryAfter     = time.Hour
)

// Lookup rate limits. A person may send a few lookups in a row and then one
// every ten seconds; the whole Quark sends at most one every two seconds on
// average, well under what the service allows a named client.
const (
	lyricsLookupUserEvery   = 10 * time.Second
	lyricsLookupUserBurst   = 5
	lyricsLookupGlobalEvery = 2 * time.Second
	lyricsLookupGlobalBurst = 10
)

// LyricsLookupStatus is how a lookup ended.
type LyricsLookupStatus string

const (
	// LyricsLookupFound means the service had lyrics for the song.
	LyricsLookupFound LyricsLookupStatus = "found"
	// LyricsLookupNotFound means the service had none.
	LyricsLookupNotFound LyricsLookupStatus = "not_found"
	// LyricsLookupInstrumental means the service lists the song as having
	// no words.
	LyricsLookupInstrumental LyricsLookupStatus = "instrumental"
)

// Lookup failures a handler tells apart.
var (
	// ErrLyricsLookupInvalid is a lookup with no song title or no artist, or
	// with a field too long to send.
	ErrLyricsLookupInvalid = errors.New("music: a lyrics lookup needs a song title and an artist")
	// ErrLyricsLookupTimeout is a service that did not answer in time.
	ErrLyricsLookupTimeout = errors.New("music: the lyrics service did not answer in time")
	// ErrLyricsLookupUpstream is an answer the Quark could not use: an
	// unexpected status, one that is too large, or one that is not the
	// service's JSON.
	ErrLyricsLookupUpstream = errors.New("music: the lyrics service sent an answer the Quark could not use")
	// ErrLyricsLookupNoResult is a save with no found lookup behind it.
	ErrLyricsLookupNoResult = errors.New("music: no looked-up lyrics to save for this track")
)

// LyricsLookupThrottledError is a lookup refused because too many were sent,
// by this Quark's own limits or by the service.
type LyricsLookupThrottledError struct {
	// RetryAfter is how long to wait before trying again.
	RetryAfter time.Duration
}

func (e *LyricsLookupThrottledError) Error() string {
	return "music: too many lyrics lookups, try again later"
}

// LyricsLookupQuery is everything a lookup sends about a song. Nothing else
// leaves the Quark: no file name, path, account or device.
type LyricsLookupQuery struct {
	// Title is the song title, required.
	Title string
	// Artist is the artist, required.
	Artist string
	// Album is the album, left out when empty.
	Album string
	// DurationSeconds is the track's length, left out when not between 1 and
	// 3600.
	DurationSeconds int
}

// normalized trims the query and checks it can be sent.
func (q LyricsLookupQuery) normalized() (LyricsLookupQuery, error) {
	q.Title = strings.TrimSpace(q.Title)
	q.Artist = strings.TrimSpace(q.Artist)
	q.Album = strings.TrimSpace(q.Album)
	if q.Title == "" || q.Artist == "" {
		return q, ErrLyricsLookupInvalid
	}
	for _, field := range []string{q.Title, q.Artist, q.Album} {
		if len(field) > maxLyricsLookupFieldBytes || !utf8.ValidString(field) {
			return q, ErrLyricsLookupInvalid
		}
	}
	if q.DurationSeconds < 1 || q.DurationSeconds > lyricsLookupMaxDurationSeconds {
		q.DurationSeconds = 0
	}
	return q, nil
}

// values is the query string sent to the service.
func (q LyricsLookupQuery) values() url.Values {
	v := url.Values{"track_name": {q.Title}, "artist_name": {q.Artist}}
	if q.Album != "" {
		v.Set("album_name", q.Album)
	}
	if q.DurationSeconds > 0 {
		v.Set("duration", strconv.Itoa(q.DurationSeconds))
	}
	return v
}

// digest names the query in a cache entry without keeping its words apart
// from the result.
func (q LyricsLookupQuery) digest() string {
	sum := sha256.Sum256([]byte(q.values().Encode()))
	return hex.EncodeToString(sum[:])
}

// LyricsLookupResult is what a lookup found.
type LyricsLookupResult struct {
	Status LyricsLookupStatus `json:"status" enum:"found,not_found,instrumental"`
	// Synced is true when every line carries the time it is sung at.
	Synced bool `json:"synced"`
	// Lines are the lyrics, empty unless Status is found.
	Lines []LyricLine `json:"lines"`
}

// LyricsLookupServiceParams configures a LyricsLookupService. The zero value
// is what the server runs with.
type LyricsLookupServiceParams struct {
	// BaseURL replaces the service's address, for a test's fake server.
	BaseURL string
	// CacheDir replaces the directory results are kept in, by default
	// cache/lyrics-lookup in the data directory.
	CacheDir string
	// Timeout replaces the five seconds one request may take.
	Timeout time.Duration
}

// LyricsLookupService looks one song's lyrics up online and remembers the
// answer on disk, so the same question is not sent twice. It only runs when
// a handler calls it for a person who asked: nothing here is scheduled.
type LyricsLookupService struct {
	baseURL   string
	userAgent string
	client    *http.Client
	cache     *lyricsLookupCache
	users     *ratelimitutil.Limiter
	global    *rate.Limiter

	// mu sends one request at a time, which the service asks of clients, and
	// guards blockedUntil.
	mu           sync.Mutex
	blockedUntil time.Time
}

// NewLyricsLookupService builds the lookup service.
func NewLyricsLookupService(params LyricsLookupServiceParams) *LyricsLookupService {
	if params.BaseURL == "" {
		params.BaseURL = lyricsLookupBaseURL
	}
	if params.Timeout <= 0 {
		params.Timeout = lyricsLookupTimeout
	}
	return &LyricsLookupService{
		baseURL: strings.TrimSuffix(params.BaseURL, "/"),
		// The software's name and version, as the service asks. It names no
		// household: every Quark of a release sends the same words.
		userAgent: lyricsLookupUserAgent(),
		client: &http.Client{
			Timeout: params.Timeout,
			// No cookie jar, and a redirect is an answer, not somewhere to go:
			// the song's details are only ever sent to the one host.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		cache:  &lyricsLookupCache{dir: params.CacheDir},
		users:  ratelimitutil.NewWithRate(rate.Every(lyricsLookupUserEvery), lyricsLookupUserBurst),
		global: rate.NewLimiter(rate.Every(lyricsLookupGlobalEvery), lyricsLookupGlobalBurst),
	}
}

// lyricsLookupUserAgent is "Quark/<release> (<project page>)", or Quark/dev
// for a build with no release number.
func lyricsLookupUserAgent() string {
	release := versionutil.Semver
	if release == versionutil.NoSemver || release == "" {
		release = "dev"
	}
	return "Quark/" + release + " (https://github.com/autobutler-org/quark)"
}

// LookupParams names the track a person asked about and what to send.
type LookupParams struct {
	Ctx context.Context
	// UserID is the person asking, for their rate limit.
	UserID int64
	// Serial and RelPath name the track the answer is remembered for. They
	// are never sent.
	Serial  string
	RelPath string
	Query   LyricsLookupQuery
}

// Lookup returns the lyrics the service has for a song. The answer for a
// track is remembered, so asking again with the same details sends nothing;
// "not found" is remembered for a week. A failed lookup is not remembered.
func (s *LyricsLookupService) Lookup(params LookupParams) (LyricsLookupResult, error) {
	query, err := params.Query.normalized()
	if err != nil {
		return LyricsLookupResult{}, err
	}
	if cached, ok := s.cached(params.Serial, params.RelPath, query); ok {
		return cached, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// A second tap that waited behind the first finds its answer here.
	if cached, ok := s.cached(params.Serial, params.RelPath, query); ok {
		return cached, nil
	}
	if wait := time.Until(s.blockedUntil); wait > 0 {
		return LyricsLookupResult{}, &LyricsLookupThrottledError{RetryAfter: wait}
	}
	if !s.users.Allow(strconv.FormatInt(params.UserID, 10)) {
		return LyricsLookupResult{}, &LyricsLookupThrottledError{RetryAfter: lyricsLookupUserEvery}
	}
	if !s.global.Allow() {
		return LyricsLookupResult{}, &LyricsLookupThrottledError{RetryAfter: lyricsLookupGlobalEvery}
	}
	result, err := s.fetch(params.Ctx, query)
	if throttled, ok := errors.AsType[*LyricsLookupThrottledError](err); ok {
		s.blockedUntil = time.Now().Add(throttled.RetryAfter)
	}
	if err != nil {
		return LyricsLookupResult{}, err
	}
	// A result that cannot be remembered is still the answer.
	_ = s.cache.put(params.Serial, params.RelPath, lyricsLookupEntry{
		Query:     query.digest(),
		FetchedAt: time.Now().UTC(),
		Result:    result,
	})
	return result, nil
}

// Saved returns the found lyrics remembered for a track, for saving them
// beside it. It sends nothing.
func (s *LyricsLookupService) Saved(serial, relPath string) (LyricsLookupResult, error) {
	entry, ok := s.cache.get(serial, relPath)
	if !ok || entry.Result.Status != LyricsLookupFound || len(entry.Result.Lines) == 0 {
		return LyricsLookupResult{}, ErrLyricsLookupNoResult
	}
	return entry.Result, nil
}

// cached returns the remembered answer to query for a track.
func (s *LyricsLookupService) cached(serial, relPath string, query LyricsLookupQuery) (LyricsLookupResult, bool) {
	entry, ok := s.cache.get(serial, relPath)
	if !ok || entry.Query != query.digest() {
		return LyricsLookupResult{}, false
	}
	if entry.Result.Status == LyricsLookupNotFound && time.Since(entry.FetchedAt) > lyricsLookupNotFoundTTL {
		return LyricsLookupResult{}, false
	}
	return entry.Result, true
}

// lrclibRecord is the part of the service's lyrics record the Quark reads.
type lrclibRecord struct {
	Instrumental bool    `json:"instrumental"`
	PlainLyrics  *string `json:"plainLyrics"`
	SyncedLyrics *string `json:"syncedLyrics"`
}

// fetch sends the one request a lookup makes: GET /api/get with the song's
// title, artist, album and length, and a User-Agent naming the software.
func (s *LyricsLookupService) fetch(ctx context.Context, query LyricsLookupQuery) (LyricsLookupResult, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.baseURL+"/api/get?"+query.values().Encode(), nil)
	if err != nil {
		return LyricsLookupResult{}, fmt.Errorf("%w: %v", ErrLyricsLookupUpstream, err)
	}
	req.Header.Set("User-Agent", s.userAgent)
	req.Header.Set("Accept", "application/json")
	resp, err := s.client.Do(req)
	if err != nil {
		return LyricsLookupResult{}, lookupTransportError(err)
	}
	defer func() { _ = resp.Body.Close() }()
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound:
		return LyricsLookupResult{Status: LyricsLookupNotFound, Lines: []LyricLine{}}, nil
	case http.StatusTooManyRequests, http.StatusServiceUnavailable:
		return LyricsLookupResult{}, &LyricsLookupThrottledError{RetryAfter: retryAfter(resp.Header.Get("Retry-After"))}
	default:
		return LyricsLookupResult{}, fmt.Errorf("%w: status %d", ErrLyricsLookupUpstream, resp.StatusCode)
	}
	// Bounded: an answer past the cap is refused, not cut.
	body, err := io.ReadAll(io.LimitReader(resp.Body, MaxLyricsBytes+1))
	if err != nil {
		return LyricsLookupResult{}, lookupTransportError(err)
	}
	if len(body) > MaxLyricsBytes {
		return LyricsLookupResult{}, fmt.Errorf("%w: answer over %d bytes", ErrLyricsLookupUpstream, MaxLyricsBytes)
	}
	var record lrclibRecord
	if err := json.Unmarshal(body, &record); err != nil {
		return LyricsLookupResult{}, fmt.Errorf("%w: not the service's JSON", ErrLyricsLookupUpstream)
	}
	return record.result(), nil
}

// result reads a record: synced lyrics when it has timed lines, else its
// plain lyrics, else nothing.
func (r lrclibRecord) result() LyricsLookupResult {
	if r.SyncedLyrics != nil {
		if lines, synced := parseLyrics(*r.SyncedLyrics); synced && len(lines) > 0 {
			return LyricsLookupResult{Status: LyricsLookupFound, Synced: true, Lines: lines}
		}
	}
	if r.PlainLyrics != nil {
		if lines, _ := parseLyrics(*r.PlainLyrics); len(lines) > 0 {
			// Plain lyrics carry no times, whatever a stray tag in them says.
			for i := range lines {
				lines[i].TimeMs = 0
			}
			return LyricsLookupResult{Status: LyricsLookupFound, Lines: lines}
		}
	}
	if r.Instrumental {
		return LyricsLookupResult{Status: LyricsLookupInstrumental, Lines: []LyricLine{}}
	}
	return LyricsLookupResult{Status: LyricsLookupNotFound, Lines: []LyricLine{}}
}

// lookupTransportError tells a timeout from any other failure to reach the
// service or read its answer.
func lookupTransportError(err error) error {
	if errors.Is(err, context.DeadlineExceeded) {
		return ErrLyricsLookupTimeout
	}
	if netErr, ok := errors.AsType[net.Error](err); ok && netErr.Timeout() {
		return ErrLyricsLookupTimeout
	}
	// The cause is left out: a URL error's text carries the song's details.
	return fmt.Errorf("%w: request failed", ErrLyricsLookupUpstream)
}

// retryAfter reads a Retry-After header given in seconds, within bounds.
func retryAfter(header string) time.Duration {
	seconds, err := strconv.Atoi(strings.TrimSpace(header))
	if err != nil || seconds <= 0 {
		return lyricsLookupDefaultRetryAfter
	}
	return min(time.Duration(seconds)*time.Second, lyricsLookupMaxRetryAfter)
}

// FormatLRC writes lyrics as the text of a .lrc file: a [mm:ss.xx] time
// before each line when synced, the bare lines when not.
func FormatLRC(lines []LyricLine, synced bool) string {
	var b strings.Builder
	for _, line := range lines {
		if synced {
			cs := max(0, line.TimeMs) / 10
			fmt.Fprintf(&b, "[%02d:%02d.%02d]", cs/6000, cs/100%60, cs%100)
		}
		b.WriteString(line.Text)
		b.WriteByte('\n')
	}
	return b.String()
}
