package v0_vault

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/vault/key", r.getVaultKey),
		serverutil.ApiRoute("PUT", "/vault/key", r.createVaultKey, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("DELETE", "/vault", r.deleteVault, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("GET", "/vault/items", r.listVaultItems),
		serverutil.ApiRoute("POST", "/vault/items", r.createVaultItem),
		serverutil.ApiRoute("GET", "/vault/items/:id", r.getVaultItem),
		serverutil.ApiRoute("PUT", "/vault/items/:id", r.updateVaultItem),
		serverutil.ApiRoute("DELETE", "/vault/items/:id", r.deleteVaultItem),
	}, routeOps)
}

// createVaultKeyBody is what PUT /vault/key reads: the wrapped vault key and
// password, the caller's auth key, which re-confirms that the key is wrapped
// under the account's login password.
type createVaultKeyBody struct {
	vaultutil.Key
	// Password is the standard base64 auth key of the caller's login
	// password, as DELETE /auth/account and PUT /auth/recovery-key take it.
	Password string `json:"password"`
}

// deleteVaultBody is what DELETE /vault reads: password, the caller's auth
// key, which re-confirms that the account's own user is wiping its vault.
type deleteVaultBody struct {
	// Password is the standard base64 auth key of the caller's login
	// password, as PUT /vault/key takes it.
	Password string `json:"password"`
}
