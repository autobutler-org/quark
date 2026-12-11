package v0_vault

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

// listVaultItems godoc
// @Summary List the caller's vault items
// @Description Returns every item of the caller's vault, entries and folders alike, oldest first, as stored: ciphertext and nonce in base64 and the client's formatVersion. What an item is lives inside its ciphertext. An account with no vault gets an empty list.
// @Tags vault
// @Produce json
// @Success 200 {array} vaultutil.Item
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /vault/items [get]
func (r *router) listVaultItems(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := vaultutil.ListItems(vaultutil.ListItemsParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID})
	if err != nil {
		return vaultError(err)
	}
	return serverutil.Ok().WithData(result.Items)
}
