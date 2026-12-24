package photos

import (
	"bytes"
	"errors"
	"fmt"
	"log/slog"
	"net/http"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// rawDevelopStateResponse is returned by GET /photos/edit/raw-develop.
type rawDevelopStateResponse struct {
	Recipe    RawDevelopRecipe `json:"recipe"`
	HasRecipe bool             `json:"hasRecipe"`
	Decoder   string           `json:"decoder"`
}

// saveRawDevelopRecipeRequest saves or clears a RAW photo's non-destructive
// development recipe without touching the RAW file itself.
type saveRawDevelopRecipeRequest struct {
	RelPath string           `json:"relPath" binding:"required"`
	Serial  string           `json:"serial"`
	Recipe  RawDevelopRecipe `json:"recipe"`
}

// saveRawDevelopRecipeResponse confirms the stored RAW development recipe.
type saveRawDevelopRecipeResponse struct {
	Recipe    RawDevelopRecipe `json:"recipe"`
	HasRecipe bool             `json:"hasRecipe"`
}

// previewRawDevelopRequest asks for a small developed JPEG preview of a RAW photo.
type previewRawDevelopRequest struct {
	RelPath string           `json:"relPath" binding:"required"`
	Serial  string           `json:"serial"`
	MaxSide int              `json:"maxSide" minimum:"0" maximum:"2048"`
	Recipe  RawDevelopRecipe `json:"recipe"`
}

// autoRawDevelopRequest asks for automatic RAW development settings.
type autoRawDevelopRequest struct {
	RelPath string `json:"relPath" binding:"required"`
	Serial  string `json:"serial"`
}

// autoRawDevelopResponse holds the auto-computed RAW recipe and the data source used.
type autoRawDevelopResponse struct {
	Recipe RawDevelopRecipe `json:"recipe"`
	Source string           `json:"source"`
}

// exportRawDevelopRequest asks to render a full-size JPEG copy of a RAW photo.
type exportRawDevelopRequest struct {
	RelPath string           `json:"relPath" binding:"required"`
	Serial  string           `json:"serial"`
	DestDir string           `json:"destDir"`
	Recipe  RawDevelopRecipe `json:"recipe"`
}

// exportRawDevelopResponse names the new JPEG copy produced from a RAW photo.
type exportRawDevelopResponse struct {
	RelPath string `json:"relPath"`
	Source  string `json:"source"`
}

// acquireRaw takes an IO semaphore Raw slot for RAW sensor development so
// concurrent RAW requests queue cleanly rather than overwhelming RAM or CPU.
func (r *router) acquireRaw(c *gin.Context) (release func(), busy *serverutil.Response) {
	sem := r.deps.IOSemaphore.For(iosemutil.Raw)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		slog.Warn("photos: RAW IO semaphore timed out", "available", sem.Available(), "cap", sem.Cap())
		c.Header("Retry-After", "5")
		return nil, serverutil.NewResponse().WithStatusCode(http.StatusServiceUnavailable).
			WithError(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

func (r *router) getRawDevelop(c *gin.Context) *serverutil.Response {
	serial, relPath := c.Query("serial"), c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, serial, relPath); resp != nil {
		return resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	state, err := r.deps.PhotoEdits.ReadRawDevelop(c.Request.Context(), fsys, relPath)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(rawDevelopStateResponse{
		Recipe:    state.Recipe,
		HasRecipe: state.HasRecipe,
		Decoder:   RawDevelopDecoderName(),
	})
}

func (r *router) saveRawDevelopRecipe(c *gin.Context) *serverutil.Response {
	var req saveRawDevelopRecipeRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Recipe.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	_, _, refused := r.checkEditAccess(c, req.Serial, req.RelPath, editModeReplace, "")
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	state, err := r.deps.PhotoEdits.WriteRawDevelop(
		c.Request.Context(), fsys, r.deps.EventBus, req.Serial, req.RelPath, req.Recipe,
	)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(saveRawDevelopRecipeResponse(state))
}

func (r *router) previewRawDevelop(c *gin.Context) *serverutil.Response {
	var req previewRawDevelopRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Recipe.Validate(); err != nil {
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
	release, busy := r.acquireRaw(c)
	if busy != nil {
		return busy
	}
	// A preview is bounded to MaxPreviewSide on its long side (~1 MiB JPEG),
	// so buffering it lets errors answer cleanly before writing any image bytes.
	var out bytes.Buffer
	res, err := DevelopRawPreview(DevelopRawPreviewParams{
		Ctx:     c.Request.Context(),
		FS:      fsys,
		RelPath: req.RelPath,
		Recipe:  req.Recipe,
		MaxSide: req.MaxSide,
		Dest:    &out,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Header("X-Quark-Raw-Source", res.Source)
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}

func (r *router) autoRawDevelop(c *gin.Context) *serverutil.Response {
	var req autoRawDevelopRequest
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
	release, busy := r.acquireRaw(c)
	if busy != nil {
		return busy
	}
	res, err := AutoRawDevelop(AutoRawDevelopParams{
		Ctx:     c.Request.Context(),
		FS:      fsys,
		RelPath: req.RelPath,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(autoRawDevelopResponse(res))
}

func (r *router) exportRawDevelop(c *gin.Context) *serverutil.Response {
	var req exportRawDevelopRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Recipe.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, editModeCopy, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireRaw(c)
	if busy != nil {
		return busy
	}
	res, err := DevelopRawExport(DevelopRawExportParams{
		Ctx:     c.Request.Context(),
		FS:      fsys,
		Bus:     r.deps.EventBus,
		Serial:  req.Serial,
		Store:   r.deps.PhotoEdits,
		RelPath: req.RelPath,
		DestDir: req.DestDir,
		Recipe:  req.Recipe,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(res.Path)
	r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	return serverutil.Ok().WithData(exportRawDevelopResponse{
		RelPath: saved,
		Source:  res.Source,
	})
}
