package v0_files

import (
	"errors"
	"log/slog"
	"net/http"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) downloadArchiveFile(c *gin.Context) *serverutil.Response {
	archivePath := c.Query("filePath")
	entryPath := c.Query("entryPath")
	serial := c.Query("serial")

	if archivePath == "" || entryPath == "" {
		return serverutil.BadRequest(errors.New("filePath and entryPath query parameters are required"))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, archivePath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrFileNotFound)
	}

	entry, err := fileutil.OpenArchiveEntry(fileutil.OpenArchiveEntryParams{
		Ctx:         c.Request.Context(),
		Registry:    r.deps.VFSRegistry,
		ArchivePath: archivePath,
		EntryPath:   entryPath,
		Serial:      serial,
		WantsJPEG:   c.Query("format") == "jpeg",
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer entry.Reader.Close()

	if entry.Kind == fileutil.DownloadJPEG {
		// A conversion decodes the whole image, so it shares the IO semaphore
		// with the regular download conversions.
		if sem := r.deps.IOSemaphore.For(iosemutil.Decode); sem != nil {
			if !sem.AcquireDefault(c.Request.Context()) {
				slog.Warn("download-archive-file: IO semaphore timed out for JPEG conversion",
					"archive", archivePath,
					"entry", entryPath,
					"available", sem.Available(),
					"cap", sem.Cap(),
				)
				c.Header("Retry-After", "5")
				c.JSON(http.StatusServiceUnavailable, gin.H{"error": "server busy, please retry"})
				return nil
			}
			defer sem.Release()
		}

		img, err := fileutil.DecodeImage(entry.Reader)
		if err != nil {
			return decodeError(err)
		}

		c.Header("Content-Disposition", contentDisposition(c, entry.FileName, "inline; filename=\""+entry.FileName+"\""))
		c.Header("Content-Type", entry.ContentType)
		c.Status(http.StatusOK)
		if err := fileutil.EncodeJPEG(c.Writer, img); err != nil {
			// Headers already committed; log only.
			slog.Error("download-archive-file: JPEG stream encode failed", "archive", archivePath, "entry", entryPath, "err", err)
		}
		return nil
	}

	c.Header("Content-Disposition", contentDisposition(c, entry.FileName, "attachment; filename=\""+entry.FileName+"\""))
	if entry.Size >= 0 {
		c.Header("Content-Length", strconv.FormatInt(entry.Size, 10))
	}
	c.DataFromReader(http.StatusOK, entry.Size, entry.ContentType, entry.Reader, nil)
	return nil
}
