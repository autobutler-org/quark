package v0_files

import (
	"encoding/json"
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/zipselectionutil"

	"github.com/gin-gonic/gin"
)

func (r *router) downloadSelection(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSelectionBody)
	var paths []zipselectionutil.Path
	if err := json.Unmarshal([]byte(c.PostForm("paths")), &paths); err != nil {
		return serverutil.BadRequest(errors.New("paths must be a JSON array of files"))
	}
	if err := zipselectionutil.Validate(paths); err != nil {
		return serverutil.BadRequest(err)
	}
	// The token was spent on the selection named in filePath; these have to
	// be the paths it was issued for.
	if viaToken, _ := ctxutil.Get[bool](c, "downloadToken"); viaToken && zipselectionutil.SelectionKey(paths) != c.Query("filePath") {
		return serverutil.Unauthorized(errors.New("the download token is for another selection"))
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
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
	if _, err := zipselectionutil.ZipSelection(zipselectionutil.ZipSelectionParams{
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
