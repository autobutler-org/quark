package v0_thumbnails

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"path/filepath"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/thumbnailutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	"github.com/gin-gonic/gin"
)

// errModelNeedsClient is why a 3D model has no thumbnail until a client
// uploads one.
var errModelNeedsClient = errors.New("the device does not draw 3D models")

// getThumbnail godoc
// @Summary Get thumbnail for an image
// @Description Returns a thumbnail for the specified photo, video, 3D model (STL, OBJ, PLY) or music track. A 3D model's thumbnail is only ever one a client uploaded; without one the 404 carries "clientRender": true. A track's thumbnail is its cover art, embedded or from its folder as the music library recorded it, and a track with none is a 404. A photo or video's is resized from the thumbnail a client uploaded for it when there is a fresh one, generated from the file otherwise. When the device cannot render a video or HEIC itself, the 404 body carries "clientRender": true, telling a client that may write the file to render a thumbnail (JPEG, long edge 400) and PUT it to this path. For a video, its "reason" says why the device could not: "unsupported" for a codec it has no decoder for, "unreadable" for a file that does not parse as a video.
// @Tags thumbnails
// @Produce png,jpeg
// @Param filePath path string true "Path to the image file"
// @Param serial query string false "Device serial number (for device-specific files)"
// @Param size query string false "Thumbnail size tier: sm (96px), md (240px), lg (400px), cropped square; or preview, the whole photo uncropped with its long edge at most 2048px, always a JPEG, for a viewer to show before the original. A preview has the file's EXIF orientation applied but not the user's rotation, which a viewer applies to it as it does to the original. A preview is never made from a client's thumbnail, so one the device cannot render is a plain 404. Defaults to lg." Enums(sm, md, lg, preview)
// @Param v query string false "The photo's version from the photo listing: its mtime and rotationQuarters joined by a dot, as in 1700000000.1. When it is current the response is cacheable as immutable; otherwise it must be revalidated by ETag"
// @Success 200 {file} file
// @Failure 304 "Not Modified"
// @Failure 404 {object} clientRenderResponse "Not Found. clientRender is true when a client should render the thumbnail and PUT it"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /thumbnails/{filePath} [get]
func getThumbnail(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	filePath := c.Param("filePath")
	serial := c.Query("serial")
	ext := strings.ToLower(filepath.Ext(filePath))
	fileType := storageutil.DetermineFileTypeFromPath("file" + ext)
	// A track's thumbnail is its cover art (#2982).
	isAudio := musicutil.IsAudioPath(filePath)
	// A 3D model's thumbnail is one a client rendered (#3227).
	isModel := thumbnailutil.IsModel(filePath)
	if fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo && !isAudio && !isModel {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for file type %q: %s", fileType, filePath))
	}
	isVideo := fileType == storageutil.FileTypeVideo

	// relPath strips the leading '/' that the wildcard param includes.
	relPath := strings.TrimPrefix(filePath, "/")

	// Checked before every branch, the archive one included, and before
	// the cache, so a thumbnail generated for someone who can read the
	// source is never served to someone who cannot (#1904). An entry
	// inside an archive is readable when the archive is.
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if storageutil.IsTrashPath(relPath) {
		if resp := checkTrashThumbnailAccess(c, deps, access, serial, relPath, filePath); resp != nil {
			return resp
		}
	} else if !access.Check(serial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	// The caller's own private photo is not there for them while their
	// private collection is locked (#3499), and reads the same as a missing
	// one. Another account's marks change nothing here.
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !view.Servable(serial, relPath) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}

	// The file browser inside an archive asks for /thumbnails/<archive>/<entry>.
	archive, err := fileutil.FindArchive(fileutil.FindArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: deps.VFSRegistry(),
		FilePath: relPath,
		Serial:   serial,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// A track inside an archive is not in the music library, so it has no cover.
	if archive.Found && isAudio {
		return serverutil.NotFound(fmt.Errorf("no cover for archive entry: %s", filePath))
	}
	// Nothing can PUT a thumbnail for an entry inside an archive.
	if archive.Found && isModel {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for archive entry: %s", filePath))
	}
	if archive.Found {
		return getArchiveThumbnail(c, deps, archive, ext, filePath, serial, isVideo)
	}

	// Every file, on any device and in its trash, is read through the
	// namespace of the device it is on (#2645).
	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), serial)
	if err != nil {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	srcInfo, err := fsys.Stat(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) || (err == nil && srcInfo.IsDir) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	if isAudio {
		return getCoverThumbnail(c, deps, fsys, serial, relPath)
	}

	// The version a client can name in v, looked up only for a request that
	// names one (#4217).
	version, err := currentVersion(c, deps, serial, relPath, srcInfo.ModTime)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// A private photo's thumbnail is never marked immutable: without a
	// version every response is no-cache, so a cache asks again, and the lock
	// above answers it, each time it is shown.
	if view.Private(serial, relPath) {
		version = ""
	}

	size := thumbnailutil.ParseSize(c.Query("size"))
	// A preview is a screen-sized rendition of the photo (#4220), and a
	// client's thumbnail is a 400px one, so the preview is only ever made
	// from the file.
	isPreview := size == thumbnailutil.SizePreview

	// A thumbnail a client rendered comes first (#2379); generating one here
	// is the fallback.
	if !isPreview {
		if resp := getClientThumbnail(c, deps, relPath, filePath, serial, srcInfo.ModTime, version); resp != clientThumbnailFallthrough {
			return resp
		}
	}
	// The device draws no 3D model: only a client can make its thumbnail.
	if isModel {
		return clientRenderNotFound(filePath, srcInfo.ModTime, errModelNeedsClient)
	}

	prepared, err := thumbnailutil.Prepare(thumbnailutil.PrepareParams{
		Queries:    deps.Database().Queries,
		Serial:     serial,
		RelPath:    relPath,
		FilePath:   filePath,
		Size:       size,
		SrcModTime: srcInfo.ModTime,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		// Hold the semaphore for this kind of work: a backup or a burst of
		// video thumbnails cannot take the slots photo thumbnails need.
		class := thumbnailutil.SemaphoreClass(relPath, isVideo)
		if sem := deps.IOSemaphore().For(class); sem != nil {
			if !sem.AcquireDefault(c.Request.Context()) {
				slog.Warn("thumbnail: IO semaphore timed out",
					"path", filePath,
					"class", class,
					"available", sem.Available(),
					"cap", sem.Cap(),
				)
				c.Header("Retry-After", "5")
				c.JSON(http.StatusServiceUnavailable, gin.H{"error": "server busy, please retry"})
				return nil
			}
			defer sem.Release()
		}

		generated, genErr := thumbnailutil.Generate(thumbnailutil.GenerateParams{
			Queries:          deps.Database().Queries,
			FS:               fsys,
			Serial:           serial,
			RelPath:          relPath,
			Ext:              ext,
			IsVideo:          isVideo,
			Width:            prepared.Width,
			Height:           prepared.Height,
			RotationQuarters: prepared.RotationQuarters,
			CachedPath:       prepared.CachedPath,
		})
		// A video or HEIC the device could not render is one a client can:
		// say so, so it renders one and PUTs it (#2379). Its thumbnail would
		// not make a preview, so a preview is a plain 404 the viewer answers
		// by showing the original.
		if genErr != nil && thumbnailutil.NeedsClientRender(relPath) && isPreview {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil && thumbnailutil.NeedsClientRender(relPath) {
			return clientRenderNotFound(filePath, srcInfo.ModTime, genErr)
		}
		// A namespace with no host path has nothing to hand a RAW converter
		// or the keyframe decoder, so its RAW and video files have no thumbnail.
		if errors.Is(genErr, photoutil.ErrImageTooLarge) || errors.Is(genErr, vfs.ErrNotFound) {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil {
			return serverutil.InternalServerError(genErr)
		}
		cachedModTime = generated.CachedModTime
	}

	thumbContentType := thumbnailutil.ContentType(ext, size)
	if isVideo {
		thumbContentType = "image/jpeg"
	}
	return serveCachedThumbnail(c, prepared.CachedPath, cachedModTime, thumbContentType, version)
}

var getThumbnailRoute = serverutil.ApiRoute("GET", "/thumbnails/*filePath", getThumbnail)
