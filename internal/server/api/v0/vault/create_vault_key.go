package v0_vault

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createVaultKey(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	var body createVaultKeyBody
	if failed := bindBody(c, vaultutil.MaxKeyRequestBytes, &body, vaultutil.ErrInvalidKey); failed != nil {
		return failed
	}
	if err := vaultutil.ValidateKey(body.Key); err != nil {
		return serverutil.ErrorResponse(err)
	}
	// Checked before anything is written: a key wrapped under anything but the
	// login password would not open after the next password change.
	if failed := r.reconfirm(c, body.Password); failed != nil {
		return failed
	}
	result, err := vaultutil.CreateKey(vaultutil.CreateKeyParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, Key: body.Key})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID})
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result.Key)
}
