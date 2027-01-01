package files

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"image"
	"io"
	"log/slog"
	"net/http"
	"path"
	"path/filepath"
	"strconv"
	"strings"
)

func (r *router) downloadFile(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if resp := apiutil.RefuseForDisplay(c, filePath); resp != nil {
		return resp
	}
	serial := c.Query("serial")
	wantsJPEG := c.Query("format") == "jpeg"
	callerApps, unrestricted, resp := r.requireReadFileApp(c, serial, filePath)
	if resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	hasDirectRead := access.Check(serial, filePath, accessutil.Read).Readable
	if !hasDirectRead && (!isPhotoOrVideoPath(filePath) || !access.CanReadSharedAlbumPhoto(serial, filePath)) {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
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
	fsys, err := FilesVFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	ctx := c.Request.Context()
	opened, err := OpenVFSDownload(OpenVFSDownloadParams{
		Ctx:       ctx,
		FS:        fsys,
		FilePath:  filePath,
		WantsJPEG: wantsJPEG,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	viaToken, _ := ctxutil.Get[bool](c, "downloadToken")
	strip, resp := r.resolveStrip(c, access, viaToken || opened.Kind == DownloadFolder)
	if resp != nil {
		return resp
	}

	// A HEAD (#4901) gets the headers its GET would and no body. pdfrx asks
	// for one to size a PDF it reads in ranges. The file branch needs nothing
	// for that: http.ServeContent answers a HEAD itself, with Content-Length,
	// Accept-Ranges and Last-Modified. The branches that build their body
	// stop before the work: a zip or a re-encoded JPEG has no length to give.
	head := c.Request.Method == http.MethodHead

	switch opened.Kind {
	case DownloadFolder:
		if !hasDirectRead {
			return serverutil.NotFound(apiutil.ErrFileNotFound)
		}
		if !unrestricted && !canAccessSlideMediaDir(ctx, r.deps.VFSRegistry, callerApps, serial, filePath) {
			return serverutil.Forbidden(authutil.ErrAppNotGranted)
		}
		if head {
			c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("attachment; filename=%q", opened.FileName)))
			c.Header("Content-Type", "application/octet-stream")
			c.Status(http.StatusOK)
			return nil
		}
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
		if err := ZipVFSDir(ctx, fsys, filePath, strings.TrimSuffix(opened.FileName, ".zip"), access, view, strip, c.Writer); err != nil {
			return zipError(c, filePath, err)
		}
		return nil

	case DownloadRawPreview:
		// The RAW's own JPEG, already upright: its bytes go out as they are,
		// streamed from the file with no decode.
		defer opened.Preview.Close()
		c.DataFromReader(http.StatusOK, opened.PreviewLength, opened.ContentType, opened.Preview, map[string]string{
			"Content-Disposition": contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)),
		})
		return nil

	case DownloadRawJPEG, DownloadJPEG:
		// A re-encoded JPEG carries no metadata at all, so whatever was asked
		// to go has gone.
		if strip.Any() {
			c.Header(MetadataRemovedHeader, "true")
		}
		if head {
			c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)))
			c.Header("Content-Type", opened.ContentType)
			c.Status(http.StatusOK)
			return nil
		}
		// Acquire IO semaphore: JPEG conversion is the most memory-intensive IO
		// path (full uncompressed image.Image decode + re-encode). Limit
		// concurrency to prevent RAM spikes and disk thrashing under concurrent
		// load — especially on spinning HDDs.
		class := iosemutil.Decode
		if opened.Kind == DownloadRawJPEG {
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

		if opened.Kind == DownloadRawJPEG && opened.RawRecipe != nil {
			committed := false
			commitHeaders := func() {
				if committed {
					return
				}
				committed = true
				c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)))
				c.Header("Content-Type", opened.ContentType)
				c.Status(http.StatusOK)
			}
			_, err = photos.StreamDevelopedRawJPEG(photos.StreamDevelopedRawJPEGParams{
				Ctx:     ctx,
				FS:      fsys,
				RelPath: filePath,
				Recipe:  *opened.RawRecipe,
				Quality: jpegQuality,
				Dest: onFirstWrite{
					onFirst: commitHeaders,
					w:       c.Writer,
				},
			})
			if err != nil {
				if !committed {
					return decodeError(err)
				}
				slog.Error("download: developed RAW JPEG stream failed", "path", filePath, "err", err)
			}
			return nil
		}

		// Decoded before the headers go out, so a RAW whose preview is too
		// large is a 422 rather than a cut-off 200.
		var img image.Image
		if opened.Kind == DownloadRawJPEG {
			img, err = DecodeRaw(ctx, fsys, filePath)
		} else {
			rc, openErr := fsys.Open(ctx, filePath)
			if openErr != nil {
				return serverutil.NotFound(openErr)
			}
			defer rc.Close()
			img, err = DecodeImage(rc)
		}
		if err != nil {
			return decodeError(err)
		}

		c.Header("Content-Disposition", contentDisposition(c, opened.FileName, fmt.Sprintf("inline; filename=%s", opened.FileName)))
		c.Header("Content-Type", opened.ContentType)
		c.Status(http.StatusOK)
		if err := EncodeJPEG(c.Writer, img); err != nil {
			// Headers already committed; log only.
			slog.Error("download: JPEG stream encode failed", "path", filePath, "err", err)
		}
		return nil
	}

	stripped, err := OpenStripped(OpenStrippedParams{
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
		c.Header(MetadataRemovedHeader, strconv.FormatBool(stripped.Removed))
	}

	// A vfs.File seeks, and a stripped copy is the same length and seeks
	// too, so http.ServeContent honors HTTP range requests (RFC 7233) —
	// required for video seeking and resumable downloads.
	http.ServeContent(c.Writer, c.Request, opened.Info.Name, opened.Info.ModTime, stripped.File)
	return nil
}

