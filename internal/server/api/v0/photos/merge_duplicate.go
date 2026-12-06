package v0_photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// mergeDuplicate godoc
// @Summary Delete a duplicate copy, keeping what was done with it
// @Description Moves one copy of a duplicated photo to the trash after carrying its favorites, album memberships and rotation onto a copy that is kept (#4185). Every account's favorite and album membership is carried when that account can read the kept copy, and dropped otherwise; an album that held both copies holds the kept one once; the kept copy's own rotation wins. The carry and the trash happen in one transaction, so a failure leaves both copies and their rows as they were. Needs read access on the kept copy and write access on the deleted one.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body mergeDuplicateRequest true "The copy to keep and the copy to delete"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request: a missing or invalid path, or the same copy twice"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/duplicates/merge [post]
func mergeDuplicate(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req mergeDuplicateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !access.Check(req.Keep.DeviceSerial, req.Keep.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(errNoAccess)
	}
	deleted := access.Check(req.Delete.DeviceSerial, req.Delete.RelPath, accessutil.Write)
	if !deleted.Readable {
		return serverutil.NotFound(errNoAccess)
	}
	if !deleted.Allowed {
		return serverutil.Forbidden(errReadOnly)
	}

	_, err = fileutil.MergeDuplicate(fileutil.MergeDuplicateParams{
		Ctx:          c.Request.Context(),
		Registry:     deps.VFSRegistry(),
		EventBus:     deps.EventBus(),
		Database:     deps.Database(),
		KeepSerial:   req.Keep.DeviceSerial,
		KeepPath:     req.Keep.RelPath,
		DeleteSerial: req.Delete.DeviceSerial,
		DeletePath:   req.Delete.RelPath,
		TrashedBy:    access.Principal().UserID,
		ReadableBy: accessutil.AccountReads(accessutil.AccountReadsParams{
			Ctx:      c.Request.Context(),
			Database: deps.Database(),
			Storage:  deps.StorageService(),
		}),
	})
	var invalid *fileutil.InvalidRequestError
	var notFound *fileutil.NotFoundError
	switch {
	case err == nil:
		return serverutil.Ok()
	case errors.As(err, &invalid):
		return serverutil.BadRequest(err)
	case errors.As(err, &notFound):
		return serverutil.NotFound(err)
	default:
		return serverutil.InternalServerError(err)
	}
}

var mergeDuplicateRoute = serverutil.ApiRoute("POST", "/photos/duplicates/merge", mergeDuplicate)
