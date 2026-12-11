package v0_access

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listPrincipals godoc
// @Summary List who a file or folder can be shared with
// @Description Returns every active account by username and every group, the built-in everyone group first. Any signed-in account may ask, so each account carries only its id and username.
// @Tags access
// @Produce json
// @Success 200 {object} accessutil.ListPrincipalsResult
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /access/principals [get]
func (r *router) listPrincipals(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	result, err := accessutil.ListPrincipals(accessutil.ListPrincipalsParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
