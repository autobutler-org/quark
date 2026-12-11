package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getUploadSession(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	result, err := store.DescribeSession(uploadutil.DescribeSessionParams{
		SessionID: c.Param(sessionIDParam),
		UserID:    v0.OptionalCallerID(c),
	})
	if err != nil {
		return uploadSessionError(c, err)
	}
	return serverutil.Ok().WithData(uploadSessionStatusResponse{
		SessionID: result.SessionID,
		Offset:    result.Offset,
		TotalSize: result.TotalSize,
		FileName:  result.FileName,
		RootDir:   result.RootDir,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}
