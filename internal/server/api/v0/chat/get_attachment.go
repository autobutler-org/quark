package v0_chat

import (
	"net/http"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getAttachment(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	opened, err := chatutil.OpenAttachment(chatutil.OpenAttachmentParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal,
		ChannelID: id, ID: c.Param("attachmentId"), DataDir: storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	defer opened.File.Close()
	c.Header("Content-Type", "application/octet-stream")
	c.Header("Accept-Ranges", "bytes")
	c.Header("Cache-Control", "private, no-store")
	http.ServeContent(c.Writer, c.Request, "attachment.bin", time.Time{}, opened.File)
	return nil
}
