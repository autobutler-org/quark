package vault

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"strconv"
)

// Deps holds the dependencies required by the vault router.
type Deps struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
}

// NewRouter returns every vault route. Mount it in the signed-in group.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"DELETE /vault": {
		Summary:         "Delete the caller's vault",
		Description:     "Re-confirms the caller with password, which carries the auth key of the login password, exactly as PUT /vault/key takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is deleted, so a session alone cannot wipe a vault (#3615). The body is at most 1 KiB. Then deletes every item of the caller's vault and its vault key in one transaction, so an account locked out of its vault, having lost both its password and its recovery phrase, can start over with PUT /vault/key. An account with no vault gets 204 too. Publishes vault_changed to the caller's sessions. Shares the sign-in rate limit.",
		Tags:            []string{"vault"},
		Request:         deleteVaultBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 403, 413, 426, 429, 500},
	},
	"GET /vault/items": {
		Summary:     "List the caller's vault items",
		Description: "Returns every item of the caller's vault, entries and folders alike, oldest first, as stored: ciphertext and nonce in base64 and the client's formatVersion. What an item is lives inside its ciphertext. An account with no vault gets an empty list. Each item is whole, so a client that decrypts the list has every entry's full url and passkey metadata and needs no per-item fetch or plaintext rpId query parameter. Plaintext layout 1 is a JSON object: kind (entry, the default, or folder), name, url, username, password, notes, totpSecret, customFields, folderId, matchMode (URL match detection: baseDomain, host, origin, startsWith or never; missing or unknown reads as baseDomain, #3207), and an optional passkey object (#3206) for passkey-only or combined login+passkey entries. The passkey object holds rpId (required relying party ID, e.g. example.com), rpName (optional), credentialId (required base64url without padding), userHandle (required base64url without padding), userName (optional), userDisplayName (optional), privateKey (required base64url PKCS#8 DER private key), algorithm (required COSE algorithm ID, e.g. -7 ES256, -8 EdDSA, -257 RS256), signCount (integer, default 0; synced passkeys SHOULD keep signCount at 0 per WebAuthn Level 2/3 to avoid cross-device counter desync, while clients that increment it can send If-Match on PUT /vault/items/{id}), createdAt (required RFC 3339 UTC timestamp), backupEligible (boolean, default true), and backupState (boolean, default true). Clients filter by rpId locally after decryption so the Quark never sees item kinds, relying parties, or private keys.",
		Tags:        []string{"vault"},
		Response:    []Item{},
		Errors:      []int{401, 500},
	},
	"POST /vault/items": {
		Summary:         "Add an item to the caller's vault",
		Description:     "Stores a new item, an entry (password, passkey, or combined login+passkey) or a folder, encrypted on the client under the caller's vault key: a non-empty ciphertext, a nonce of at most 64 bytes, both base64, and formatVersion, the client's plaintext layout version, at least 1. An optional positive id below 2^53 may be supplied; otherwise the Quark assigns a random per-account safe integer id (#3617). The body is at most 1 MiB. The caller must have set its vault up with PUT /vault/key first, or gets 409. Returns the stored item with a strong ETag response header representing its revision for optimistic concurrency on PUT /vault/items/{id}. Publishes vault_changed with the new item's id to the caller's sessions.",
		Tags:            []string{"vault"},
		Request:         createVaultItemBody{},
		RequestRequired: true,
		RequestDesc:     "The encrypted item",
		ResponseStatus:  201,
		Response:        Item{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"GET /vault/state": {
		Summary:     "Get the caller's vault state and manifest",
		Description: "Reads the caller's opaque authenticated manifest, its plaintext compare-and-swap counter, and every stored vault item in one snapshot transaction (#3617, #3703). Returns 404 when the account has no vault yet.",
		Tags:        []string{"vault"},
		Response:    State{},
		Errors:      []int{401, 404, 500},
	},
	"POST /vault/commit": {
		Summary:         "Atomically commit vault item changes and a new manifest",
		Description:     "Applies item puts and deletes together with a new authenticated manifest in one transaction guarded by expectedCounter compare-and-swap (#3617, #3703). Returns 409 with the current counter when another device committed first, or 409 when the account has no vault yet. Publishes one vault_changed event to the caller's sessions.",
		Tags:            []string{"vault"},
		Request:         CommitRequest{},
		RequestRequired: true,
		RequestDesc:     "The expected counter, new manifest, and item puts/deletes",
		Response:        CommitResult{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"DELETE /vault/items/{id}": {
		Summary:     "Delete one of the caller's vault items",
		Description: "Deletes one item of the caller's vault. Another account's item id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes vault_changed with the item's id to the caller's sessions.",
		Tags:        []string{"vault"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Item id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"GET /vault/items/{id}": {
		Summary:     "Get one of the caller's vault items",
		Description: "Returns one item of the caller's vault as stored along with a strong ETag response header representing its current revision. Clients performing compare-and-set updates (such as incrementing a passkey signCount) pass this ETag back in If-Match on PUT /vault/items/{id}. Another account's item id, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"vault"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Item id"},
		},
		Response: Item{},
		Errors:   []int{401, 404, 500},
	},
	"PUT /vault/items/{id}": {
		Summary:     "Replace one of the caller's vault items",
		Description: "Replaces an item's ciphertext, nonce and formatVersion, with the body POST /vault/items takes, at most 1 MiB, and returns the updated item with a new strong ETag response header. When If-Match is supplied, the server checks the stored item's current ETag atomically under a row lock and returns 412 Precondition Failed without modifying ciphertext if another write landed first; omitting If-Match replaces unconditionally for backward compatibility. Synced passkeys SHOULD keep signCount at 0 per WebAuthn Level 2/3, while clients that increment signCount can use If-Match compare-and-set and retry on 412. Another account's item id, or one that names nothing, is a 404, for an admin too, and changes nothing. Publishes vault_changed with the item's id to the caller's sessions.",
		Tags:        []string{"vault"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Item id"},
			{Name: "If-Match", In: "header", Type: "string", Required: false, Description: "Optional strong ETag from GET, POST, or a prior PUT; returns 412 if the item changed concurrently"},
		},
		Request:         ItemFields{},
		RequestRequired: true,
		RequestDesc:     "The re-encrypted item",
		Response:        Item{},
		Errors:          []int{400, 401, 404, 412, 413, 500},
	},
	"GET /vault/key": {
		Summary:     "Get the caller's wrapped vault key",
		Description: "Returns the caller's vault key, wrapped on the client under the login password and, when present, the recovery phrase. Byte fields are base64 and kdfParams is the client's own object. The Quark never opens it. 404 means the caller has no vault yet and the client should set one up with PUT /vault/key.",
		Tags:        []string{"vault"},
		Response:    Key{},
		Errors:      []int{401, 404, 500},
	},
	"PUT /vault/key": {
		Summary:         "Set up the caller's vault",
		Description:     "Re-confirms the caller with password, which carries the auth key of the login password, exactly as PUT /auth/recovery-key takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is written. Optional recoveryKey, when sent alongside a phrase wrap, is checked against the account's stored recovery key (400 malformed, 403 invalid recovery phrase if wrong or the account has no recovery key) before anything is written (#3530). The vault key's password wrap is opened, and re-wrapped on every password change, with the login password, so a vault wrapped under any other password would be lost at the next change. Then stores the caller's first vault key, a random key the client made and wrapped under the login password (wrappedByPassword, at most 512 bytes, with its 16-byte Argon2id salt saltPw) and optionally the recovery phrase (wrappedByPhrase and saltRp, both or neither), with the client's kdfParams object. Byte fields are base64 and the body is at most 8 KiB. The key is never replaced here: an account that already has one gets 409, and its wraps change only beside the credential that wraps them, through vaultKey on PUT /auth/password, PUT /auth/recovery-key and POST /auth/recover. Publishes vault_changed to the caller's sessions. Shares the sign-in rate limit.",
		Tags:            []string{"vault"},
		Request:         createVaultKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key, optional recovery key, and the wrapped vault key; createdAt and updatedAt are ignored",
		ResponseStatus:  201,
		Response:        Key{},
		Errors:          []int{400, 401, 403, 409, 413, 426, 429, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/vault/key", r.getVaultKey),
		serverutil.ApiRoute("PUT", "/vault/key", r.createVaultKey, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("DELETE", "/vault", r.deleteVault, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("GET", "/vault/state", r.getVaultState),
		serverutil.ApiRoute("POST", "/vault/commit", r.commitVault),
		serverutil.ApiRoute("GET", "/vault/items", r.listVaultItems),
		serverutil.ApiRoute("POST", "/vault/items", r.createVaultItem),
		serverutil.ApiRoute("GET", "/vault/items/:id", r.getVaultItem),
		serverutil.ApiRoute("PUT", "/vault/items/:id", r.updateVaultItem),
		serverutil.ApiRoute("DELETE", "/vault/items/:id", r.deleteVaultItem),
	}, routeOps)
}

// createVaultItemBody is what POST /vault/items reads: encrypted item fields
// plus an optional positive safe-integer id (#3617, #3703).
type createVaultItemBody struct {
	ID *int64 `json:"id,omitempty"`
	ItemFields
}

// createVaultKeyBody is what PUT /vault/key reads: the wrapped vault key and
// password, the caller's auth key, which re-confirms that the key is wrapped
// under the account's login password.
type createVaultKeyBody struct {
	Key
	// Password is the standard base64 auth key of the caller's login
	// password, as DELETE /auth/account and PUT /auth/recovery-key take it.
	Password string `json:"password"`
	// RecoveryKey, when present, is checked against the account's stored
	// recovery key before storing a phrase-wrapped vault key (#3530).
	RecoveryKey string `json:"recoveryKey,omitempty"`
}

// deleteVaultBody is what DELETE /vault reads: password, the caller's auth
// key, which re-confirms that the account's own user is wiping its vault.
type deleteVaultBody struct {
	// Password is the standard base64 auth key of the caller's login
	// password, as PUT /vault/key takes it.
	Password string `json:"password"`
}

// errBodyTooLarge is the 413 a body over its limit gets.
var errBodyTooLarge = errors.New("request body is too large")

// reconfirm checks that password is the auth key of the caller's login
// password, so a session alone neither sets up nor wipes a vault. A wrong or
// empty key is a 403 and a raw password a 426; nil means it matched.
func (r *router) reconfirm(c *gin.Context, password string) *serverutil.Response {
	username, _ := ctxutil.Get[string](c, "username")
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: password,
	})
	switch {
	case err == nil:
		return nil
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	default:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}
}

// itemID reads the :id path parameter. One that isn't a positive integer
// names no item.
func itemID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrItemNotFound)
	}
	return id, nil
}

// bindBody decodes a JSON body of at most limit bytes into out. A body over
// the limit is a 413 and any other malformed body a 400 with invalid.
func bindBody(c *gin.Context, limit int64, out any, invalid error) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, limit)
	err := c.ShouldBindJSON(out)
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
	}
	if err != nil {
		return serverutil.BadRequest(invalid)
	}
	return nil
}
