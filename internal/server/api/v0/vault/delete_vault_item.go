package v0_vault

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteVaultItem(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := itemID(c)
	if failed != nil {
		return failed
	}
	if _, err := vaultutil.DeleteItem(vaultutil.DeleteItemParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, ID: id}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: id})
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
