package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// uploadGrants godoc
// @Summary Upload key grants for other members
// @Description Stores up to 256 grants, each a version of the channel key the caller holds, sealed (80 bytes) to a member with published chat keys and signed (64 bytes) by the caller, base64. The Quark verifies each signature against the caller's published signing key before storing anything. The first grant for a member and version wins: a later one is ignored and the stored one returned. Publishes chat_key_granted to the recipients.
// @Tags chat
// @Accept json
// @Produce json
// @Param id path int true "Channel id"
// @Param body body uploadGrantsBody true "The grants"
// @Success 200 {object} chatutil.UploadGrantsResult
// @Failure 400 {object} serverutil.Response "a malformed grant, a signature that doesn't verify, or one for someone who isn't a member with chat keys"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller holds no grant for that version"
// @Failure 404 {object} serverutil.Response "no such channel, the caller isn't a member, or has no chat keys"
// @Failure 429 {object} serverutil.Response "the caller sent too many of these in a short time; the limit is per account"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id}/keys/grants [post]
func (r *router) uploadGrants(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "grants"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxGrantsRequestBytes)
	var body uploadGrantsBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidGrant)
	}
	result, err := chatutil.UploadGrants(chatutil.UploadGrantsParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		Grants:    body.Grants,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}
