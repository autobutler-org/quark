package v0_files

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// createDownloadToken godoc
// @Summary Issue a download token
// @Description Issues a token that authenticates one download by GET /files/download (or /files/download-archive-file, where filePath is the archive) of the same filePath and serial, passed as the downloadToken query parameter. A browser link cannot send an Authorization header; this lets the web client hand the download to the browser, which streams it to disk. The token is good for one download: the first request, then retries of an interrupted one, resuming with a Range header or starting over without one, until the file is delivered or 10 minutes pass with no request. A folder is zipped on the fly and cannot be resumed. The token runs as the caller, makes the response an attachment, and expires unused after about a minute. Needs read access on the path.
// @Tags files
// @Produce json
// @Param filePath query string true "File path the token is for"
// @Param serial query string false "Device serial number the token is for"
// @Success 200 {object} createDownloadTokenResponse "OK"
// @Failure 401 {object} serverutil.Response "Unauthorized"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/download-token [post]
func createDownloadToken(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(errors.New("authentication required"))
	}
	access, resp := loadAccess(c, deps)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(errNoAccess)
	}
	view, resp := gateServable(c, deps, serial, filePath)
	if resp != nil {
		return resp
	}

	result, err := deps.DownloadTokens().IssueToken(downloadutil.IssueTokenParams{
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

var createDownloadTokenRoute = serverutil.ApiRoute(
	"POST", "/files/download-token", createDownloadToken,
)