func (r *router) downloadArchiveFile(c *gin.Context) *serverutil.Response {
	archivePath := c.Query("filePath")
	entryPath := c.Query("entryPath")
	serial := c.Query("serial")

	if archivePath == "" || entryPath == "" {
		return serverutil.BadRequest(errors.New("filePath and entryPath query parameters are required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, archivePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}

	entry, err := OpenArchiveEntry(OpenArchiveEntryParams{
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

	if entry.Kind == DownloadJPEG {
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

		img, err := DecodeImage(entry.Reader)
		if err != nil {
			return decodeError(err)
		}

		c.Header("Content-Disposition", contentDisposition(c, entry.FileName, "inline; filename=\""+entry.FileName+"\""))
		c.Header("Content-Type", entry.ContentType)
		c.Status(http.StatusOK)
		if err := EncodeJPEG(c.Writer, img); err != nil {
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

func (r *router) downloadSelection(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSelectionBody)
	var paths []Path
	if err := json.Unmarshal([]byte(c.PostForm("paths")), &paths); err != nil {
		return serverutil.BadRequest(errors.New("paths must be a JSON array of files"))
	}
	if err := Validate(paths); err != nil {
		return serverutil.BadRequest(err)
	}
	// The token was spent on the selection named in filePath; these have to
	// be the paths it was issued for.
	if viaToken, _ := ctxutil.Get[bool](c, "downloadToken"); viaToken && SelectionKey(paths) != c.Query("filePath") {
		return serverutil.Unauthorized(errors.New("the download token is for another selection"))
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	strip, resp := r.resolveStrip(c, access, true)
	if resp != nil {
		return resp
	}

	const name = "selection.zip"
	release, ok := r.acquireZipSlot(c, name)
	if !ok {
		return nil
	}
	defer release()
	// Before the first byte, which commits the headers.
	c.Writer.Header().Set("Content-Disposition", contentDisposition(c, name, `attachment; filename="`+name+`"`))
	c.Writer.Header().Set("Content-Type", "application/zip")
	c.Header("Cache-Control", "no-store")
	if _, err := ZipSelection(ZipSelectionParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Access:     access,
		Visibility: view,
		Paths:      paths,
		Writer:     c.Writer,
		Strip:      strip,
	}); err != nil {
		return zipError(c, name, err)
	}
	return nil
}

func (r *router) createDownloadToken(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")

	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(errors.New("authentication required"))
	}
	if _, _, resp := r.requireReadFileApp(c, serial, filePath); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable &&
		(!isPhotoOrVideoPath(filePath) || !access.CanReadSharedAlbumPhoto(serial, filePath)) {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	view, resp := r.gateServable(c, serial, filePath)
	if resp != nil {
		return resp
	}

	result, err := r.deps.DownloadTokens.IssueToken(downloadutil.IssueTokenParams{
		Username: username,
		UserID:   access.Principal().UserID,
		FilePath: filePath,
		Serial:   serial,
		// A folder's zip, fetched later with this token, serves the caller's
		// private photos only if their collection is open now.
		PrivateUnlocked: view.Unlocked(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(createDownloadTokenResponse{
		Token:     result.Token,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}

func (r *router) createSelectionDownloadToken(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(errors.New("authentication required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	var request selectionRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSelectionBody)
	if err := c.ShouldBindJSON(&request); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if err := Validate(request.Paths); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	selection := SelectionKey(request.Paths)
	result, err := r.deps.DownloadTokens.IssueToken(downloadutil.IssueTokenParams{
		Username: username,
		UserID:   access.Principal().UserID,
		FilePath: selection,
		// The zip serves the caller's private photos only if their
		// collection is open now (#3499).
		PrivateUnlocked: view.Unlocked(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(createSelectionDownloadTokenResponse{
		Token:     result.Token,
		ExpiresAt: result.ExpiresAt.UTC(),
		Selection: selection,
	})
}

func (r *router) listArchive(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(nil)
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(c.Query("serial"), filePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}

	result, err := ListArchive(ListArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		SubPath:  c.Query("subPath"),
		Serial:   c.Query("serial"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) extractFile(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")

	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, path.Dir(filePath)); resp != nil {
		return resp
	}

	extracted, err := ExtractArchive(ExtractArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		FilePath: filePath,
		Serial:   serial,
	})
	if err != nil {
		// The access log only ever showed the status code, so an extraction
		// failure was undiagnosable from the server logs (#1705).
		slog.Error("extract: archive extraction failed", "path", filePath, "serial", serial, "err", err)
		return serverutil.ErrorResponse(err)
	}

	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, extracted)
	return serverutil.Ok()
}

func (r *router) uploadFiles(c *gin.Context) *serverutil.Response {
	return r.uploadFilesNested(c, "")
}

func (r *router) uploadFilesNested(c *gin.Context, rootDir string) *serverutil.Response {
	serial := c.Query("serial")
	overwrite := c.Query("overwrite") == "true"
	keepBoth := c.Query("keepBoth") == "true"
	if overwrite && keepBoth {
		return serverutil.BadRequest(errBothConflictChoices)
	}
	baseSHA256, conditional := c.GetQuery("baseSha256")
	if conditional && (!overwrite || !isSHA256Hex(strings.ToLower(baseSHA256))) {
		return serverutil.BadRequest(errBadBaseSHA256)
	}
	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return resp
	}
	var checkWrite func(relPath string) error
	if !unrestricted {
		if !hasAnyApp(callerApps, []string{authutil.AppDocs, authutil.AppSheets, authutil.AppSlides}) {
			return serverutil.Forbidden(authutil.ErrAppNotGranted)
		}
		checkWrite = func(relPath string) error {
			if !canWriteFilePath(c.Request.Context(), r.deps.VFSRegistry, callerApps, serial, relPath) {
				return &appGrantError{resp: serverutil.Forbidden(authutil.ErrAppNotGranted)}
			}
			return nil
		}
	}
	// Checked before a byte of the body is read.
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, rootDir, accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
		return resp
	}
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return serverutil.BadRequest(err)
	}
	// Every device's files are a namespace of their own; a serial with none is
	// not a device to upload to (#2643).
	fsys, err := FilesVFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.NotFound(errNoDevice)
	}
	if r.deps.UploadSessions != nil {
		done := r.deps.UploadSessions.BeginDirectUpload()
		defer done()
	}
	written, err := WriteMultipartVFS(WriteMultipartParams{
		Ctx:        c.Request.Context(),
		FS:         fsys,
		Reader:     reader,
		RootDir:    rootDir,
		Overwrite:  overwrite,
		KeepBoth:   keepBoth,
		BaseSHA256: baseSHA256,
		GroupNames: c.QueryArray("groupNames"),
		Sidecar:    Sidecars{Database: r.deps.Database, FS: fsys, Serial: serial}.Attach,
		// An editor's save snapshots what it replaces (#1173).
		BeforeOverwrite: r.beforeSaveFrom(c, serial, baseSHA256),
		CheckWrite:      checkWrite,
	})
	// Files that landed before a failure are the caller's too, and the
	// clients have to hear about them however the request ended.
	r.grantOwners(c, access, serial, written.Written)
	for _, u := range written.Written {
		r.recordUploadedHash(c.Request.Context(), serial, u.Path, u.SHA256, !u.Created && !u.Existing)
	}
	r.publishUpload(serial, rootDir, written.Written)
	if err == nil {
		return serverutil.Ok().WithData(uploadedPaths(written.Written))
	}
	var appErr *appGrantError
	if errors.As(err, &appErr) {
		if len(written.Written) == 0 {
			return appErr.resp
		}
		return uploadFailed(c, appErr.resp, written.Written)
	}
	var failed *serverutil.Response
	switch {
	case errors.Is(err, ErrNoFiles), errors.Is(err, ErrInvalidBody), errors.Is(err, ErrBaseNeedsOneFile):
		failed = serverutil.BadRequest(err)
	case errors.Is(err, vfs.ErrPreconditionFailed):
		failed = serverutil.NewResponse().WithStatusCode(http.StatusPreconditionFailed).WithError(errBaseChanged)
	case nameTaken(err):
		failed = serverutil.Conflict(err)
	case errors.Is(err, vfs.ErrNotFound):
		// The device went away mid-upload.
		failed = serverutil.NotFound(err)
	default:
		failed = serverutil.InternalServerError(err)
	}
	return uploadFailed(c, failed, written.Written)
}

func (r *router) createUploadSession(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	var request createUploadSessionRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		return serverutil.BadRequest(err)
	}
	fileName := storageutil.SafeFileName(filepath.Base(strings.TrimSpace(request.FileName)))
	if resp := r.requireWriteFileApps(c, serialPath{serial: request.Serial, path: path.Join(request.RootDir, fileName)}); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, request.Serial, request.RootDir, accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
		return resp
	}

	result, err := store.CreateSession(CreateSessionParams{
		Ctx:         c.Request.Context(),
		Destination: r.uploadDestination(),
		RootDir:     request.RootDir,
		FileName:    request.FileName,
		TotalSize:   request.TotalSize,
		Serial:      request.Serial,
		Overwrite:   request.Overwrite,
		KeepBoth:    request.KeepBoth,
		SHA256:      request.SHA256,
		BaseSHA256:  request.BaseSHA256,
		UserID:      access.Principal().UserID,
		Group:       request.Group,
		GroupNames:  request.GroupNames,
	})
	if err != nil {
		return uploadSessionError(c, err)
	}
	if result.Existing {
		r.recordUploadedHash(c.Request.Context(), request.Serial, result.Path, request.SHA256, false)
		return serverutil.Ok().WithData(createUploadSessionResponse{Existing: true, Path: result.Path})
	}
	r.publishUploadSessionChanged(access.Principal().UserID, result.SessionID)
	return serverutil.Ok().WithData(createUploadSessionResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}

func (r *router) getUploadSession(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides); resp != nil {
		return resp
	}
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	result, err := store.DescribeSession(DescribeSessionParams{
		SessionID: c.Param(sessionIDParam),
		UserID:    apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return uploadSessionError(c, err)
	}
	return serverutil.Ok().WithData(uploadSessionStatusResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		TotalSize: result.TotalSize,
		FileName:  result.FileName,
		RootDir:   result.RootDir,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}

func (r *router) listUploadSessions(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides); resp != nil {
		return resp
	}
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	result := store.ListSessions(ListSessionsParams{UserID: apiutil.OptionalCallerID(c)})
	response := listUploadSessionsResponse{
		Active:   make([]uploadSessionSummaryResponse, 0, len(result.Active)),
		Finished: make([]uploadSessionSummaryResponse, 0, len(result.Finished)),
	}
	for _, summary := range result.Active {
		response.Active = append(response.Active, uploadSessionJSON(summary))
	}
	for _, summary := range result.Finished {
		response.Finished = append(response.Finished, uploadSessionJSON(summary))
	}
	return serverutil.Ok().WithData(response)
}

// maxRejectedChunkDrainBytes bounds how much of an unread PUT chunk body is
// drained before answering (#4735). Go's net/http closes the connection when
// more than 256 KiB of request body stays unread, which turns a 409/404 (or a
// replayed chunk's 200) on a full 8 MiB chunk into a connection reset before
// the client can read X-Upload-Offset or the 404. 16 MiB covers full-size
// chunks while capping work on a hostile body.
const maxRejectedChunkDrainBytes int64 = 16 << 20

func drainChunkBody(body io.Reader) {
	if body == nil {
		return
	}
	_, _ = io.CopyN(io.Discard, body, maxRejectedChunkDrainBytes)
}

func (r *router) uploadSessionChunk(c *gin.Context) *serverutil.Response {
	defer drainChunkBody(c.Request.Body)
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides); resp != nil {
		return resp
	}

	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	chunk, err := ParseContentRange(c.GetHeader("Content-Range"))
	if err != nil {
		return uploadSessionError(c, err)
	}

	sessionID, userID := c.Param(sessionIDParam), apiutil.OptionalCallerID(c)
	result, err := store.WriteChunk(WriteChunkParams{
		Ctx:         c.Request.Context(),
		Destination: r.uploadDestination(),
		SessionID:   sessionID,
		UserID:      userID,
		Range:       chunk,
		Body:        c.Request.Body,
		// A save that arrives in chunks snapshots what it replaces too (#2992).
		BeforeOverwrite: r.beforeSave(c, ""),
		KeepReplaced:    r.keepReplaced(c),
	})
	// A failed commit may have ended the session, so a failure is news too;
	// a session that is not found has nothing new to say.
	if (err != nil && !errors.Is(err, ErrSessionNotFound)) || result.Complete || result.ProgressDue {
		r.publishUploadSessionChanged(userID, sessionID)
	}
	if err != nil {
		return uploadSessionError(c, err)
	}
	// The write check happened when the session was opened; a grant revoked
	// mid-upload does not stop the commit.
	if result.Complete && result.Created {
		access, err := accessutil.LoadRequest(c, r.deps.Database, r.deps.Storage)
		if err != nil {
			slog.Error("access: could not load access to record the owner of an upload", "path", result.Path, "err", err)
		} else {
			accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, result.Serial, result.Path)
		}
	}
	if result.Complete {
		r.recordUploadedHash(c.Request.Context(), result.Serial, result.Path, result.ContentSHA256, !result.Created && !result.Existing)
	}
	return serverutil.Ok().WithData(uploadChunkResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		Complete:  result.Complete,
		Path:      result.Path,
		SHA256:    result.SHA256,
		Existing:  result.Existing,
	})
}

func (r *router) recordUploadedHash(ctx context.Context, serial, relPath, sha256Hex string, replaced bool) {
	if r.deps.Database == nil || sha256Hex == "" {
		return
	}
	fsys, _ := FilesVFS(r.deps.VFSRegistry, serial)
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     r.deps.Database.Queries,
		FS:          fsys,
		Serial:      serial,
		RelPath:     relPath,
		ContentHash: sha256Hex,
		Replaced:    replaced,
	}); err != nil {
		slog.Warn("upload: failed to store content hash", "path", relPath, "serial", serial, "err", err)
	}
}

// knownFiles answers POST /files/known-hashes (#5577).
func (r *router) knownFiles(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides); resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req knownFilesRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxKnownFilesBodyBytes)
	if err := c.ShouldBindJSON(&req); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
		}
		return serverutil.BadRequest(err)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	username, _ := ctxutil.Get[string](c, "username")
	inHome, err := accessutil.HomeCheck(r.deps.Storage, username)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	known, err := FindKnownFiles(FindKnownFilesParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		Registry: r.deps.VFSRegistry,
		Hashes:   req.Hashes,
		Access:   access,
		InHome:   inHome,
	})
	var invalid *InvalidRequestError
	if errors.As(err, &invalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(knownFilesResponse{Known: known})
}

func (r *router) deleteUploadSession(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides); resp != nil {
		return resp
	}
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	sessionID, userID := c.Param(sessionIDParam), apiutil.OptionalCallerID(c)
	if err := store.DeleteSession(DeleteSessionParams{
		SessionID: sessionID,
		UserID:    userID,
	}); err != nil {
		return uploadSessionError(c, err)
	}
	r.publishUploadSessionChanged(userID, sessionID)
	return serverutil.Ok()
}

type onFirstWrite struct {
	onFirst func()
	w       io.Writer
}

func (o onFirstWrite) Write(p []byte) (int, error) {
	if len(p) > 0 && o.onFirst != nil {
		o.onFirst()
	}
	return o.w.Write(p)
}
