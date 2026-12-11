package v0_versions

import (
	"mime"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getVersionContent(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.Open(fileversionutil.OpenParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
		ID:   c.Param("id"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() { _ = res.Reader.Close() }()
	contentType := mime.TypeByExtension(path.Ext(p))
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	c.DataFromReader(http.StatusOK, res.Version.Size, contentType, res.Reader, map[string]string{
		"Content-Disposition": mime.FormatMediaType("attachment", map[string]string{"filename": path.Base(p)}),
	})
	return nil
}
