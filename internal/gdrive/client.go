package gdrive

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	maxAPIErrorBody      = 64 * 1024
	maxHTTPRetries       = 6
	maxRangeResumes      = 5
	maxChecksumRetries   = 2
	maxOperationPolls    = 120
	defaultPollInterval  = 2 * time.Second
	maxPollInterval      = 15 * time.Second
	maxRetryBackoff      = 60 * time.Second
	tokenRefreshSkew     = 2 * time.Minute
	listFilesFieldsParam = "nextPageToken,files(id,name,mimeType,parents,size,md5Checksum,headRevisionId,modifiedTime,shortcutDetails(targetId,targetMimeType))"
)

// Client talks to Google Drive API v3 and Google OAuth 2.0 endpoints with
// automatic access-token refresh and Retry-After / rateLimitExceeded backoff.
type Client struct {
	apiBaseURL   string
	oauthBaseURL string
	httpClient   *http.Client
	now          func() time.Time
	sleep        func(ctx context.Context, d time.Duration) error
	onTokenSave  func(TokenRecord)
	onRateLimit  func(limited bool)

	mu    sync.Mutex
	token TokenRecord
}

// ClientParams configures NewClient.
type ClientParams struct {
	APIBaseURL   string
	OAuthBaseURL string
	HTTPClient   *http.Client
	Token        TokenRecord
	Now          func() time.Time
	Sleep        func(ctx context.Context, d time.Duration) error
	OnTokenSave  func(TokenRecord)
	OnRateLimit  func(limited bool)
}

// NewClient constructs a Google Drive API v3 client.
func NewClient(params ClientParams) *Client {
	apiBase := strings.TrimRight(params.APIBaseURL, "/")
	if apiBase == "" {
		apiBase = DefaultAPIBaseURL
	}
	oauthBase := strings.TrimRight(params.OAuthBaseURL, "/")
	if oauthBase == "" {
		oauthBase = DefaultOAuthBaseURL
	}
	httpClient := params.HTTPClient
	if httpClient == nil {
		httpClient = &http.Client{}
	}
	now := params.Now
	if now == nil {
		now = time.Now
	}
	sleep := params.Sleep
	if sleep == nil {
		sleep = defaultSleep
	}
	return &Client{
		apiBaseURL:   apiBase,
		oauthBaseURL: oauthBase,
		httpClient:   httpClient,
		token:        params.Token,
		now:          now,
		sleep:        sleep,
		onTokenSave:  params.OnTokenSave,
		onRateLimit:  params.OnRateLimit,
	}
}

func (c *Client) accessToken(ctx context.Context, forceRefresh bool) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()

	needsRefresh := forceRefresh ||
		c.token.AccessToken == "" ||
		(!c.token.Expiry.IsZero() && c.now().Add(tokenRefreshSkew).After(c.token.Expiry))
	if !needsRefresh {
		return c.token.AccessToken, nil
	}
	updated, err := RefreshAccessToken(ctx, c.httpClient, c.oauthBaseURL, c.token, c.now)
	if err != nil {
		return "", err
	}
	c.token = updated
	if c.onTokenSave != nil {
		c.onTokenSave(updated)
	}
	return c.token.AccessToken, nil
}

// ListMyDrive lists every owned, non-trashed item in My Drive in a single
// paginated files.list pass (corpora=user, spaces=drive, trashed=false,
// 'me' in owners). Shared with me, Shared drives, and appDataFolder are
// excluded by the query parameters.
func (c *Client) ListMyDrive(ctx context.Context) ([]DriveFile, error) {
	var all []DriveFile
	pageToken := ""
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		q := url.Values{
			"corpora":                   {"user"},
			"spaces":                    {"drive"},
			"includeItemsFromAllDrives": {"false"},
			"supportsAllDrives":         {"false"},
			"q":                         {"'me' in owners and trashed = false"},
			"pageSize":                  {"1000"},
			"fields":                    {listFilesFieldsParam},
		}
		if pageToken != "" {
			q.Set("pageToken", pageToken)
		}
		endpoint := c.apiBaseURL + "/drive/v3/files?" + q.Encode()

		resp, err := c.doWithRetry(ctx, func(ctx context.Context) (*http.Request, error) {
			return http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
		})
		if err != nil {
			return nil, fmt.Errorf("list Google Drive files: %w", err)
		}
		var page struct {
			NextPageToken string      `json:"nextPageToken"`
			Files         []DriveFile `json:"files"`
		}
		decErr := json.NewDecoder(resp.Body).Decode(&page)
		resp.Body.Close()
		if decErr != nil {
			return nil, fmt.Errorf("decode Google Drive file listing: %w", decErr)
		}
		all = append(all, page.Files...)
		if page.NextPageToken == "" {
			break
		}
		pageToken = page.NextPageToken
	}
	return all, nil
}

