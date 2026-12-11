package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"

	"github.com/gin-gonic/gin"
)

// createUploadSession godoc
// @Summary Open a resumable upload session
// @Description Reserve a session for one file; the bytes follow as chunks on PUT. Needs write access on the directory the file lands in. The session belongs to the caller: it is not found for anyone else. A name already in use is a 409 unless overwrite or keepBoth says what to do about it. An optional sha256, 64 lowercase hex characters, makes the last chunk verify the file before it lands.
// @Tags files
// @Accept json
// @Produce json
// @Param session body createUploadSessionRequest true "File the session will carry"
// @Success 200 {object} createUploadSessionResponse "OK"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "Conflict"
// @Failure 429 {object} serverutil.Response "Too Many Requests — too many sessions are open; finish or cancel one first"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/upload-session [post]
func (r *router) createUploadSession(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	var request createUploadSessionRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, request.Serial, request.RootDir, accessutil.Write, v0.ErrFileNotFound); resp != nil {
		return resp
	}

	result, err := store.CreateSession(uploadutil.CreateSessionParams{
		Ctx:         c.Request.Context(),
		Destination: r.uploadDestination(),
		RootDir:     request.RootDir,
		FileName:    request.FileName,
		TotalSize:   request.TotalSize,
		Serial:      request.Serial,
		Overwrite:   request.Overwrite,
		KeepBoth:    request.KeepBoth,
		SHA256:      request.SHA256,
		UserID:      access.Principal().UserID,
	})
	if err != nil {
		return uploadSessionError(c, err)
	}
	r.publishUploadSessionChanged(access.Principal().UserID, result.SessionID)
	return serverutil.Ok().WithData(createUploadSessionResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}
