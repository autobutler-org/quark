package photos

import (
	"bytes"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"mime"
	"net/http"
	"strconv"
	"time"
)

func (r *router) photoQueries() db.Querier {
	if r.deps.Database == nil {
		return nil
	}
	return r.deps.Database.Queries
}

func (r *router) savePhotoEdit(c *gin.Context) *serverutil.Response {
	relPath, serial := c.Query("relPath"), c.Query("serial")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	mode := editMode(c.Query("mode"))
	access, view, refused := r.checkEditAccess(c, serial, relPath, mode, c.Query("destDir"))
	if refused != nil {
		return refused
	}

	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(relPath)
	if mode == editModeCopy {
		result, err := r.deps.PhotoEdits.SaveCopy(SaveCopyParams{
			Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: serial,
			Path: relPath, DestDir: c.Query("destDir"), Content: c.Request.Body,
		})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		saved = result.Path
		r.recordCopy(c, access, view, serial, relPath, saved)
	} else if _, err := r.deps.PhotoEdits.Save(SaveEditParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: serial,
		Path: relPath, Content: c.Request.Body,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}

func (r *router) revertPhotoEdit(c *gin.Context) *serverutil.Response {
	var req revertPhotoEditRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, req.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if err := r.deps.PhotoEdits.Revert(RevertParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: req.Serial, Path: req.RelPath,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok()
}

func (r *router) previewPhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req previewPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Adjustments.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	f, err := fsys.Open(c.Request.Context(), req.RelPath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		err = ErrNotFound
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() { _ = f.Close() }()

	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	// A preview is at most MaxPreviewSide on its long side, a JPEG of a
	// megabyte or so, so it is held whole: a failure can still answer with
	// an error rather than half an image.
	var out bytes.Buffer
	_, err = PreviewAdjust(PreviewAdjustParams{
		Source: f, Name: req.RelPath, Adjustments: req.Adjustments, MaxSide: req.MaxSide, Dest: &out,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}

func (r *router) autoPhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req autoPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	f, err := fsys.Open(c.Request.Context(), req.RelPath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		err = ErrNotFound
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() { _ = f.Close() }()

	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	adjustments, err := AutoAdjust(AutoAdjustParams{Source: f, Name: req.RelPath})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(autoPhotoAdjustmentsResponse{Adjustments: adjustments})
}

func (r *router) savePhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req savePhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Adjustments.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := SaveAdjust(SaveAdjustParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Adjustments: req.Adjustments,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(result.Path)
	if req.Mode == editModeCopy {
		r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}

func (r *router) applyPhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req applyPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if len(req.Photos) == 0 || len(req.Photos) > MaxApplyPhotos {
		return serverutil.BadRequest(ErrNoPhotos)
	}
	access, view, refused := r.loadEditAccess(c, req.Mode)
	if refused != nil {
		return refused
	}
	for _, photo := range req.Photos {
		if refused := checkEditOf(access, view, photo.Serial, photo.RelPath, req.Mode, ""); refused != nil {
			return refused
		}
	}
	result, err := StartApply(StartApplyParams{
		Ctx: c.Request.Context(), Queue: r.deps.JobQueue, UserID: apiutil.OptionalCallerID(c),
		Job: ApplyJobParams{
			PresetName: req.PresetName, Photos: req.Photos,
			Adjustments: req.Adjustments, AsCopies: req.Mode == editModeCopy,
		},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(applyPhotoAdjustmentsResponse{JobID: result})
}

func (r *router) previewPhotoGeometry(c *gin.Context) *serverutil.Response {
	var req previewPhotoGeometryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Geometry.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	f, err := fsys.Open(c.Request.Context(), req.RelPath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		err = ErrNotFound
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() { _ = f.Close() }()

	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	// A preview is at most MaxPreviewSide on its long side, a JPEG of a
	// megabyte or so, so it is held whole: a failure can still answer with
	// an error rather than half an image.
	var out bytes.Buffer
	_, err = PreviewGeometry(PreviewGeometryParams{
		Source: f, Name: req.RelPath, Geometry: req.Geometry, MaxSide: req.MaxSide, Dest: &out,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}

func (r *router) savePhotoGeometry(c *gin.Context) *serverutil.Response {
	var req savePhotoGeometryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Geometry.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := SaveGeometry(SaveGeometryParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Geometry: req.Geometry,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(result)
	if req.Mode == editModeCopy {
		r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}

// maxRetouchRequestBytes bounds the JSON body of POST /photos/edit/retouch.
// 64 freehand regions of 2,048 points each serialize to roughly 6.3 MiB, so
// 8 MiB holds any valid edit while stopping unbounded payloads.
const maxRetouchRequestBytes = 8 << 20

func (r *router) savePhotoRetouch(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxRetouchRequestBytes)
	var req savePhotoRetouchRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
		}
		return serverutil.BadRequest(err)
	}
	retouch := req.Retouch.toRetouch()
	if err := retouch.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := SaveRetouch(SaveRetouchParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Retouch: retouch,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(result)
	if req.Mode == editModeCopy {
		r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}

func (r *router) listPhotoPresets(c *gin.Context) *serverutil.Response {
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.List(ListParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listPhotoPresetsResponse(result))
}

func (r *router) createPhotoPreset(c *gin.Context) *serverutil.Response {
	var req createPhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.Create(CreateParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		Name: req.Name, Adjustments: req.Adjustments,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(201).WithData(result.Preset)
}

func (r *router) renamePhotoPreset(c *gin.Context) *serverutil.Response {
	var req renamePhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.Rename(RenameParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		ID: c.Param("id"), Name: req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Preset)
}

func (r *router) deletePhotoPreset(c *gin.Context) *serverutil.Response {
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	if err := r.deps.PhotoPresets.Delete(DeleteParams{
		Ctx: c.Request.Context(), Files: files, Username: username, ID: c.Param("id"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) getMarkupSignature(c *gin.Context) *serverutil.Response {
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	sig, err := ReadSignature(c.Request.Context(), files, username)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(markupSignatureResponse{Signature: sig})
}

func (r *router) saveMarkupSignature(c *gin.Context) *serverutil.Response {
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSignatureFileBytes)
	var sig Signature
	if err := c.ShouldBindJSON(&sig); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
		}
		return serverutil.BadRequest(err)
	}
	if err := SaveSignature(c.Request.Context(), files, username, sig); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(sig)
}

func (r *router) deleteMarkupSignature(c *gin.Context) *serverutil.Response {
	files, username, refused := r.accountOwner(c)
	if refused != nil {
		return refused
	}
	if err := DeleteSignature(c.Request.Context(), files, username); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

func (r *router) createCollage(c *gin.Context) *serverutil.Response {
	var req createCollageRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	borderColor, err := parseHexColor(req.BorderColor)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	tiles := make([]CollageTile, len(req.Tiles))
	sources := make([]MontageSource, len(req.Tiles))
	for i, tile := range req.Tiles {
		sources[i] = MontageSource{Serial: tile.Serial, RelPath: tile.RelPath}
		tiles[i] = CollageTile{Rect: tile.Rect.norm(), Source: sources[i]}
		if tile.Crop != nil {
			crop := tile.Crop.norm()
			tiles[i].Crop = &crop
		}
	}
	access, view, denied := r.checkMontageAccess(c, sources, req.DestDir)
	if denied != nil {
		return denied
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	result, err := RenderCollage(RenderCollageParams{
		Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, Queries: queries,
		EventBus: r.deps.EventBus, Tiles: tiles, Width: req.Width, Height: req.Height,
		Border: req.Border, BorderColor: borderColor, DestDir: req.DestDir,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	// The collage landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, result.Serial, result.RelPath)
	r.carryMontageMarks(c, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

func (r *router) createAnimation(c *gin.Context) *serverutil.Response {
	var req createAnimationRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	sources := make([]MontageSource, len(req.Photos))
	for i, p := range req.Photos {
		sources[i] = MontageSource(p)
	}
	access, view, denied := r.checkMontageAccess(c, sources, req.DestDir)
	if denied != nil {
		return denied
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	result, err := RenderAnimation(RenderAnimationParams{
		Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, Queries: queries,
		EventBus: r.deps.EventBus, Sources: sources,
		FrameDelay: time.Duration(req.FrameDelayMs) * time.Millisecond,
		Bounce:     req.Bounce, LongSide: req.LongSide, DestDir: req.DestDir,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	// The animation landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, result.Serial, result.RelPath)
	r.carryMontageMarks(c, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

func (r *router) exportClip(c *gin.Context) *serverutil.Response {
	var req exportClipRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if !access.Check(req.Serial, accessutil.Canonical(req.DestDir), accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	// A locked private photo's clip is not copied out from under the lock
	// (#3499), and the copy carries the photo's marks.
	view, resp := r.servableView(c, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}

	result, err := ExportClip(ExportClipParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		Serial:   req.Serial,
		RelPath:  req.RelPath,
		DestDir:  req.DestDir,
		ClipReadable: func(clip string) bool {
			return access.Check(req.Serial, clip, accessutil.Read).Readable && view.Servable(req.Serial, clip)
		},
	})
	switch {
	case errors.Is(err, ErrNoClip):
		return serverutil.NotFound(fmt.Errorf("no clip for this photo: %s", req.RelPath))
	case errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(fmt.Errorf("folder not found: %s", req.DestDir))
	case errors.Is(err, ErrNotAFolder):
		return serverutil.BadRequest(fmt.Errorf("not a folder: %s", req.DestDir))
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, req.Serial, result.RelPath)
	r.carryMarks(c, view, req.Serial, req.RelPath, req.Serial, result.RelPath)

	return serverutil.Ok().WithData(exportClipResponse(result))
}

func (r *router) exportPhotos(c *gin.Context) *serverutil.Response {
	var req exportPhotosRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid export request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	if len(req.Photos) != 1 {
		view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
		if resp != nil {
			return resp
		}
		for _, photo := range req.Photos {
			if !view.Servable(photo.Serial, photo.RelPath) {
				return serverutil.NotFound(apiutil.ErrPhotoNotFound)
			}
		}
		result, err := StartExport(StartExportParams{
			Ctx: c.Request.Context(), Queue: r.deps.JobQueue, Access: access,
			Photos: req.Photos, Options: req.Options, Folder: req.Folder,
		})
		if err != nil {
			return photoExportError(err)
		}
		return serverutil.Accepted().WithData(exportPhotosResponse{JobID: result.JobID})
	}

	photo := req.Photos[0]
	view, resp := r.servableView(c, photo.Serial, photo.RelPath)
	if resp != nil {
		return resp
	}
	var (
		release func()
		busy    *serverutil.Response
	)
	if IsRawFile(photo.RelPath) {
		release, busy = r.acquireRaw(c)
	} else {
		release, busy = r.acquireDecode(c)
	}
	if busy != nil {
		return busy
	}
	result, err := ExportPhoto(ExportPhotoParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Registry: r.deps.VFSRegistry, EventBus: r.deps.EventBus,
		Access: access, Photo: photo, Options: req.Options, Folder: req.Folder,
	})
	release()
	if err != nil {
		return photoExportError(err)
	}
	r.carryMarks(c, view, photo.Serial, photo.RelPath, result.Serial, result.RelPath)
	return serverutil.Ok().WithData(exportPhotosResponse{Serial: result.Serial, RelPath: result.RelPath})
}

func (r *router) downloadPhotoExport(c *gin.Context) *serverutil.Response {
	photo := ExportTarget{Serial: c.Query("serial"), RelPath: c.Query("relPath")}
	if photo.RelPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	options := Options{
		Format:   Format(c.Query("format")),
		Metadata: MetadataPolicy(c.Query("metadata")),
	}
	for name, field := range map[string]*int{"longEdge": &options.LongEdge, "quality": &options.Quality} {
		if raw := c.Query(name); raw != "" {
			v, err := strconv.Atoi(raw)
			if err != nil {
				return serverutil.BadRequest(fmt.Errorf("%s must be a whole number", name))
			}
			*field = v
		}
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, photo.Serial, photo.RelPath); resp != nil {
		return resp
	}
	var (
		release func()
		busy    *serverutil.Response
	)
	if IsRawFile(photo.RelPath) {
		release, busy = r.acquireRaw(c)
	} else {
		release, busy = r.acquireDecode(c)
	}
	if busy != nil {
		return busy
	}
	defer release()

	// The headers wait for the first byte, so a photo that cannot be rendered
	// is still answered with its error rather than an empty attachment.
	w := &firstWriteHeaders{c: c, headers: map[string]string{
		"Content-Type":        options.ContentType(),
		"Content-Disposition": mime.FormatMediaType("attachment", map[string]string{"filename": FileName(photo.RelPath, options)}),
		"Cache-Control":       "no-store",
	}}
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	_, err := RenderPhoto(RenderPhotoParams{
		Ctx: c.Request.Context(), Queries: queries, Registry: r.deps.VFSRegistry,
		Access: access, Photo: photo, Options: options, Dst: w,
	})
	if err != nil && errors.Is(err, ErrRenderNotStarted) {
		return photoExportError(err)
	}
	if err != nil {
		// The status is sent; all that is left is to stop.
		_ = c.Error(err)
	}
	return nil
}

// maxMarkupRequestBytes bounds the JSON body of POST /photos/edit/markup.
// 128 marks of 2,048 points each serialize to about 13 MiB at full float
// precision, and a pressure for every point adds about 5 MiB, so 24 MiB
// holds any valid edit while stopping unbounded payloads.
const maxMarkupRequestBytes = 24 << 20

func (r *router) savePhotoMarkup(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxMarkupRequestBytes)
	var req savePhotoMarkupRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
		}
		return serverutil.BadRequest(err)
	}
	// No marks at all is how the editor takes back every kept mark (#4644),
	// which SaveMarkup decides once it has read them.
	if len(req.Markup.Marks) > 0 {
		if err := req.Markup.Validate(); err != nil {
			return serverutil.BadRequest(err)
		}
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := SaveMarkup(SaveMarkupParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Queries: r.photoQueries(), Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Markup: req.Markup,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(result)
	if req.Mode == editModeCopy {
		r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}

// readableMarkupPhoto checks the caller may read the photo a markup GET
// names, and opens its drive.
func (r *router) readableMarkupPhoto(c *gin.Context, serial, relPath string) (vfs.VFS, *serverutil.Response) {
	if relPath == "" {
		return nil, serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return nil, resp
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable {
		return nil, serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, serial, relPath); resp != nil {
		return nil, resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return nil, serverutil.ErrorResponse(err)
	}
	return fsys, nil
}

func (r *router) getPhotoMarkup(c *gin.Context) *serverutil.Response {
	serial, relPath := c.Query("serial"), c.Query("relPath")
	fsys, resp := r.readableMarkupPhoto(c, serial, relPath)
	if resp != nil {
		return resp
	}
	kept, err := r.deps.PhotoEdits.Instructions(InstructionsParams{Ctx: c.Request.Context(), FS: fsys, Path: relPath})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	out := photoMarkupResponse{Marks: []MarkupMark{}}
	if kept.Instructions != nil && kept.Instructions.Markup != nil {
		out.Marks = kept.Instructions.Markup.Marks
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) getPhotoMarkupBase(c *gin.Context) *serverutil.Response {
	serial, relPath := c.Query("serial"), c.Query("relPath")
	maxSide := 0
	if raw := c.Query("maxSide"); raw != "" {
		v, err := strconv.Atoi(raw)
		if err != nil || v < 0 {
			return serverutil.BadRequest(fmt.Errorf("maxSide must be a whole number"))
		}
		maxSide = v
	}
	fsys, resp := r.readableMarkupPhoto(c, serial, relPath)
	if resp != nil {
		return resp
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	// A preview is at most MaxPreviewSide on its long side, so it is held
	// whole, and a failure still answers with an error.
	var out bytes.Buffer
	err := MarkupBase(MarkupBaseParams{
		Ctx: c.Request.Context(), FS: fsys, Store: r.deps.PhotoEdits, Path: relPath, MaxSide: maxSide, Dest: &out,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}
