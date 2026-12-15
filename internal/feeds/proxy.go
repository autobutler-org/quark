package feeds

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	// DefaultImageBytesLimit caps a single proxied entry image at 10 MiB.
	DefaultImageBytesLimit   int64 = 10 << 20
	defaultImageFetchTimeout       = 15 * time.Second
	maxImageKeyLength              = 128
)

var (
	// ErrImageNotFound reports an entry or image key the caller does not own
	// or that does not exist, another account's entries included.
	ErrImageNotFound error = serverutil.NewHttpError(http.StatusNotFound, "feed image not found")
	// ErrUnsupportedImageType reports an upstream asset that is not an
	// allowed raster image format (e.g., SVG, HTML, or script payloads).
	ErrUnsupportedImageType error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "unsupported image type")
	// ErrImageTooLarge reports an upstream image exceeding DefaultImageBytesLimit.
	ErrImageTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "image exceeded size limit")
	// ErrImageFetchFailed reports an upstream image that could not be fetched.
	ErrImageFetchFailed error = serverutil.NewHttpError(http.StatusBadGateway, "could not fetch image")
)

var allowedImageTypes = map[string]bool{
	"image/jpeg":               true,
	"image/png":                true,
	"image/gif":                true,
	"image/webp":               true,
	"image/avif":               true,
	"image/bmp":                true,
	"image/x-icon":             true,
	"image/vnd.microsoft.icon": true,
}

type imageFetchResponse struct {
	ContentType string
	Body        []byte
}

type imageFetcher interface {
	FetchImage(ctx context.Context, target *url.URL) (imageFetchResponse, error)
}

// ProxyImageParams configures ProxyEntryImage.
type ProxyImageParams struct {
	Ctx      context.Context
	Queries  db.Querier
	UserID   int64
	EntryID  int64
	ImageKey string
	Lookup   IPLookup
	Fetcher  imageFetcher
}

// ProxiedImage holds a validated raster image fetched from an entry's
// stored original URL.
type ProxiedImage struct {
	ContentType string
	Data        []byte
}

// ProxyEntryImage resolves a rewritten proxy image key for an entry owned by
// UserID, fetches the stored original_url through safeFetcher, verifies it is
// a safe raster image, and returns its canonical MIME type and bytes.
func ProxyEntryImage(params ProxyImageParams) (ProxiedImage, error) {
	if params.UserID <= 0 || params.EntryID <= 0 {
		return ProxiedImage{}, ErrImageNotFound
	}
	if params.Queries == nil {
		return ProxiedImage{}, ErrStoreFailed
	}
	key := strings.TrimSpace(params.ImageKey)
	if key == "" || len(key) > maxImageKeyLength || strings.ContainsAny(key, "/\\ \t\r\n") || hasControlOrBackslash(key) {
		return ProxiedImage{}, ErrImageNotFound
	}

	row, err := params.Queries.GetFeedEntryImageForUser(params.Ctx, db.GetFeedEntryImageForUserParams{
		EntryID:  params.EntryID,
		ImageKey: key,
		UserID:   params.UserID,
	})
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ProxiedImage{}, ErrImageNotFound
		}
		return ProxiedImage{}, scrubStore(err)
	}

	target, err := url.Parse(row.OriginalUrl)
	if err != nil {
		return ProxiedImage{}, ErrInvalidURL
	}

	fetcher := params.Fetcher
	if fetcher == nil {
		fetcher = safeFetcher{lookup: params.Lookup}
	}
	resp, err := fetcher.FetchImage(params.Ctx, target)
	if err != nil {
		return ProxiedImage{}, err
	}
	return ProxiedImage{
		ContentType: resp.ContentType,
		Data:        resp.Body,
	}, nil
}

