package v0_vault

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

func (r *router) updateVaultItem(c *gin.Context) *serverutil.Response {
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
	var body vaultutil.ItemFields
	if failed := bindBody(c, vaultutil.MaxItemRequestBytes, &body, vaultutil.ErrInvalidItem); failed != nil {
		return failed
	}
	result, err := vaultutil.UpdateItem(vaultutil.UpdateItemParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, ID: id, Fields: body})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: id})
	return serverutil.Ok().WithData(result.Item)
}
