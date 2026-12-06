// cspell:words thumbversionutil

package v0_thumbnails

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/thumbnailutil"
	"github.com/autobutler-org/quark/pkg/util/thumbversionutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// getArchiveThumbnail serves the thumbnail of an image inside an archive. An
// entry is only a stream, so RAW and video entries get none: a RAW's preview
// is found by reading at offsets, and a video's keyframe decoder opens a host
// path. Neither does an entry that will
// not decode or is too large to hold in memory. Each of those is a 404, which
// the client shows as the file icon.
func getArchiveThumbnail(
	c *gin.Context,
	deps deputil.Dependencies,
	archive fileutil.FindArchiveResult,
	ext, filePath, serial string,
	isVideo bool,
) *serverutil.Response {
	if isVideo || photoutil.IsRawFile(archive.EntryPath) {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for archive entry: %s", filePath))
	}

	size := thumbnailutil.ParseSize(c.Query("size"))
	prepared, err := thumbnailutil.Prepare(thumbnailutil.PrepareParams{
		Queries:    deps.Database().Queries,
		Serial:     serial,
		RelPath:    strings.TrimPrefix(filePath, "/"),
		FilePath:   filePath,
		Size:       size,
		SrcModTime: archive.ModTime,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		if sem := deps.IOSemaphore().For(iosemutil.Decode); sem != nil {
			if !sem.AcquireDefault(c.Request.Context()) {
				slog.Warn("thumbnail: IO semaphore timed out (archive entry)",
					"path", filePath,
					"available", sem.Available(),
					"cap", sem.Cap(),
				)
				c.Header("Retry-After", "5")
				c.JSON(http.StatusServiceUnavailable, gin.H{"error": "server busy, please retry"})
				return nil
			}
			defer sem.Release()
		}

		entry, err := fileutil.OpenArchiveEntry(fileutil.OpenArchiveEntryParams{
			Ctx:         c.Request.Context(),
			Registry:    deps.VFSRegistry(),
			ArchivePath: archive.ArchivePath,
			EntryPath:   archive.EntryPath,
			Serial:      serial,
		})
		var notFound *fileutil.NotFoundError
		if errors.As(err, &notFound) {
			return serverutil.NotFound(err)
		}
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		defer entry.Reader.Close()

		// The declared size turns away an honest oversized entry; BufferSource
		// refuses one whose header lied.
		if entry.Size > thumbnailutil.MaxBufferedSourceBytes {
			return serverutil.NotFound(fmt.Errorf("archive entry too large for a thumbnail: %s", filePath))
		}
		source, bufErr := thumbnailutil.BufferSource(entry.Reader)
		if errors.Is(bufErr, thumbnailutil.ErrUnsupportedSource) {
			return serverutil.NotFound(bufErr)
		}
		if bufErr != nil {
			return serverutil.InternalServerError(bufErr)
		}
		generated, genErr := thumbnailutil.GenerateFromReader(thumbnailutil.GenerateFromReaderParams{
			Reader:           source,
			Ext:              ext,
			Width:            prepared.Width,
			Height:           prepared.Height,
			RotationQuarters: prepared.RotationQuarters,
			CachedPath:       prepared.CachedPath,
		})
		if errors.Is(genErr, thumbnailutil.ErrUnsupportedSource) {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil {
			return serverutil.InternalServerError(genErr)
		}
		cachedModTime = generated.CachedModTime
	}

	// An archive entry has no version a client could name.
	return serveCachedThumbnail(c, prepared.CachedPath, cachedModTime, thumbnailutil.ContentType(ext, size), "")
}

// getCoverThumbnail serves a track's cover art at the requested size. The
// cache entry is shared by every track with the same picture; the caller has
// already checked the caller may read this track.
func getCoverThumbnail(c *gin.Context, deps deputil.Dependencies, fsys vfs.VFS, serial, relPath string) *serverutil.Response {
	prepared, err := thumbnailutil.PrepareCover(thumbnailutil.PrepareCoverParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		Serial:  serial,
		RelPath: relPath,
		Size:    thumbnailutil.ParseSize(c.Query("size")),
	})
	if errors.Is(err, thumbnailutil.ErrNoCover) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		if sem := deps.IOSemaphore().For(iosemutil.Decode); sem != nil {
			if !sem.AcquireDefault(c.Request.Context()) {
				slog.Warn("thumbnail: IO semaphore timed out (cover art)",
					"path", relPath,
					"available", sem.Available(),
					"cap", sem.Cap(),
				)
				c.Header("Retry-After", "5")
				c.JSON(http.StatusServiceUnavailable, gin.H{"error": "server busy, please retry"})
				return nil
			}
			defer sem.Release()
		}

		generated, genErr := thumbnailutil.GenerateCover(thumbnailutil.GenerateCoverParams{
			Ctx:         c.Request.Context(),
			FS:          fsys,
			RelPath:     relPath,
			CoverSource: prepared.CoverSource,
			CoverKey:    prepared.CoverKey,
			Width:       prepared.Width,
			Height:      prepared.Height,
			CachedPath:  prepared.CachedPath,
		})
		if errors.Is(genErr, thumbnailutil.ErrNoCover) || errors.Is(genErr, thumbnailutil.ErrUnsupportedSource) ||
			errors.Is(genErr, photoutil.ErrImageTooLarge) {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil {
			return serverutil.InternalServerError(genErr)
		}
		cachedModTime = generated.CachedModTime
	}

	// Cover art is shared between tracks and has no version a client could name.
	return serveCachedThumbnail(c, prepared.CachedPath, cachedModTime, "image/jpeg", "")
}

// clientThumbnailFallthrough is returned by getClientThumbnail when the file
// has no fresh client thumbnail and the caller should generate one.
var clientThumbnailFallthrough = &serverutil.Response{}

// getClientThumbnail serves a size tier resized from the thumbnail a client
// uploaded for the file, modified at srcModTime, or falls through when there
// is none. version is the thumbnail's current version, as for
// serveCachedThumbnail.
func getClientThumbnail(c *gin.Context, deps deputil.Dependencies, relPath, filePath, serial string, srcModTime time.Time, version string) *serverutil.Response {
	result, err := thumbnailutil.FromClientThumbnail(thumbnailutil.FromClientThumbnailParams{
		Queries:       deps.Database().Queries,
		Serial:        serial,
		RelPath:       relPath,
		FilePath:      filePath,
		SourceModTime: srcModTime,
		Size:          thumbnailutil.ParseSize(c.Query("size")),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return clientThumbnailFallthrough
	}
	return serveCachedThumbnail(c, result.CachedPath, result.CachedModTime, "image/jpeg", version)
}

// clientRenderNotFound is the 404 for a video or HEIC the device could not
// render a thumbnail for, marked so a client knows to render one and PUT it.
func clientRenderNotFound(filePath string, modTime time.Time, cause error) *serverutil.Response {
	return serverutil.NewResponse().
		WithStatusCode(http.StatusNotFound).
		WithData(clientRenderResponse{
			Error:        fmt.Sprintf("no thumbnail for %s: %v", filePath, cause),
			ClientRender: true,
			ModTime:      modTime.UTC(),
			Reason:       thumbnailutil.ClientRenderReason(cause),
		})
}

// serveCachedThumbnail writes the caching headers for a cache entry and either
// answers a matching If-None-Match with 304 or sends the cached bytes.
// version is the thumbnail's current version, empty when it has none: a
// request whose v names it gets an immutable response, since a rotation or a
// new file changes the version and so the URL (#4217). Every other request
// gets no-cache, revalidating by an ETag that covers the rotation, because the
// cache key includes it.
func serveCachedThumbnail(c *gin.Context, cachedPath string, cachedModTime time.Time, contentType, version string) *serverutil.Response {
	etag := thumbnailutil.ETagFromModTime(cachedModTime)
	c.Header("ETag", etag)
	c.Header("Cache-Control", thumbversionutil.CacheControl(c.Query("v"), version))
	c.Header("Content-Type", contentType)

	if match := c.GetHeader("If-None-Match"); match == etag {
		c.Status(http.StatusNotModified)
		return nil
	}

	f, err := thumbnailutil.OpenCached(cachedPath)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer f.Close()

	// ServeContent streams the entry and fills in Content-Length and range
	// handling. The Content-Type set above stands: an empty name leaves
	// ServeContent nothing to sniff from.
	http.ServeContent(c.Writer, c.Request, "", cachedModTime, f)
	return nil
}

// currentVersion is the version of the thumbnail of the photo at relPath,
// modified at srcModTime, for a request whose v names one, and empty for a
// request without v, which never needs it.
func currentVersion(c *gin.Context, deps deputil.Dependencies, serial, relPath string, srcModTime time.Time) (string, error) {
	if c.Query("v") == "" {
		return "", nil
	}
	rotation, err := thumbversionutil.Rotation(thumbversionutil.RotationParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		Serial:  serial,
		RelPath: relPath,
	})
	if err != nil {
		return "", err
	}
	return thumbversionutil.Version(srcModTime, rotation.Quarters), nil
}

// checkTrashThumbnailAccess authorizes a thumbnail under .trash/<trashName>
// the same way the trash endpoints do: via CanSeeTrash on the trashed item's
// sidecar, since a non-admin who trashed from their own or a shared folder has
// no per-file path_access row on .trash/<trashName>.
func checkTrashThumbnailAccess(
	c *gin.Context,
	deps deputil.Dependencies,
	access accessutil.Access,
	serial, relPath, filePath string,
) *serverutil.Response {
	clean := filepath.ToSlash(filepath.Clean(relPath))
	after, ok := strings.CutPrefix(clean, storageutil.TrashPathPrefix+"/")
	if !ok || after == "" {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	trashName, _, _ := strings.Cut(after, "/")
	recorded, err := trashutil.ReadEntry(trashutil.ReadEntryParams{
		Device: trashutil.Device{
			Ctx:      c.Request.Context(),
			Registry: deps.VFSRegistry(),
			Serial:   serial,
		},
		TrashName: trashName,
	})
	if errors.Is(err, storageutil.ErrDeviceNotFound) ||
		errors.Is(err, storageutil.ErrTrashItemNotFound) ||
		errors.Is(err, storageutil.ErrInvalidTrashName) ||
		errors.Is(err, trashutil.ErrNoTrash) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !access.CanSeeTrash(serial, trashName, recorded.Entry.OriginalPath, recorded.Entry.TrashedBy) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	return nil
}
