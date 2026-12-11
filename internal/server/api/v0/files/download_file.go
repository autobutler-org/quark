package v0_files

import (
	"fmt"
	"image"
	"log/slog"
	"net/http"
	"strconv"
	"strings"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) downloadFile(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")
	wantsJPEG := c.Query("format") == "jpeg"

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrFileNotFound)
	}
	view, resp := r.gateServable(c, serial, filePath)
	if resp != nil {
		return resp
	}

	// Every branch below serves file content under a URL whose only variable is
	// the path, so an edited file reuses the URL its previous contents were
	// served under. http.ServeContent and c.File both send Last-Modified and no
	// Cache-Control, which lets a browser apply heuristic freshness (RFC 9111
	// §4.2.2) and serve the stale body without asking: a .qsheet saved from the
	// editor reopened showing its pre-save contents.
	//
	// no-cache, not no-store — the response may still be stored, it just has to
	// be revalidated, and both serving paths answer If-Modified-Since with a 304.
	c.Header("Cache-Control", "no-cache")

	// One path for every device: the namespace of the device the request
	// names (#2642).
	fsys, err := fileutil.FilesVFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	ctx := c.Request.Context()
	opened, err := fileutil.OpenVFSDownload(fileutil.OpenVFSDownloadParams{
		Ctx:       ctx,
		FS:        fsys,
		FilePath:  filePath,
		WantsJPEG: wantsJPEG,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	viaToken, _ := ctxutil.Get[bool](c, "downloadToken")
	strip, resp := r.resolveStrip(c, access, viaToken || opened.Kind == fileutil.DownloadFolder)
	if resp != nil {
		return resp
	}

	switch opened.Kind {
	case fileutil.DownloadFolder:
		release, ok := r.acquireZipSlot(c, filePath)
		if !ok {
			return nil
		}
		defer release()
		// Before the first byte of the archive: writing the zip commits the
		// headers, so a Content-Disposition set afterwards never reached the
		// client and the download landed with no .zip extension.
		c.Writer.Header().Set("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("attachment; filename=%q", opened.FileName)))
		c.Writer.Header().Set("Content-Type", "application/octet-stream")
		if err := fileutil.ZipVFSDir(ctx, fsys, filePath, strings.TrimSuffix(opened.FileName, ".zip"), access, view, strip, c.Writer); err != nil {
			return zipError(c, filePath, err)
		}
		return nil

	case fileutil.DownloadRawPreview:
		// The RAW's own JPEG, already upright: its bytes go out as they are,
		// streamed from the file with no decode.
		defer opened.Preview.Close()
		c.DataFromReader(http.StatusOK, opened.PreviewLength, opened.ContentType, opened.Preview, map[string]string{
			"Content-Disposition": contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)),
		})
		return nil

	case fileutil.DownloadRawJPEG, fileutil.DownloadJPEG:
		// A re-encoded JPEG carries no metadata at all, so whatever was asked
		// to go has gone.
		if strip.Any() {
			c.Header(fileutil.MetadataRemovedHeader, "true")
		}
		// Acquire IO semaphore: JPEG conversion is the most memory-intensive IO
		// path (full uncompressed image.Image decode + re-encode). Limit
		// concurrency to prevent RAM spikes and disk thrashing under concurrent
		// load — especially on spinning HDDs.
		class := iosemutil.Decode
		if opened.Kind == fileutil.DownloadRawJPEG {
			class = iosemutil.Raw
		}
		if sem := r.deps.IOSemaphore.For(class); sem != nil {
			if !sem.AcquireDefault(ctx) {
				slog.Warn("download: IO semaphore timed out for JPEG conversion",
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

		// Decoded before the headers go out, so a RAW whose preview is too
		// large is a 422 rather than a cut-off 200.
		var img image.Image
		if opened.Kind == fileutil.DownloadRawJPEG {
			img, err = fileutil.DecodeRaw(ctx, fsys, filePath)
		} else {
			rc, openErr := fsys.Open(ctx, filePath)
			if openErr != nil {
				return serverutil.NotFound(openErr)
			}
			defer rc.Close()
			img, err = fileutil.DecodeImage(rc)
		}
		if err != nil {
			return decodeError(err)
		}

		c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)))
		c.Header("Content-Type", opened.ContentType)
		c.Status(http.StatusOK)
		if err := fileutil.EncodeJPEG(c.Writer, img); err != nil {
			// Headers already committed; log only.
			slog.Error("download: JPEG stream encode failed", "path", filePath, "err", err)
		}
		return nil
	}

	stripped, err := fileutil.OpenStripped(fileutil.OpenStrippedParams{
		Ctx:      ctx,
		FS:       fsys,
		FilePath: filePath,
		Info:     opened.Info,
		Options:  strip,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer stripped.Source.Close()

	c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)))
	c.Header("Content-Type", opened.ContentType)
	if stripped.Attempted {
		c.Header(fileutil.MetadataRemovedHeader, strconv.FormatBool(stripped.Removed))
	}

	// A vfs.File seeks, and a stripped copy is the same length and seeks
	// too, so http.ServeContent honors HTTP range requests (RFC 7233) —
	// required for video seeking and resumable downloads.
	http.ServeContent(c.Writer, c.Request, opened.Info.Name, opened.Info.ModTime, stripped.File)
	return nil
}
