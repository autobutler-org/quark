package v0_vault

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createVaultItem(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	var body vaultutil.ItemFields
	if failed := bindBody(c, vaultutil.MaxItemRequestBytes, &body, vaultutil.ErrInvalidItem); failed != nil {
		return failed
	}
	result, err := vaultutil.CreateItem(vaultutil.CreateItemParams{Ctx: c.Request.Context(), Database: r.deps.Database, UserID: principal.UserID, Fields: body})
	if errors.Is(err, vaultutil.ErrKeyNotFound) {
		return serverutil.Conflict(err)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: result.Item.ID})
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result.Item)
}
