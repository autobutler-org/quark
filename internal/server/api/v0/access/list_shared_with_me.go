package v0_access

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listSharedWithMe godoc
// @Summary List what has been shared with you
// @Description Returns the root of each ad-hoc share the signed-in account holds, with the account or group that owns it, for the file browser's Shared with me shortcut. Left out are their own home and its contents, which My files opens; every group folder and its contents, which Groups opens; the users and groups folders themselves; the device root; the trash; and a grant inside another grant. An admin bypasses the access table, so their answer is empty and they reach everything through All files.
// @Tags access
// @Produce json
// @Success 200 {object} accessutil.ListSharedWithMeResult
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /access/mine [get]
func (r *router) listSharedWithMe(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	username, _ := ctxutil.Get[string](c, "username")

	result, err := accessutil.ListSharedWithMe(accessutil.ListSharedWithMeParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Access:   access,
		Username: username,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