// DownloadBlobToVFS streams a non-Workspace Drive file via
// GET /drive/v3/files/{id}?alt=media with Range resume on mid-stream drops and
// MD5 verification before atomic commit into fsys.
func (c *Client) DownloadBlobToVFS(
	ctx context.Context,
	fsys vfs.VFS,
	targetPath string,
	file DriveFile,
	onBytes func(delta int64),
) (int64, error) {
	expectedMD5 := strings.ToLower(strings.TrimSpace(file.MD5Checksum))
	var lastErr error
	for attempt := 0; attempt <= maxChecksumRetries; attempt++ {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		reader := &blobStreamReader{
			ctx:         ctx,
			client:      c,
			fileID:      file.ID,
			expectedMD5: expectedMD5,
			hasher:      md5.New(),
			onBytes:     onBytes,
		}
		err := fsys.Write(ctx, targetPath, reader, vfs.WriteOptions{})
		_ = reader.Close()
		if err == nil {
			return reader.written, nil
		}
		lastErr = err
		if errors.Is(err, ErrChecksumMismatch) && attempt < maxChecksumRetries {
			continue
		}
		return reader.written, err
	}
	return 0, lastErr
}

type blobStreamReader struct {
	ctx         context.Context
	client      *Client
	fileID      string
	expectedMD5 string
	hasher      hash.Hash
	onBytes     func(delta int64)

	body         io.ReadCloser
	written      int64
	rangeResumes int
	verified     bool
}

func (r *blobStreamReader) openAt(offset int64) error {
	if r.body != nil {
		_ = r.body.Close()
		r.body = nil
	}
	endpoint := r.client.apiBaseURL + "/drive/v3/files/" + url.PathEscape(r.fileID) + "?alt=media"
	resp, err := r.client.doWithRetry(r.ctx, func(ctx context.Context) (*http.Request, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
		if err != nil {
			return nil, err
		}
		if offset > 0 {
			req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		}
		return req, nil
	})
	if err != nil {
		return err
	}
	if offset > 0 && resp.StatusCode != http.StatusPartialContent {
		resp.Body.Close()
		return fmt.Errorf("expected 206 Partial Content for range resume at byte %d, got %d", offset, resp.StatusCode)
	}
	r.body = resp.Body
	return nil
}

func (r *blobStreamReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	for {
		if r.body == nil {
			if err := r.openAt(r.written); err != nil {
				return 0, err
			}
		}
		n, err := r.body.Read(p)
		if n > 0 {
			_, _ = r.hasher.Write(p[:n])
			r.written += int64(n)
			if r.onBytes != nil {
				r.onBytes(int64(n))
			}
		}
		if err == nil {
			return n, nil
		}
		if errors.Is(err, io.EOF) {
			_ = r.body.Close()
			r.body = nil
			if !r.verified && r.expectedMD5 != "" {
				r.verified = true
				got := hex.EncodeToString(r.hasher.Sum(nil))
				if got != r.expectedMD5 {
					return n, fmt.Errorf("%w: got %s want %s", ErrChecksumMismatch, got, r.expectedMD5)
				}
			}
			return n, io.EOF
		}
		// Mid-stream read error: attempt Range resume if context is still active.
		_ = r.body.Close()
		r.body = nil
		if r.ctx.Err() != nil {
			return n, r.ctx.Err()
		}
		if r.written > 0 && r.rangeResumes < maxRangeResumes {
			r.rangeResumes++
			backoff := min(time.Second<<uint(r.rangeResumes-1), maxRetryBackoff)
			if sleepErr := r.client.sleep(r.ctx, backoff); sleepErr != nil {
				return n, sleepErr
			}
			if n > 0 {
				return n, nil
			}
			continue
		}
		return n, err
	}
}

