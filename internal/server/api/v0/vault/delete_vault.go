package v0_vault

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteVault(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	var body deleteVaultBody
	if failed := bindBody(c, maxDeleteVaultRequestBytes, &body, errPasswordRequired); failed != nil {
		return failed
	}
	// Nothing goes before this: the wipe cannot be undone.
	if failed := r.reconfirm(c, body.Password); failed != nil {
		return failed
	}
	if _, err := vaultutil.DeleteVault(vaultutil.DeleteVaultParams{Ctx: c.Request.Context(), Database: r.deps.Database, UserID: principal.UserID}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID})
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// maxDeleteVaultRequestBytes bounds DELETE /vault's body, which holds only
// an auth key.
const maxDeleteVaultRequestBytes = 1 << 10

// errPasswordRequired is the 400 a DELETE /vault body that is not JSON gets.
var errPasswordRequired = errors.New("password is required")
