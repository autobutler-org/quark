package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

func (r *router) putAttachment(c *gin.Context) *serverutil.Response {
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
	result, err := chatutil.PutAttachment(chatutil.PutAttachmentParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal,
		ChannelID: id, ID: c.Param("attachmentId"), DataDir: storageutil.GetDataDir(), Body: c.Request.Body,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result)
}