func (r *blobStreamReader) Close() error {
	if r.body != nil {
		err := r.body.Close()
		r.body = nil
		return err
	}
	return nil
}

type driveOperation struct {
	Name  string `json:"name"`
	Done  bool   `json:"done"`
	Error *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
	Response *struct {
		DownloadURI string `json:"downloadUri"`
	} `json:"response"`
}

// ExportWorkspaceToVFS exports a Google Doc, Sheet, Slides, Drawing, or Google
// Vid via POST /drive/v3/files/{id}/download?mimeType=... (long-running
// operation polling to completion and streaming response.downloadUri into
// fsys). It never calls files.export.
func (c *Client) ExportWorkspaceToVFS(
	ctx context.Context,
	fsys vfs.VFS,
	targetPath string,
	fileID string,
	targetMimeType string,
	onBytes func(delta int64),
) (int64, error) {
	startURL := c.apiBaseURL + "/drive/v3/files/" + url.PathEscape(fileID) +
		"/download?mimeType=" + url.QueryEscape(targetMimeType)

	resp, err := c.doWithRetry(ctx, func(ctx context.Context) (*http.Request, error) {
		return http.NewRequestWithContext(ctx, http.MethodPost, startURL, nil)
	})
	if err != nil {
		return 0, fmt.Errorf("start workspace download: %w", err)
	}
	var op driveOperation
	decErr := json.NewDecoder(resp.Body).Decode(&op)
	resp.Body.Close()
	if decErr != nil {
		return 0, fmt.Errorf("decode download operation: %w", decErr)
	}

	pollDelay := defaultPollInterval
	for polls := 0; !op.Done; polls++ {
		if polls >= maxOperationPolls {
			return 0, errors.New("timed out waiting for Google Drive conversion operation")
		}
		if err := c.sleep(ctx, pollDelay); err != nil {
			return 0, err
		}
		pollDelay = min(pollDelay*2, maxPollInterval)

		opPath := strings.TrimPrefix(op.Name, "/")
		if !strings.HasPrefix(opPath, "operations/") {
			opPath = "operations/" + opPath
		}
		pollURL := c.apiBaseURL + "/drive/v3/" + opPath
		pollResp, err := c.doWithRetry(ctx, func(ctx context.Context) (*http.Request, error) {
			return http.NewRequestWithContext(ctx, http.MethodGet, pollURL, nil)
		})
		if err != nil {
			return 0, fmt.Errorf("poll conversion operation: %w", err)
		}
		op = driveOperation{}
		decErr := json.NewDecoder(pollResp.Body).Decode(&op)
		pollResp.Body.Close()
		if decErr != nil {
			return 0, fmt.Errorf("decode conversion operation status: %w", decErr)
		}
	}

	if op.Error != nil {
		return 0, fmt.Errorf("conversion failed (%d): %s", op.Error.Code, op.Error.Message)
	}
	if op.Response == nil || strings.TrimSpace(op.Response.DownloadURI) == "" {
		return 0, errors.New("conversion operation finished without a downloadUri")
	}

	dlURI := op.Response.DownloadURI
	dlResp, err := c.doWithRetry(ctx, func(ctx context.Context) (*http.Request, error) {
		return http.NewRequestWithContext(ctx, http.MethodGet, dlURI, nil)
	})
	if err != nil {
		return 0, fmt.Errorf("download converted file: %w", err)
	}
	defer dlResp.Body.Close()

	cr := &countingContextReader{
		ctx:     ctx,
		r:       dlResp.Body,
		onBytes: onBytes,
	}
	if err := fsys.Write(ctx, targetPath, cr, vfs.WriteOptions{}); err != nil {
		return cr.written, err
	}
	return cr.written, nil
}

