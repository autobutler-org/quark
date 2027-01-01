// Package thumbnails serves HTTP endpoints for fetching and uploading file thumbnails, and the screen-sized
// previews clients render for video, and for a HEIC it cannot decode (#4470).
package thumbnails

import (
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log/slog"
	"net/http"
	"path/filepath"
	"strings"
	"time"
)

// errModelNeedsClient is why a 3D model has no thumbnail until a client
// uploads one.
var errModelNeedsClient = errors.New("the device does not draw 3D models")

// errPeaksNeedClient is why an audio file has no waveform until a client
// measures one and uploads it (#4929).
var errPeaksNeedClient = errors.New("the device does not decode audio")

// errPDFNeedsClient is why a PDF without a sidecar cover has none until a
// client renders its first page and uploads it (#4888).
var errPDFNeedsClient = errors.New("the device does not render PDFs")

// thumbnailApps returns which app grants authorize a thumbnail for filePath.
// Photos and videos belong to Files and Photos (as does cover art for the
// track a display session is playing), a video also to Videos, a track's cover
// to Files and Music (#5325), and a book's cover to Files and Books; 3D models
// and unknown extensions require Files (#4115).
func thumbnailApps(filePath string, nowPlaying bool) []string {
	ext := strings.ToLower(filepath.Ext(filePath))
	fileType := storageutil.DetermineFileTypeFromPath("file" + ext)
	if fileType == storageutil.FileTypeImage {
		return []string{authutil.AppFiles, authutil.AppPhotos}
	}
	if fileType == storageutil.FileTypeVideo {
		return []string{authutil.AppFiles, authutil.AppPhotos, authutil.AppVideos}
	}
	if photos.IsBook(filePath) || fileType == storageutil.FileTypeGeneric {
		return []string{authutil.AppFiles, authutil.AppBooks}
	}
	if music.IsAudioPath(filePath) {
		if nowPlaying {
			return []string{authutil.AppFiles, authutil.AppMusic, authutil.AppPhotos}
		}
		return []string{authutil.AppFiles, authutil.AppMusic}
	}
	return []string{authutil.AppFiles}
}

