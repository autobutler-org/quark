package v0_files

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/zipselectionutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createSelectionDownloadToken(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(errors.New("authentication required"))
	}
	var request selectionRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSelectionBody)
	if err := c.ShouldBindJSON(&request); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if err := zipselectionutil.Validate(request.Paths); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	selection := zipselectionutil.SelectionKey(request.Paths)
	result, err := r.deps.DownloadTokens.IssueToken(downloadutil.IssueTokenParams{
		Username: username,
		UserID:   access.Principal().UserID,
		FilePath: selection,
		// The zip serves the caller's private photos only if their
		// collection is open now (#3499).
		PrivateUnlocked: view.Unlocked(),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(createSelectionDownloadTokenResponse{
		Token:     result.Token,
		ExpiresAt: result.ExpiresAt.UTC(),
		Selection: selection,
	})
}
