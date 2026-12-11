package v0_files

import (
	"errors"
	"log/slog"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"

	"github.com/gin-gonic/gin"
)

// uploadSessionChunk godoc
// @Summary Send one chunk of a resumable upload
// @Description Append the chunk named by Content-Range; the last one commits the file, and the caller owns it if it is new. A commit that replaces a .qslide, .qsheet or .qdoc on the internal device first snapshots its old content into its version history. A session opened by someone else is not found. A 409 carrying X-Upload-Offset is a chunk out of step; one without it is a name already in use. A session opened with a sha256 hashes the staged file on the last chunk: a match completes and returns the hash, and a mismatch is a 422 that ends the session and writes nothing. A photo or video's client-rendered thumbnail goes to PUT /thumbnails/{filePath} once the last chunk answers with where the file landed.
// @Tags files
// @Accept octet-stream
// @Produce json
// @Param sessionId path string true "Upload session id"
// @Param Content-Range header string true "Byte range of this chunk, e.g. bytes 0-8388607/20971520"
// @Success 200 {object} uploadChunkResponse "OK"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "Conflict"
// @Failure 422 {object} serverutil.Response "Unprocessable Entity — the file did not match the session's sha256"
// @Security BearerAuth
// @Router /files/upload-session/{sessionId} [put]
func (r *router) uploadSessionChunk(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	chunk, err := uploadutil.ParseContentRange(c.GetHeader("Content-Range"))
	if err != nil {
		return uploadSessionError(c, err)
	}

	sessionID, userID := c.Param(sessionIDParam), v0.OptionalCallerID(c)
	result, err := store.WriteChunk(uploadutil.WriteChunkParams{
		Ctx:         c.Request.Context(),
		Destination: r.uploadDestination(),
		SessionID:   sessionID,
		UserID:      userID,
		Range:       chunk,
		Body:        c.Request.Body,
		// A save that arrives in chunks snapshots what it replaces too (#2992).
		BeforeOverwrite: r.beforeSave(c, ""),
	})
	// A failed commit may have ended the session, so a failure is news too;
	// a session that is not found has nothing new to say.
	if (err != nil && !errors.Is(err, uploadutil.ErrSessionNotFound)) || result.Complete || result.ProgressDue {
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
	return serverutil.Ok().WithData(uploadChunkResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		Complete:  result.Complete,
		Path:      result.Path,
		SHA256:    result.SHA256,
	})
}
