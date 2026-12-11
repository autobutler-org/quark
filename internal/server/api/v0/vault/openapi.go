package v0_vault

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"
)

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
		Description: "Returns every item of the caller's vault, entries and folders alike, oldest first, as stored: ciphertext and nonce in base64 and the client's formatVersion. What an item is lives inside its ciphertext. An account with no vault gets an empty list.",
		Tags:        []string{"vault"},
		Response:    []vaultutil.Item{},
		Errors:      []int{401, 500},
	},
	"POST /vault/items": {
		Summary:         "Add an item to the caller's vault",
		Description:     "Stores a new item, an entry or a folder, encrypted on the client under the caller's vault key: a non-empty ciphertext, a nonce of at most 64 bytes, both base64, and formatVersion, the client's plaintext layout version, at least 1. The body is at most 1 MiB. The caller must have set its vault up with PUT /vault/key first, or gets 409. Publishes vault_changed with the new item's id to the caller's sessions.",
		Tags:            []string{"vault"},
		Request:         vaultutil.ItemFields{},
		RequestRequired: true,
		RequestDesc:     "The encrypted item",
		ResponseStatus:  201,
		Response:        vaultutil.Item{},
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
		Description: "Returns one item of the caller's vault as stored. Another account's item id, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"vault"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Item id"},
		},
		Response: vaultutil.Item{},
		Errors:   []int{401, 404, 500},
	},
	"PUT /vault/items/{id}": {
		Summary:     "Replace one of the caller's vault items",
		Description: "Replaces an item's ciphertext, nonce and formatVersion, with the body POST /vault/items takes, at most 1 MiB. Another account's item id, or one that names nothing, is a 404, for an admin too, and changes nothing. Publishes vault_changed with the item's id to the caller's sessions.",
		Tags:        []string{"vault"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Item id"},
		},
		Request:         vaultutil.ItemFields{},
		RequestRequired: true,
		RequestDesc:     "The re-encrypted item",
		Response:        vaultutil.Item{},
		Errors:          []int{400, 401, 404, 413, 500},
	},
	"GET /vault/key": {
		Summary:     "Get the caller's wrapped vault key",
		Description: "Returns the caller's vault key, wrapped on the client under the login password and, when present, the recovery phrase. Byte fields are base64 and kdfParams is the client's own object. The Quark never opens it. 404 means the caller has no vault yet and the client should set one up with PUT /vault/key.",
		Tags:        []string{"vault"},
		Response:    vaultutil.Key{},
		Errors:      []int{401, 404, 500},
	},
	"PUT /vault/key": {
		Summary:         "Set up the caller's vault",
		Description:     "Re-confirms the caller with password, which carries the auth key of the login password, exactly as PUT /auth/recovery-key takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is written. The vault key's password wrap is opened, and re-wrapped on every password change, with the login password, so a vault wrapped under any other password would be lost at the next change. Then stores the caller's first vault key, a random key the client made and wrapped under the login password (wrappedByPassword, at most 512 bytes, with its 16-byte Argon2id salt saltPw) and optionally the recovery phrase (wrappedByPhrase and saltRp, both or neither), with the client's kdfParams object. Byte fields are base64 and the body is at most 8 KiB. The key is never replaced here: an account that already has one gets 409, and its wraps change only beside the credential that wraps them, through vaultKey on PUT /auth/password, PUT /auth/recovery-key and POST /auth/recover. Publishes vault_changed to the caller's sessions. Shares the sign-in rate limit.",
		Tags:            []string{"vault"},
		Request:         createVaultKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key and the wrapped vault key; createdAt and updatedAt are ignored",
		ResponseStatus:  201,
		Response:        vaultutil.Key{},
		Errors:          []int{400, 401, 403, 409, 413, 426, 429, 500},
	},
}