type countingContextReader struct {
	ctx     context.Context
	r       io.Reader
	written int64
	onBytes func(delta int64)
}

func (c *countingContextReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := c.r.Read(p)
	if n > 0 {
		c.written += int64(n)
		if c.onBytes != nil {
			c.onBytes(int64(n))
		}
	}
	return n, err
}

type driveAPIErrorBody struct {
	Error struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Errors  []struct {
			Reason  string `json:"reason"`
			Message string `json:"message"`
		} `json:"errors"`
	} `json:"error"`
}

func (c *Client) doWithRetry(ctx context.Context, buildReq func(context.Context) (*http.Request, error)) (*http.Response, error) {
	refreshedOnce := false
	for attempt := 0; attempt <= maxHTTPRetries; attempt++ {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		token, err := c.accessToken(ctx, false)
		if err != nil {
			return nil, err
		}
		req, err := buildReq(ctx)
		if err != nil {
			return nil, err
		}
		req.Header.Set("Authorization", "Bearer "+token)

		resp, err := c.httpClient.Do(req)
		if err != nil {
			if ctx.Err() != nil || attempt == maxHTTPRetries {
				return nil, err
			}
			backoff := min(time.Second<<uint(attempt), maxRetryBackoff)
			if sleepErr := c.sleep(ctx, backoff); sleepErr != nil {
				return nil, sleepErr
			}
			continue
		}

		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			if c.onRateLimit != nil {
				c.onRateLimit(false)
			}
			return resp, nil
		}

		body, _ := io.ReadAll(io.LimitReader(resp.Body, maxAPIErrorBody))
		resp.Body.Close()

		if resp.StatusCode == http.StatusUnauthorized && !refreshedOnce {
			refreshedOnce = true
			if _, refreshErr := c.accessToken(ctx, true); refreshErr != nil {
				return nil, refreshErr
			}
			continue
		}

		var apiErr driveAPIErrorBody
		_ = json.Unmarshal(body, &apiErr)
		rateLimited := resp.StatusCode == http.StatusTooManyRequests || isRateLimitAPIError(resp.StatusCode, apiErr)
		retryable5xx := resp.StatusCode >= 500 && resp.StatusCode <= 504

		if (rateLimited || retryable5xx) && attempt < maxHTTPRetries {
			if rateLimited && c.onRateLimit != nil {
				c.onRateLimit(true)
			}
			wait := parseRetryAfter(resp.Header.Get("Retry-After"), c.now())
			if wait <= 0 {
				wait = min(time.Second<<uint(attempt), maxRetryBackoff)
			}
			if sleepErr := c.sleep(ctx, wait); sleepErr != nil {
				return nil, sleepErr
			}
			continue
		}

		msg := strings.TrimSpace(apiErr.Error.Message)
		if msg == "" {
			msg = strings.TrimSpace(string(body))
		}
		if msg == "" {
			msg = http.StatusText(resp.StatusCode)
		}
		return nil, fmt.Errorf("drive API status %d: %s", resp.StatusCode, msg)
	}
	return nil, errors.New("drive API request exhausted retries")
}

func isRateLimitAPIError(status int, apiErr driveAPIErrorBody) bool {
	if status != http.StatusForbidden {
		return false
	}
	for _, e := range apiErr.Error.Errors {
		switch e.Reason {
		case "rateLimitExceeded", "userRateLimitExceeded", "downloadQuotaExceeded", "sharingRateLimitExceeded":
			return true
		}
	}
	return strings.Contains(apiErr.Error.Message, "rateLimitExceeded") ||
		strings.Contains(strings.ToLower(apiErr.Error.Message), "rate limit exceeded")
}

func parseRetryAfter(val string, now time.Time) time.Duration {
	v := strings.TrimSpace(val)
	if v == "" {
		return 0
	}
	if secs, err := strconv.Atoi(v); err == nil {
		if secs < 0 {
			return 0
		}
		return time.Duration(secs) * time.Second
	}
	if t, err := http.ParseTime(v); err == nil {
		d := t.Sub(now)
		if d < 0 {
			return 0
		}
		return d
	}
	return 0
}