// FetchImage retrieves a remote image using safeFetcher's pinned public-IP
// dialing, redirect SSRF checks, Referer stripping, byte cap, and strict
// raster-image content validation.
func (f safeFetcher) FetchImage(ctx context.Context, target *url.URL) (imageFetchResponse, error) {
	if target == nil {
		return imageFetchResponse{}, ErrInvalidURL
	}
	checked, err := checkAddress(ctx, target.String(), f.lookup)
	if err != nil {
		return imageFetchResponse{}, err
	}

	timeout := f.timeout
	if timeout <= 0 {
		timeout = defaultImageFetchTimeout
	}
	fetchCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	client := f.newClient(timeout)
	req, err := http.NewRequestWithContext(fetchCtx, http.MethodGet, checked.String(), nil)
	if err != nil {
		return imageFetchResponse{}, ErrInvalidURL
	}
	req.Header.Set("User-Agent", "Quark")
	req.Header.Set("Accept", "image/avif,image/webp,image/png,image/jpeg,image/gif,image/bmp,image/x-icon;q=0.8,*/*;q=0.1")

	resp, err := client.Do(req)
	if resp != nil && resp.Body != nil {
		defer resp.Body.Close()
	}
	if err != nil {
		if ctx.Err() != nil {
			return imageFetchResponse{}, ctx.Err()
		}
		return imageFetchResponse{}, scrubImageFetch(err)
	}
	if resp.StatusCode != http.StatusOK {
		return imageFetchResponse{}, ErrImageFetchFailed
	}

	declared := mediaType(resp.Header.Get("Content-Type"))
	if declared != "" && !allowedImageTypes[declared] && declared != "application/octet-stream" && declared != "binary/octet-stream" {
		return imageFetchResponse{}, ErrUnsupportedImageType
	}

	limit := f.maxImageBytes
	if limit <= 0 {
		limit = DefaultImageBytesLimit
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		if ctx.Err() != nil {
			return imageFetchResponse{}, ctx.Err()
		}
		return imageFetchResponse{}, ErrImageFetchFailed
	}
	if int64(len(body)) > limit {
		return imageFetchResponse{}, ErrImageTooLarge
	}
	if len(body) == 0 {
		return imageFetchResponse{}, ErrImageFetchFailed
	}

	final := resp.Request.URL
	if final == nil {
		final = checked
	}
	if _, err := checkAddress(fetchCtx, final.String(), f.lookup); err != nil {
		if ctx.Err() != nil {
			return imageFetchResponse{}, ctx.Err()
		}
		return imageFetchResponse{}, err
	}

	sniffed := sniffSafeRasterImage(body, declared)
	if sniffed == "" {
		return imageFetchResponse{}, ErrUnsupportedImageType
	}
	return imageFetchResponse{
		ContentType: sniffed,
		Body:        body,
	}, nil
}

func scrubImageFetch(err error) error {
	switch {
	case errors.Is(err, ErrForbiddenAddress):
		return ErrForbiddenAddress
	case errors.Is(err, ErrUnresolved):
		return ErrUnresolved
	case errors.Is(err, ErrInvalidURL):
		return ErrInvalidURL
	default:
		return ErrImageFetchFailed
	}
}

func sniffSafeRasterImage(body []byte, declared string) string {
	switch {
	case len(body) >= 8 && bytes.HasPrefix(body, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}):
		return "image/png"
	case len(body) >= 3 && body[0] == 0xFF && body[1] == 0xD8 && body[2] == 0xFF:
		return "image/jpeg"
	case len(body) >= 6 && (bytes.HasPrefix(body, []byte("GIF87a")) || bytes.HasPrefix(body, []byte("GIF89a"))):
		return "image/gif"
	case len(body) >= 12 && bytes.Equal(body[0:4], []byte("RIFF")) && bytes.Equal(body[8:12], []byte("WEBP")):
		return "image/webp"
	case isAVIF(body):
		return "image/avif"
	case len(body) >= 14 && body[0] == 'B' && body[1] == 'M':
		return "image/bmp"
	case len(body) >= 6 && body[0] == 0x00 && body[1] == 0x00 && (body[2] == 0x01 || body[2] == 0x02) && body[3] == 0x00 && (body[4] != 0 || body[5] != 0):
		if declared == "image/vnd.microsoft.icon" {
			return "image/vnd.microsoft.icon"
		}
		return "image/x-icon"
	default:
		return ""
	}
}

func isAVIF(body []byte) bool {
	if len(body) < 12 || !bytes.Equal(body[4:8], []byte("ftyp")) {
		return false
	}
	boxSize := int(binary.BigEndian.Uint32(body[0:4]))
	if boxSize < 12 {
		return false
	}
	end := min(len(body), min(boxSize, 512))
	if bytes.Equal(body[8:12], []byte("avif")) || bytes.Equal(body[8:12], []byte("avis")) {
		return true
	}
	for off := 16; off+4 <= end; off += 4 {
		brand := body[off : off+4]
		if bytes.Equal(brand, []byte("avif")) || bytes.Equal(brand, []byte("avis")) {
			return true
		}
	}
	return false
}
