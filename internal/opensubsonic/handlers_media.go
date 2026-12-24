package opensubsonic

import (
	"context"
	"errors"
	"log/slog"
	"mime"
	"net/http"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// streamLimiter caps concurrent audio streams per account so playback plus
// prefetch/offline-cache downloads never exhaust home-appliance disk I/O.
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

// handleStream serves original audio bytes directly over pkg/vfs with
// http.ServeContent (RFC 7233 Range + HEAD, zero full-file RAM buffering,
// direct-stream only with no server-side transcoding).
func (h *handler) handleStream(c *gin.Context, attachment bool) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	id, ok := parseTrackID(rawID)
	if !ok {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	tr, found, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	release, acquired := h.streams.acquire(access.Principal().UserID)
	if !acquired {
		c.Header("Retry-After", "5")
		c.AbortWithStatus(http.StatusServiceUnavailable)
		return
	}
	defer release()

	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, tr.Serial)
	if err != nil {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	info, err := fsys.Stat(ctx, tr.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) || (err == nil && info.IsDir) {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	f, err := fsys.Open(ctx, tr.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	defer f.Close()

	c.Header("Content-Type", storageutil.AudioMIMETypeFromExtension(path.Ext(tr.RelPath)))
	c.Header("Accept-Ranges", "bytes")
	c.Header("Cache-Control", "private, max-age=3600")
	c.Header("X-Content-Type-Options", "nosniff")
	if attachment {
		if disp := mime.FormatMediaType("attachment", map[string]string{"filename": path.Base(tr.RelPath)}); disp != "" {
			c.Header("Content-Disposition", disp)
		}
	}

	// Stream directly from the seekable vfs.File without buffering; handles
	// HEAD, If-Modified-Since, and RFC 7233 Range requests natively.
	http.ServeContent(c.Writer, c.Request, info.Name, info.ModTime, f)
}

// coverTier clamps OpenSubsonic ?size=<px> to Quark's three cached JPEG tiers
// so arbitrary client sizes cannot exhaust cache space or decode CPU.
func coverTier(rawSize string) photos.Size {
	trimmed := strings.TrimSpace(rawSize)
	if trimmed == "" {
		return photos.SizeLg
	}
	px, err := strconv.Atoi(trimmed)
	if err != nil || px <= 0 {
		return photos.SizeLg
	}
	switch {
	case px <= 120:
		return photos.SizeSm
	case px <= 280:
		return photos.SizeMd
	default:
		return photos.SizeLg
	}
}

func (h *handler) handleGetCoverArt(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}

	ctx := c.Request.Context()
	username, _ := ctxutil.Get[string](c, "username")
	serial, relPath, found, err := h.resolveCoverTrack(ctx, access, username, rawID)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found || !access.Check(serial, relPath, accessutil.Read).Readable {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, serial)
	if err != nil {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	size := coverTier(paramString(c, "size"))
	prepared, err := photos.PrepareCover(photos.PrepareCoverParams{
		Ctx:     ctx,
		Queries: h.deps.Database.Queries,
		Serial:  serial,
		RelPath: relPath,
		Size:    size,
	})
	if errors.Is(err, photos.ErrNoCover) {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		if sem := h.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
			if !sem.AcquireDefault(ctx) {
				slog.Warn("opensubsonic: IO semaphore timed out (cover art)", "path", relPath)
				c.Header("Retry-After", "5")
				c.AbortWithStatus(http.StatusServiceUnavailable)
				return
			}
			defer sem.Release()
		}
		generated, genErr := photos.GenerateCover(photos.GenerateCoverParams{
			Ctx:         ctx,
			FS:          fsys,
			RelPath:     relPath,
			CoverSource: prepared.CoverSource,
			CoverKey:    prepared.CoverKey,
			Width:       prepared.Width,
			Height:      prepared.Height,
			CachedPath:  prepared.CachedPath,
		})
		if errors.Is(genErr, photos.ErrNoCover) || errors.Is(genErr, photos.ErrUnsupportedSource) || errors.Is(genErr, photos.ErrImageTooLarge) {
			h.writeError(c, errCodeNotFound, "The requested data was not found")
			return
		}
		if genErr != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		cachedModTime = generated.CachedModTime
	}

	serveCachedJPEG(c, prepared.CachedPath, cachedModTime)
}

func (h *handler) resolveCoverTrack(ctx context.Context, access accessutil.Access, username, rawID string) (serial, relPath string, found bool, err error) {
	if id, ok := parseCoverTrackID(rawID); ok {
		tr, ok, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
		return tr.Serial, tr.RelPath, ok, err
	}
	if id, ok := parseTrackID(rawID); ok {
		tr, ok, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
		return tr.Serial, tr.RelPath, ok, err
	}
	if albumKey, ok := parseAlbumID(rawID); ok {
		album, _, ok, err := music.GetAlbumByKey(ctx, h.deps.Database.Db, access, albumKey)
		if !ok || err != nil {
			return "", "", false, err
		}
		return album.CoverSerial, album.CoverPath, album.CoverPath != "", nil
	}
	if targetArtist, ok := parseArtistID(rawID); ok {
		artists, err := music.ListCatalogArtists(ctx, h.deps.Database.Db, access)
		if err != nil {
			return "", "", false, err
		}
		for _, a := range artists {
			if artistID(a.Name) == targetArtist {
				return a.CoverSerial, a.CoverPath, a.CoverPath != "", nil
			}
		}
		return "", "", false, nil
	}
	if name, ok := parsePlaylistID(rawID); ok {
		pl, err := music.GetPlaylist(music.GetPlaylistParams{
			Ctx:      ctx,
			DB:       h.deps.Database.Db,
			Registry: h.deps.VFSRegistry,
			Access:   access,
			Username: username,
			Name:     name,
		})
		if errors.Is(err, music.ErrPlaylistNotFound) || errors.Is(err, music.ErrInvalidPlaylistName) {
			return "", "", false, nil
		}
		if err != nil {
			return "", "", false, err
		}
		for _, tr := range pl.Tracks {
			if !tr.Missing && tr.HasCover {
				return tr.Serial, tr.RelPath, true, nil
			}
		}
		return "", "", false, nil
	}
	return "", "", false, nil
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
