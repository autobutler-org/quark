package opds

import (
	"errors"
	"log/slog"
	"mime"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// streamLimiter caps concurrent book download streams per account so bulk
// downloads from a reading app never exhaust appliance disk I/O.
type streamLimiter struct {
	mu     sync.Mutex
	cap    int
	active map[int64]int
}

func newStreamLimiter(perUserCap int) *streamLimiter {
	return &streamLimiter{
		cap:    perUserCap,
		active: make(map[int64]int),
	}
}

func (l *streamLimiter) acquire(userID int64) (func(), bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.active[userID] >= l.cap {
		return nil, false
	}
	l.active[userID]++
	released := false
	return func() {
		l.mu.Lock()
		defer l.mu.Unlock()
		if released {
			return
		}
		released = true
		if l.active[userID] <= 1 {
			delete(l.active, userID)
		} else {
			l.active[userID]--
		}
	}, true
}

func (h *handler) serveCover(size photos.Size) gin.HandlerFunc {
	return func(c *gin.Context) {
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
		ctx := c.Request.Context()
		book, fsys, err := h.catalog.ResolveBook(ctx, access, id)
		if errors.Is(err, books.ErrNoBook) {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		src, err := fsys.Stat(ctx, book.RelPath)
		if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}

		prepared, err := photos.PrepareBookCover(photos.PrepareBookCoverParams{
			Ctx:        ctx,
			Queries:    h.deps.Database.Queries,
			FS:         fsys,
			Serial:     book.DeviceSerial,
			RelPath:    book.RelPath,
			SrcModTime: src.ModTime,
			SrcSize:    src.Size,
			Size:       size,
		})
		if err == nil && !prepared.Hit {
			if sem := h.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
				if !sem.AcquireDefault(ctx) {
					slog.Warn("opds: IO semaphore timed out (book cover)", "bookID", id)
					c.Header("Retry-After", "5")
					c.AbortWithStatus(http.StatusServiceUnavailable)
					return
				}
				defer sem.Release()
			}
			var generated photos.GenerateResult
			generated, err = photos.GenerateBookCover(photos.GenerateBookCoverParams{
				Ctx:        ctx,
				Queries:    h.deps.Database.Queries,
				FS:         fsys,
				Serial:     book.DeviceSerial,
				RelPath:    book.RelPath,
				Cover:      prepared.Cover,
				Width:      prepared.Width,
				Height:     prepared.Height,
				CachedPath: prepared.CachedPath,
			})
			prepared.CachedModTime = generated.CachedModTime
		}
		if err == nil {
			serveCachedJPEG(c, prepared.CachedPath, prepared.CachedModTime)
			return
		}
		if !errors.Is(err, photos.ErrNoCover) && !errors.Is(err, photos.ErrUnsupportedSource) && !errors.Is(err, photos.ErrImageTooLarge) {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !photos.IsPDF(book.RelPath) {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		clientThumb, err := photos.FromClientThumbnail(photos.FromClientThumbnailParams{
			Queries:       h.deps.Database.Queries,
			Serial:        book.DeviceSerial,
			RelPath:       book.RelPath,
			FilePath:      "/" + book.RelPath,
			SourceModTime: src.ModTime,
			SourceSize:    src.Size,
			Size:          size,
		})
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		if !clientThumb.Found {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		serveCachedJPEG(c, clientThumb.CachedPath, clientThumb.CachedModTime)
	}
}

func serveCachedJPEG(c *gin.Context, cachedPath string, cachedModTime time.Time) {
	etag := photos.ETagFromModTime(cachedModTime)
	c.Header("ETag", etag)
	c.Header("Cache-Control", "private, max-age=86400")
	c.Header("Content-Type", "image/jpeg")
	c.Header("X-Content-Type-Options", "nosniff")

	if c.GetHeader("If-None-Match") == etag {
		c.Status(http.StatusNotModified)
		return
	}
	f, err := photos.OpenCached(cachedPath)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	defer f.Close()
	http.ServeContent(c.Writer, c.Request, "", cachedModTime, f)
}

func (h *handler) downloadBook(c *gin.Context) {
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
	ctx := c.Request.Context()
	book, fsys, err := h.catalog.ResolveBook(ctx, access, id)
	if errors.Is(err, books.ErrNoBook) {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	release, acquired := h.streams.acquire(access.Principal().UserID)
	if !acquired {
		c.Header("Retry-After", "5")
		c.AbortWithStatus(http.StatusServiceUnavailable)
		return
	}
	defer release()

	info, err := fsys.Stat(ctx, book.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) || (err == nil && info.IsDir) {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	f, err := fsys.Open(ctx, book.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		c.AbortWithStatus(http.StatusNotFound)
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	defer f.Close()

	filename := downloadFilename(book.RelPath)
	c.Header("Content-Type", MIMETypeForBook(book.Format, book.RelPath))
	if disp := mime.FormatMediaType("attachment", map[string]string{"filename": filename}); disp != "" {
		c.Header("Content-Disposition", disp)
	}
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")

	// Stream directly from the seekable vfs.File without buffering; handles
	// HEAD and RFC 7233 Range resume natively.
	http.ServeContent(c.Writer, c.Request, info.Name, info.ModTime, f)
}