func (r *router) getThumbnail(c *gin.Context) *serverutil.Response {
	filePath := c.Param("filePath")
	serial := c.Query("serial")
	nowPlaying := r.deps.NowPlaying.Playing(apiutil.OptionalCallerID(c), serial, filePath)
	// A frame shows photos and the covers of tracks its account can read
	// (#5463).
	if resp := apiutil.RefuseForDisplay(c, filePath); resp != nil {
		return resp
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, thumbnailApps(filePath, nowPlaying)...); resp != nil {
		return resp
	}
	ext := strings.ToLower(filepath.Ext(filePath))
	fileType := storageutil.DetermineFileTypeFromPath("file" + ext)
	// A track's thumbnail is its cover art (#2982).
	isAudio := music.IsAudioPath(filePath)
	// A 3D model's thumbnail is one a client rendered (#3227).
	isModel := photos.IsModel(filePath)
	// A book's thumbnail is its cover (#4888).
	isBook := photos.IsBook(filePath)
	// A folder audiobook has no file extension (or a dot in its title, such as
	// "Dr. Jekyll"); verify against book_library after access checks below.
	maybeBookFolder := !isAudio && !isModel && !isBook &&
		fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo
	if fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo && !isAudio && !isModel && !isBook && !maybeBookFolder {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for file type %q: %s", fileType, filePath))
	}
	isVideo := fileType == storageutil.FileTypeVideo
	// Only audio has a waveform (#4929).
	isPeaks := photos.ParseSize(c.Query("size")) == photos.SizePeaks
	if isPeaks && !isAudio {
		return serverutil.NotFound(fmt.Errorf("no waveform for %s", filePath))
	}

	// relPath strips the leading '/' that the wildcard param includes.
	relPath := strings.TrimPrefix(filePath, "/")

	// Checked before every branch, the archive one included, and before
	// the cache, so a thumbnail generated for someone who can read the
	// source is never served to someone who cannot (#1904). An entry
	// inside an archive is readable when the archive is.
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	if storageutil.IsTrashPath(relPath) {
		if resp := r.checkTrashThumbnailAccess(c, access, serial, relPath, filePath); resp != nil {
			return resp
		}
	} else if !access.Check(serial, relPath, accessutil.Read).Readable {
		if (fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo) ||
			!access.CanReadSharedAlbumPhoto(serial, relPath) {
			return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
		}
	}
	// The caller's own private photo is not there for them while their
	// private collection is locked (#3499), and reads the same as a missing
	// one. Another account's marks change nothing here.
	if !view.Servable(serial, relPath) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}

	// The file browser inside an archive asks for /thumbnails/<archive>/<entry>.
	archive, err := files.FindArchive(files.FindArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: relPath,
		Serial:   serial,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if archive.Found {
		// Browsing entries inside an archive is a Files feature, not Photos (#4115).
		if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
			return resp
		}
	}
	// A track or a book inside an archive is in no library, so it has no cover.
	if archive.Found && (isAudio || isBook || maybeBookFolder) {
		return serverutil.NotFound(fmt.Errorf("no cover for archive entry: %s", filePath))
	}
	// Nothing can PUT a thumbnail for an entry inside an archive.
	if archive.Found && isModel {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for archive entry: %s", filePath))
	}
	if archive.Found {
		return r.getArchiveThumbnail(c, archive, ext, filePath, serial, isVideo)
	}

	// Every file, on any device and in its trash, is read through the
	// namespace of the device it is on (#2645).
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	srcInfo, err := fsys.Stat(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if srcInfo.IsDir {
		if maybeBookFolder && r.deps.Database != nil {
			return r.getBookCoverThumbnail(c, fsys, serial, relPath, filePath, srcInfo)
		}
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	if maybeBookFolder {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for file type %q: %s", fileType, filePath))
	}

	if isBook {
		return r.getBookCoverThumbnail(c, fsys, serial, relPath, filePath, srcInfo)
	}
	if isPeaks {
		return getClientPeaks(c, filePath, relPath, serial, srcInfo)
	}
	if isAudio {
		return r.getCoverThumbnail(c, fsys, serial, relPath)
	}

	// A Live Photo shows the frame of its motion the caller sees as its key
	// photo, in every tier (#4159).
	var keyFrame photos.KeyFrame
	if !isVideo && !isModel {
		var found bool
		// One indexed row: a caller that has gone away is answered by the
		// IO semaphore below, as before, not by a 500 from this read.
		keyFrame, found, err = photos.GetKeyFrame(photos.GetKeyFrameParams{
			Ctx:     context.WithoutCancel(c.Request.Context()),
			Queries: r.queries(),
			UserID:  access.Principal().UserID,
			Serial:  serial,
			RelPath: relPath,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		if !found || !keyFrame.HasImage {
			keyFrame = photos.KeyFrame{}
		}
	}

	var rawVersion string
	if !isVideo && !isModel && photos.IsRawFile(relPath) {
		rawRecipe, rawErr := photos.SavedRawDevelop(c.Request.Context(), fsys, relPath)
		if rawErr != nil {
			return serverutil.InternalServerError(rawErr)
		}
		if rawRecipe != nil {
			rawVersion = rawRecipe.Version()
		}
	}

	// The version a client can name in v, looked up only for a request that
	// names one (#4217).
	version, err := r.currentVersion(c, serial, relPath, srcInfo.ModTime, keyFrame.Version, rawVersion)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// A private photo's thumbnail is never marked immutable: without a
	// version every response is no-cache, so a cache asks again, and the lock
	// above answers it, each time it is shown.
	if view.Private(serial, relPath) {
		version = ""
	}

	size := photos.ParseSize(c.Query("size"))
	// A preview is a screen-sized rendition of the photo (#4220), and a
	// client's thumbnail is a 400px one, so the preview is never made from
	// it. A video's is the rendition a client uploaded (#4470), and so is that
	// of a HEIC the device cannot decode.
	isPreview := size == photos.SizePreview
	takesClientPreview := isPreview && photos.TakesClientPreview(relPath)

	if keyFrame.Version != "" {
		tier, err := photos.FromKeyFrame(photos.FromKeyFrameParams{
			Ctx:             c.Request.Context(),
			Queries:         r.queries(),
			Serial:          serial,
			RelPath:         relPath,
			FilePath:        filePath,
			KeyFrameID:      keyFrame.ID,
			KeyFrameVersion: keyFrame.Version,
			Size:            size,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		return serveCachedThumbnail(c, tier.CachedPath, tier.CachedModTime, "image/jpeg", version)
	}

	clientPicture := func() *serverutil.Response {
		switch {
		case takesClientPreview:
			return getClientPreview(c, relPath, serial, srcInfo, version)
		case !isPreview:
			return r.getClientThumbnail(c, relPath, filePath, serial, srcInfo, version)
		}
		return clientThumbnailFallthrough
	}
	// A picture a client rendered comes first (#2379, #4470); generating one
	// here is the fallback. A HEIC or a camera RAW carrying a saved
	// development recipe (#4202, #6028) renders on the server first instead.
	isHEIC := photos.IsHEICFile(relPath)
	serverRendersFirst := isHEIC || rawVersion != ""
	if !serverRendersFirst {
		if resp := clientPicture(); resp != clientThumbnailFallthrough {
			return resp
		}
	}
	// The device draws no 3D model: only a client can make its thumbnail.
	if isModel {
		return clientRenderNotFound(filePath, srcInfo.ModTime, errModelNeedsClient)
	}

	prepared, err := photos.Prepare(photos.PrepareParams{
		Ctx:               c.Request.Context(),
		Queries:           r.queries(),
		FS:                fsys,
		Serial:            serial,
		RelPath:           relPath,
		FilePath:          filePath,
		Size:              size,
		RawDevelopVersion: rawVersion,
		SrcModTime:        srcInfo.ModTime,
		SrcSize:           srcInfo.Size,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		// Hold the semaphore for this kind of work: a backup or a burst of
		// video thumbnails cannot take the slots photo thumbnails need.
		class := photos.SemaphoreClass(relPath, isVideo)
		if sem := r.deps.IOSemaphore.For(class); sem != nil {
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

		generated, genErr := photos.Generate(photos.GenerateParams{
			Ctx:              c.Request.Context(),
			Queries:          r.queries(),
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
		if genErr != nil && serverRendersFirst {
			if resp := clientPicture(); resp != clientThumbnailFallthrough {
				return resp
			}
		}
		// A video or HEIC the device could not render is one a client can:
		// say so, so it renders one and PUTs it (#2379), the preview as well
		// as the thumbnail (#4470). Anything else's preview is a plain 404
		// the viewer answers by showing the original.
		if genErr != nil && photos.NeedsClientRender(relPath) && isPreview && !takesClientPreview {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil && photos.NeedsClientRender(relPath) {
			return clientRenderNotFound(filePath, srcInfo.ModTime, genErr)
		}
		// A JPEG XL over the decode cap cannot be rendered on the device
		// (#4653): for a grid thumbnail, mark the 404 clientRender so a client
		// whose platform decodes JPEG XL can render and upload one and any
		// other client shows "No preview on this device". A preview stays a
		// plain 404 so the viewer falls back to the file itself.
		if errors.Is(genErr, photos.ErrImageTooLarge) && ext == ".jxl" && !isPreview {
			return clientRenderNotFound(filePath, srcInfo.ModTime, genErr)
		}
		// A namespace with no host path has nothing to hand a RAW converter
		// or the keyframe decoder, so its RAW and video files have no thumbnail.
		if errors.Is(genErr, photos.ErrImageTooLarge) || errors.Is(genErr, vfs.ErrNotFound) {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil {
			return serverutil.InternalServerError(genErr)
		}
		cachedModTime = generated.CachedModTime
	}

	thumbContentType := photos.ContentType(ext, size)
	if isVideo {
		thumbContentType = "image/jpeg"
	}
	return serveCachedThumbnail(c, prepared.CachedPath, cachedModTime, thumbContentType, version)
}

func (r *router) queries() db.Querier {
	if r.deps.Database == nil {
		return nil
	}
	return r.deps.Database.Queries
}

// getArchiveThumbnail serves the thumbnail of an image inside an archive. An
// entry is only a stream, so RAW and video entries get none: a RAW's preview
// is found by reading at offsets, and a video's keyframe decoder opens a host
// path. Neither does an entry that will
// not decode or is too large to hold in memory. Each of those is a 404, which
// the client shows as the file icon.
func (r *router) getArchiveThumbnail(
	c *gin.Context,
	archive files.FindArchiveResult,
	ext, filePath, serial string,
	isVideo bool,
) *serverutil.Response {
	if isVideo || photos.IsRawFile(archive.EntryPath) {
		return serverutil.NotFound(fmt.Errorf("no thumbnail for archive entry: %s", filePath))
	}

	size := photos.ParseSize(c.Query("size"))
	prepared, err := photos.Prepare(photos.PrepareParams{
		Queries:    r.queries(),
		Serial:     serial,
		RelPath:    strings.TrimPrefix(filePath, "/"),
		FilePath:   filePath,
		Size:       size,
		SrcModTime: archive.ModTime,
		SrcSize:    archive.Size,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		if sem := r.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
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

		entry, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
			Ctx:         c.Request.Context(),
			Registry:    r.deps.VFSRegistry,
			ArchivePath: archive.ArchivePath,
			EntryPath:   archive.EntryPath,
			Serial:      serial,
		})
		var notFound *files.NotFoundError
		if errors.As(err, &notFound) {
			return serverutil.NotFound(err)
		}
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		defer entry.Reader.Close()

		// The declared size turns away an honest oversized entry; BufferSource
		// refuses one whose header lied.
		if entry.Size > photos.MaxBufferedSourceBytes {
			return serverutil.NotFound(fmt.Errorf("archive entry too large for a thumbnail: %s", filePath))
		}
		source, bufErr := photos.BufferSource(entry.Reader)
		if errors.Is(bufErr, photos.ErrUnsupportedSource) {
			return serverutil.NotFound(bufErr)
		}
		if bufErr != nil {
			return serverutil.InternalServerError(bufErr)
		}
		generated, genErr := photos.GenerateFromReader(photos.GenerateFromReaderParams{
			Reader:           source,
			Ext:              ext,
			Width:            prepared.Width,
			Height:           prepared.Height,
			RotationQuarters: prepared.RotationQuarters,
			CachedPath:       prepared.CachedPath,
		})
		if errors.Is(genErr, photos.ErrUnsupportedSource) {
			return serverutil.NotFound(genErr)
		}
		if genErr != nil {
			return serverutil.InternalServerError(genErr)
		}
		cachedModTime = generated.CachedModTime
	}

	// An archive entry has no version a client could name.
	return serveCachedThumbnail(c, prepared.CachedPath, cachedModTime, photos.ContentType(ext, size), "")
}

// getCoverThumbnail serves a track's cover art at the requested size. The
// cache entry is shared by every track with the same picture; the caller has
// already checked the caller may read this track.
func (r *router) getCoverThumbnail(c *gin.Context, fsys vfs.VFS, serial, relPath string) *serverutil.Response {
	prepared, err := photos.PrepareCover(photos.PrepareCoverParams{
		Ctx:     c.Request.Context(),
		Queries: r.queries(),
		Serial:  serial,
		RelPath: relPath,
		Size:    photos.ParseSize(c.Query("size")),
	})
	if errors.Is(err, photos.ErrNoCover) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	cachedModTime := prepared.CachedModTime
	if !prepared.Hit {
		if sem := r.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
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

		generated, genErr := photos.GenerateCover(photos.GenerateCoverParams{
			Ctx:         c.Request.Context(),
			FS:          fsys,
			RelPath:     relPath,
			CoverSource: prepared.CoverSource,
			CoverKey:    prepared.CoverKey,
			Width:       prepared.Width,
			Height:      prepared.Height,
			CachedPath:  prepared.CachedPath,
		})
		if errors.Is(genErr, photos.ErrNoCover) || errors.Is(genErr, photos.ErrUnsupportedSource) ||
			errors.Is(genErr, photos.ErrImageTooLarge) {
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

// getBookCoverThumbnail serves a book's cover at the requested size (#4888):
// the image someone chose, or the library index found in the EPUB or beside it, decoded
// and re-encoded as a JPEG. A PDF with none has the first page a client
// rendered and uploaded, and until then a 404 marked clientRender. Any other
// book with no cover is a plain 404, and the client draws one. The caller
// has already checked the caller may read this book.
func (r *router) getBookCoverThumbnail(
	c *gin.Context,
	fsys vfs.VFS,
	serial, relPath, filePath string,
	src vfs.FileInfo,
) *serverutil.Response {
	size := photos.ParseSize(c.Query("size"))
	prepared, err := photos.PrepareBookCover(photos.PrepareBookCoverParams{
		Ctx:        c.Request.Context(),
		Queries:    r.queries(),
		FS:         fsys,
		Serial:     serial,
		RelPath:    relPath,
		SrcModTime: src.ModTime,
		SrcSize:    src.Size,
		Size:       size,
	})
	if err == nil && !prepared.Hit {
		if sem := r.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
			if !sem.AcquireDefault(c.Request.Context()) {
				slog.Warn("thumbnail: IO semaphore timed out (book cover)",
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
		var generated photos.GenerateResult
		generated, err = photos.GenerateBookCover(photos.GenerateBookCoverParams{
			Ctx:        c.Request.Context(),
			Queries:    r.queries(),
			FS:         fsys,
			Serial:     serial,
			RelPath:    relPath,
			Cover:      prepared.Cover,
			Width:      prepared.Width,
			Height:     prepared.Height,
			CachedPath: prepared.CachedPath,
		})
		prepared.CachedModTime = generated.CachedModTime
	}
	if err == nil {
		// Always a JPEG the device encoded, never the book's own bytes. Only
		// a cover someone chose has a version a client can name (#5229).
		return serveCachedThumbnail(c, prepared.CachedPath, prepared.CachedModTime, "image/jpeg", prepared.Cover.Version())
	}
	if !errors.Is(err, photos.ErrNoCover) && !errors.Is(err, photos.ErrUnsupportedSource) &&
		!errors.Is(err, photos.ErrImageTooLarge) {
		return serverutil.InternalServerError(err)
	}
	// A PDF has no preview tier: the viewer shows the PDF itself.
	if !photos.IsPDF(relPath) || size == photos.SizePreview {
		return serverutil.NotFound(err)
	}
	if resp := r.getClientThumbnail(c, relPath, filePath, serial, src, ""); resp != clientThumbnailFallthrough {
		return resp
	}
	return clientRenderNotFound(filePath, src.ModTime, errPDFNeedsClient)
}

// clientThumbnailFallthrough is returned by getClientThumbnail when the file
// has no fresh client thumbnail and the caller should generate one.
var clientThumbnailFallthrough = &serverutil.Response{}

// getClientThumbnail serves a size tier resized from the thumbnail a client
// uploaded for the version of the file src is, or falls through when there
// is none. version is the thumbnail's current version, as for
// serveCachedThumbnail.
func (r *router) getClientThumbnail(c *gin.Context, relPath, filePath, serial string, src vfs.FileInfo, version string) *serverutil.Response {
	result, err := photos.FromClientThumbnail(photos.FromClientThumbnailParams{
		Queries:       r.queries(),
		Serial:        serial,
		RelPath:       relPath,
		FilePath:      filePath,
		SourceModTime: src.ModTime,
		SourceSize:    src.Size,
		Size:          photos.ParseSize(c.Query("size")),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return clientThumbnailFallthrough
	}
	return serveCachedThumbnail(c, result.CachedPath, result.CachedModTime, "image/jpeg", version)
}

// getClientPreview serves the screen-sized rendition a client uploaded for a
// HEIC or a video, for the version of it src is, as its preview (#4470), or
// falls through when there is none. It is served as it was uploaded: a JPEG no
// larger than the preview tier, uncropped, with the file's orientation and
// not the user's rotation, as a generated preview is. version is as for
// serveCachedThumbnail.
func getClientPreview(c *gin.Context, relPath, serial string, src vfs.FileInfo, version string) *serverutil.Response {
	result, err := photos.FromClientPreview(photos.FromClientPreviewParams{
		Serial:        serial,
		RelPath:       relPath,
		SourceModTime: src.ModTime,
		SourceSize:    src.Size,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return clientThumbnailFallthrough
	}
	return serveCachedThumbnail(c, result.CachedPath, result.CachedModTime, "image/jpeg", version)
}

// getClientPeaks serves the waveform peaks a client measured for the audio
// file src is (#4929), as they were uploaded, or a 404 with clientRender
// when there are none for this version of it: the device decodes no audio
// (#2378), so only a client can measure them.
func getClientPeaks(c *gin.Context, filePath, relPath, serial string, src vfs.FileInfo) *serverutil.Response {
	result, err := photos.FromClientPeaks(photos.FromClientPreviewParams{
		Serial:        serial,
		RelPath:       relPath,
		SourceModTime: src.ModTime,
		SourceSize:    src.Size,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !result.Found {
		return clientRenderNotFound(filePath, src.ModTime, errPeaksNeedClient)
	}
	return serveCachedThumbnail(c, result.CachedPath, result.CachedModTime, "application/octet-stream", "")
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
			Reason:       photos.ClientRenderReason(cause),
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
	etag := photos.ETagFromModTime(cachedModTime)
	c.Header("ETag", etag)
	c.Header("Cache-Control", photos.CacheControl(c.Query("v"), version))
	c.Header("Content-Type", contentType)
	// Every entry is an image the device encoded or checked, or a
	// waveform's bytes; a browser is never to read it as anything else.
	c.Header("X-Content-Type-Options", "nosniff")

	if match := c.GetHeader("If-None-Match"); match == etag {
		c.Status(http.StatusNotModified)
		return nil
	}

	f, err := photos.OpenCached(cachedPath)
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
// modified at srcModTime and showing the key photo keyFrame or saved RAW
// recipe rawDevelop names, for a request whose v names one, and empty for a
// request without v, which never needs it.
func (r *router) currentVersion(c *gin.Context, serial, relPath string, srcModTime time.Time, keyFrame, rawDevelop string) (string, error) {
	if c.Query("v") == "" {
		return "", nil
	}
	rotation, err := photos.Rotation(photos.RotationParams{
		Ctx:     c.Request.Context(),
		Queries: r.queries(),
		Serial:  serial,
		RelPath: relPath,
	})
	if err != nil {
		return "", err
	}
	return photos.Version(srcModTime, rotation, keyFrame, rawDevelop), nil
}

// checkTrashThumbnailAccess authorizes a thumbnail under .trash/<trashName>
// the same way the trash endpoints do: via CanSeeTrash on the trashed item's
// sidecar, since a non-admin who trashed from their own or a shared folder has
// no per-file path_access row on .trash/<trashName>.
func (r *router) checkTrashThumbnailAccess(
	c *gin.Context,
	access accessutil.Access,
	serial, relPath, filePath string,
) *serverutil.Response {
	clean := filepath.ToSlash(filepath.Clean(relPath))
	after, ok := strings.CutPrefix(clean, storageutil.TrashPathPrefix+"/")
	if !ok || after == "" {
		return serverutil.NotFound(fmt.Errorf("thumbnail not found: %s", filePath))
	}
	trashName, _, _ := strings.Cut(after, "/")
	recorded, err := trash.ReadEntry(trash.ReadEntryParams{
		Device: trash.Device{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			Serial:   serial,
		},
		TrashName: trashName,
	})
	if errors.Is(err, storageutil.ErrDeviceNotFound) ||
		errors.Is(err, storageutil.ErrTrashItemNotFound) ||
		errors.Is(err, storageutil.ErrInvalidTrashName) ||
		errors.Is(err, trash.ErrNoTrash) {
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

var routeOps = map[string]serverutil.OperationSpec{
	"GET /thumbnails/{filePath}": {
		Summary:     "Get thumbnail for an image",
		Description: "Returns a thumbnail for the specified photo, video, 3D model (STL, OBJ, PLY), music track or book (PDF, EPUB, FB2, MOBI, AZW3, CBZ, CBR, CB7, CBT). A book's thumbnail is its cover: the image the books library found in the EPUB, FB2, or Kindle book, the first page of a comic archive, or a Calibre cover.jpg beside the book, always re-encoded as a JPEG; a PDF with neither has the first page a client rendered and uploaded, and without one the 404 carries \"clientRender\": true; any other book with no cover is a 404. A 3D model's thumbnail is only ever one a client uploaded; without one the 404 carries \"clientRender\": true. A track's thumbnail is its cover art, embedded or from its folder as the music library recorded it, and a track with none is a 404. An audio file's size=peaks is its waveform: the peaks a client measured and uploaded, served as application/octet-stream exactly as sent, and without them the 404 carries \"clientRender\": true, since the device decodes no audio. A photo frame's display session gets no track's cover but the one its account is playing (GET /music/now-playing). A Live Photo given a key photo the caller sees (PUT /photos/key-frame) shows that frame in every size, the preview included. Otherwise a photo or video's is resized from the thumbnail a client uploaded for it when there is a fresh one, generated from the file otherwise; a HEIC's is generated from the file, and resized from a client's only when the device cannot decode it. When the device cannot render a video or HEIC itself, the 404 body carries \"clientRender\": true, telling a client that may write the file to render a thumbnail (JPEG, long edge 400) and PUT it to this path. For a video, its \"reason\" says why the device could not: \"unsupported\" for a codec it has no decoder for, \"unreadable\" for a file that does not parse as a video.",
		Tags:        []string{"thumbnails"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "path", Required: true, Description: "Path to the image file"},
			{Name: "serial", In: "query", Description: "Device serial number (for device-specific files)"},
			{Name: "size", In: "query", Description: "Thumbnail size tier: sm (96px), md (240px), lg (400px), cropped square; or preview, the whole photo uncropped with its long edge at most 2048px, always a JPEG, for a viewer to show before the original. A preview has the file's EXIF orientation applied but not the user's rotation, which a viewer applies to it as it does to the original. A preview is never made from a client's 400px thumbnail: for a video, or a HEIC the device cannot decode, it is the screen-sized rendition a client uploaded (a video's is a poster frame), served whole, and without one the 404 carries \"clientRender\": true, telling a client to PUT one as a \"preview\" part. For an audio file, peaks is its waveform: up to 1024 bytes, one per equal stretch of the recording in order, each the loudest sample in it from 0 (silence) to 255 (full scale); without one the 404 carries \"clientRender\": true, telling a client to PUT one as a \"peaks\" part. Any other file has no peaks. Defaults to lg.", Enum: []string{"sm", "md", "lg", "preview", "peaks"}},
			{Name: "v", In: "query", Description: "The photo's version from the photo listing: its mtime and rotationQuarters joined by a dot, as in 1700000000.1, followed by .k and keyFrameVersion for a Live Photo showing a key photo, as in 1700000000.1.k9f2c. When it is current the response is cacheable as immutable; otherwise it must be revalidated by ETag"},
		},
		ResponseType: "image/png",
		Errors:       []int{304, 404, 500},
	},
	"PUT /thumbnails/{filePath}": {
		Summary:     "Upload a client-rendered thumbnail, preview or waveform for a file",
		Description: "Stores the thumbnail a client rendered for a photo, video, 3D model (STL, OBJ, PLY) or PDF (its first page), replacing any stored before: a JPEG or PNG with a long edge of 400 and rotation applied, in a part named \"thumbnail\". The sm, md and lg sizes are resized from it, and a photo's thumbnail feeds near-duplicate detection. For a HEIC or a video, a part named \"preview\" carries a screen-sized rendition (a video's poster frame): a JPEG, the whole picture uncropped, its long edge at most 2048 and never upscaled, the file's orientation applied and no user rotation; it is served as size=preview, for a HEIC only when the device cannot decode the file. For an audio file, a part named \"peaks\" carries its waveform as a client measured it: 1 to 1024 bytes, one per equal stretch of the recording in order, each the loudest sample in it from 0 (silence) to 255 (full scale); it is served as size=peaks. Any part may come alone, and an audio file takes only peaks. All of them live in the thumbnail cache, so a move, rename or cache clear drops them and a client renders them again on view. Needs write access on the file.",
		Tags:        []string{"thumbnails"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "path", Required: true, Description: "Path to the photo, video, 3D model, PDF or audio file"},
			{Name: "serial", In: "query", Description: "Device serial number (for device-specific files)"},
			{Name: "thumbnail", In: "formData", Type: "file", Description: "Thumbnail JPEG or PNG, long edge 400"},
			{Name: "preview", In: "formData", Type: "file", Description: "Preview JPEG of a HEIC or video, long edge at most 2048"},
			{Name: "peaks", In: "formData", Type: "file", Description: "Waveform peaks of an audio file, 1 to 1024 bytes"},
		},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{400, 403, 404, 500},
	},
}

func (r *router) putThumbnail(c *gin.Context) *serverutil.Response {
	filePath := c.Param("filePath")
	if resp := apiutil.RequireApp(c, r.deps.Database, thumbnailApps(filePath, false)...); resp != nil {
		return resp
	}
	serial := c.Query("serial")
	relPath := strings.TrimPrefix(filePath, "/")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Write, fmt.Errorf("file not found: %s", relPath)); resp != nil {
		return resp
	}
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return serverutil.BadRequest(err)
	}

	err = photos.StoreClientThumbnails(photos.StoreClientThumbnailsParams{
		Queries:  r.queries(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
		Reader:   reader,
	})
	switch {
	case errors.Is(err, photos.ErrSourceNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, photos.ErrNotMedia), errors.Is(err, photos.ErrNoThumbnail),
		errors.Is(err, photos.ErrInvalidThumbnail), errors.Is(err, photos.ErrNoClientPreview),
		errors.Is(err, photos.ErrNoClientPeaks):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// Deps holds the dependencies for the /api/v1/thumbnails router.
type Deps struct {
	Database    *db.DatabaseSqlc
	IOSemaphore *iosemutil.Semaphore
	// NowPlaying is what each account is playing; a display session may fetch
	// the cover of that one track.
	NowPlaying   *music.NowPlayingStore
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for /api/v1/thumbnails.
func NewRouter(deps Deps) serverutil.Router {
	if deps.IOSemaphore == nil {
		deps.IOSemaphore = iosemutil.New()
	}
	if deps.NowPlaying == nil {
		deps.NowPlaying = music.NewNowPlayingStore()
	}
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

type router struct {
	deps Deps
}

// clientRenderResponse is the 404 body for a video or HEIC the device could
// not render a thumbnail for (#2379).
type clientRenderResponse struct {
	Error string `json:"error"`
	// ClientRender tells a client that may write the file to render its
	// thumbnail (JPEG, long edge 400), for a size=preview request its
	// preview (JPEG, long edge at most 2048), or for a size=peaks request an
	// audio file's waveform peaks, and PUT it to /thumbnails/{filePath}.
	ClientRender bool `json:"clientRender"`
	// ModTime is the file's modification time, so a client can remember a
	// render that failed for this version of the file and not retry it.
	ModTime time.Time `json:"modTime"`
	// Reason says why the device could not render a video: "unsupported"
	// for a codec it has no decoder for, "unreadable" for a file that does
	// not parse as a video. Absent when it is neither, and for a photo.
	Reason string `json:"reason,omitempty" enum:"unsupported,unreadable"`
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/thumbnails/*filePath", r.getThumbnail, serverutil.WithQueryToken(), serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("PUT", "/thumbnails/*filePath", r.putThumbnail, serverutil.WithQueryToken()),
	}, routeOps)
}
