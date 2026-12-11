package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"

	"github.com/gin-gonic/gin"
)

// deleteUploadSession godoc
// @Summary Abandon a resumable upload session
// @Description Drops the session and the bytes staged for it
// @Tags files
// @Produce json
// @Param sessionId path string true "Upload session id"
// @Success 200 {object} serverutil.Response "OK"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Security BearerAuth
// @Router /files/upload-session/{sessionId} [delete]
func (r *router) deleteUploadSession(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	sessionID, userID := c.Param(sessionIDParam), v0.OptionalCallerID(c)
	if _, err := store.DeleteSession(uploadutil.DeleteSessionParams{
		SessionID: sessionID,
		UserID:    userID,
	}); err != nil {
		return uploadSessionError(c, err)
	}
	r.publishUploadSessionChanged(userID, sessionID)
	return serverutil.Ok()
}
