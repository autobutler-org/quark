package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createDownloadToken(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")

	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(errors.New("authentication required"))
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrFileNotFound)
	}
	view, resp := r.gateServable(c, serial, filePath)
	if resp != nil {
		return resp
	}

	result, err := r.deps.DownloadTokens.IssueToken(downloadutil.IssueTokenParams{
		Username: username,
		UserID:   access.Principal().UserID,
		FilePath: filePath,
		Serial:   serial,
		// A folder's zip, fetched later with this token, serves the caller's
		// private photos only if their collection is open now.
		PrivateUnlocked: view.Unlocked(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(createDownloadTokenResponse{
		Token:     result.Token,
		ExpiresAt: result.ExpiresAt.UTC(),
	})
}
