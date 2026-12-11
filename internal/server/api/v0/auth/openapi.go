package v0_auth

import (
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/vaultutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"DELETE /auth/account": {
		Summary:     "Delete account data (factory reset)",
		Description: "Deletes the selected aspects and logs the caller out everywhere. Pass account=true to delete only the caller's own account, which is what App Store Guideline 5.1.1(v) requires; the other aspects are a factory reset of the appliance. All four are opt-in and a request selecting none is rejected, so a truncated call cannot destroy anything. The JSON body's password field must carry the caller's own auth key, which is checked before anything is deleted; a raw password, which only an app from before auth keys sends, is refused with 426 (#2430); it travels in the body rather than the URL so it never reaches an access or proxy log. Attempts share the per-IP limit of the sign-in endpoints, so this endpoint cannot be used to guess the password. A reset of the database, files or devices holds the database write lock while it drops and re-migrates, so another instance serving the same install never sees it half done, and then every instance, this one included, restarts within a few seconds: expect requests to fail briefly after a 200. Repeat calls are idempotent while the account exists. External device data is reached only when devices=true; a drive that is not attached at reset time keeps its data. Deleting the last account returns the appliance to first-boot setup by design. Aspects are independent: deleting the account or the database does NOT delete stored files, and files left behind are readable by whoever sets the appliance up next \u2014 the response reports filesRetained=true whenever that happens, so pass files=true as well to erase the data itself.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "account", In: "query", Type: "boolean", Description: "Delete the caller's own account (users row). Does NOT delete stored files unless files=true is also passed; files left behind stay readable by whoever sets the appliance up next."},
			{Name: "database", In: "query", Type: "boolean", Description: "Delete the appliance database (quark.db). Does NOT delete stored files unless files=true is also passed; files left behind stay readable by whoever sets the appliance up next."},
			{Name: "files", In: "query", Type: "boolean", Description: "Delete stored files under the data directory"},
			{Name: "devices", In: "query", Type: "boolean", Description: "Delete the Quark data directory on attached external devices"},
		},
		Request:         deleteAccountBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's own auth key, in the password field",
		Response: struct {
			Deleted struct {
				Account  bool `json:"account"`
				Database bool `json:"database"`
				Files    bool `json:"files"`
				Devices  bool `json:"devices"`
			} `json:"deleted"`
			FilesRetained bool `json:"filesRetained"`
		}{},
		Errors: []int{400, 401, 403, 409, 426, 429, 500},
	},
	"POST /auth/login": {
		Summary:         "Login",
		Description:     "Authenticates with {username, authKey} and returns a session token. authKey is the standard base64 of the 32-byte key the client derived from the password and the salt GET /auth/salt returned. {username, password, authKey} is the one-time upgrade of an account GET /auth/salt calls legacy: the password is checked against the stored one, and the key, its salt and a cleared password hash are stored in one write, so the password never signs in again; a failed write refuses the sign-in with 500. An account that already has an auth key is checked by the key, and the password beside it is ignored. A body carrying password with no authKey, which only an app from before auth keys sends, is refused with 426 before anything is checked (#2430). legacyRecovery is true for an account that has no recovery key yet, such as one an admin created: the client generates a phrase and sends its key to PUT /auth/recovery-key. A pending or disabled account with the right key gets 403 with its status, so the app can tell it from a wrong password. Repeated failures lock out the client address, the account at that address, or the account from new addresses for a while: the answer is 429 with Retry-After in seconds, whether or not the username exists.",
		Tags:            []string{"auth"},
		Request:         credentialsBody{},
		RequestRequired: true,
		RequestDesc:     "The username, the authKey, and for the upgrade the password",
		Response:        loginResponse{},
		Errors:          []int{400, 401, 403, 426, 429, 500, 503},
	},
	"POST /auth/logout": {
		Summary:     "Logout",
		Description: "Invalidates the session the request carries, as a bearer token, the session cookie, or both, and clears the cookie",
		Tags:        []string{"auth"},
		Response:    map[string]any{},
	},
	"PUT /auth/password": {
		Summary:         "Change the caller's password",
		Description:     "Re-confirms the caller with password, which carries the auth key of the password the account has now, exactly as PUT /auth/recovery-key takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is written. Then replaces the account's auth key with newAuthKey, the standard base64 of the 32-byte key the client derived from the new password and the salt GET /auth/salt returned (#3022). chatKeys, when sent, replaces the account's chat identity in the same transaction, re-wrapped under the new password, exactly as /auth/recover stores it, and vaultKey likewise replaces the wraps of the account's vault key (storing it as the first when the account has none) and publishes vault_changed to the account's sessions; nothing changes if any part fails. Every other session of the account is signed out in the same transaction; this one stays signed in. Shares the sign-in rate limit, and the body is at most 8 KiB.",
		Tags:            []string{"auth"},
		Request:         changePasswordBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key, the new password's auth key and optionally the re-wrapped chat keys and vault key",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 403, 426, 429, 500},
	},
	"POST /auth/recover": {
		Summary:         "Recover account",
		Description:     "Resets the named account's password using its recoveryKey, the standard base64 of the 32-byte key the client derived from the phrase and the salt GET /auth/salt returned. A wrong key, an unknown username and an account with no recovery key all read as a wrong phrase. newAuthKey, the standard base64 of the 32-byte key the client derived from the new password and the same salt, replaces the account's auth key and clears its password hash. An account GET /auth/salt calls legacyRecovery recovers once with its raw recoveryPhrase in place of recoveryKey, beside newAuthKey and newRecoveryKey, the key of a phrase the client just generated, and optionally recoveryPhraseWords, how many words that phrase had (0 to 64, missing is 0, unknown): the reset stores both keys, the count and clears the phrase and password hashes. An account with a recovery key refuses every phrase as a wrong one. A recoveryPhrase without both new keys, or a newPassword, is what only an app from before auth keys sends, and is refused with 426 (#2430). chatKeys, when sent, replaces the account's chat identity in the same transaction: the client fetched it from /auth/recover/keys, opened it with the phrase and re-wrapped it under the new password (#2416). vaultKey, when sent, likewise replaces the wraps of the account's vault key in the same transaction, fetched from /auth/recover/vault-key and re-wrapped the same way (storing it as the first when the account has none), and publishes vault_changed to the account's sessions (#3459). The body is at most 8 KiB.",
		Tags:            []string{"auth"},
		Request:         recoverAccountBody{},
		RequestRequired: true,
		RequestDesc:     "The account, its recovery key or legacy phrase, the new keys, and optionally its re-wrapped chat keys and vault key",
		Response:        map[string]any{},
		Errors:          []int{400, 403, 426},
	},
	"POST /auth/recover/keys": {
		Summary:         "Fetch chat keys for account recovery",
		Description:     "The first step of recovering an account that has chat keys (#2416). Checks the recovery key exactly as /auth/recover does, changes nothing, and returns the account's wrapped chat identity so the client can open it with the phrase wrap key and send it back re-wrapped under the new password in /auth/recover. Needs no session and shares the sign-in rate limit. An unknown username or a wrong key reads as a wrong phrase. An account GET /auth/salt calls legacyRecovery may send its raw recoveryPhrase in place of recoveryKey, checked against the stored phrase, to fetch the wraps before its one legacy recovery; an account with a recovery key refuses every phrase as a wrong one (#2430).",
		Tags:            []string{"auth"},
		Request:         recoverChatKeysBody{},
		RequestRequired: true,
		RequestDesc:     "The account and its recovery key, or a legacy account's phrase",
		Response:        chatutil.Keys{},
		Errors:          []int{400, 403, 404, 429, 500},
	},
	"POST /auth/recover/vault-key": {
		Summary:         "Fetch the vault key for account recovery",
		Description:     "The vault's half of the first step of recovering an account (#3459), beside POST /auth/recover/keys for chat. Checks the recovery key exactly as /auth/recover does, changes nothing, and returns the account's wrapped vault key so the client can open it with the phrase wrap key and send it back re-wrapped under the new password as vaultKey in /auth/recover. Needs no session and shares the sign-in rate limit. An unknown username or a wrong key reads as a wrong phrase. A legacy account, one GET /auth/salt calls legacyRecovery, may send its raw recoveryPhrase in place of recoveryKey, as /auth/recover/keys takes it.",
		Tags:            []string{"auth"},
		Request:         recoverChatKeysBody{},
		RequestRequired: true,
		RequestDesc:     "The account and its recovery key, or a legacy account's phrase",
		Response:        vaultutil.Key{},
		Errors:          []int{400, 403, 404, 429, 500},
	},
	"PUT /auth/recovery-key": {
		Summary:         "Set the caller's recovery key",
		Description:     "Re-confirms the caller with password, which carries the auth key, exactly as DELETE /auth/account takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is written. Then gives the signed-in account the recovery key its client derived from a recovery phrase the client generated, (#2430). recoveryKey is the standard base64 of the 32-byte key derived from the phrase and the salt GET /auth/salt returned. recoveryPhraseWords, optional, is how many words that phrase had, between 0 and 64, stored with the key; missing is 0, unknown, which GET /auth/status reports as shortRecoveryPhrase (#3183). chatKeys, when sent, replaces the account's chat identity in the same transaction, re-wrapped under the new phrase, exactly as /auth/recover stores it, and vaultKey likewise replaces the wraps of the account's vault key (storing it as the first when the account has none) and publishes vault_changed to the account's sessions; nothing changes if any part fails. The client calls this after a sign-in whose response says legacyRecovery, such as the first sign-in of an account an admin created, and when GET /auth/status says shortRecoveryPhrase. Shares the sign-in rate limit, and the body is at most 8 KiB.",
		Tags:            []string{"auth"},
		Request:         setRecoveryKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key, the new recovery key and optionally the re-wrapped chat keys and vault key",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 403, 409, 426, 429, 500},
	},
	"POST /auth/request-account": {
		Summary:         "Request an account",
		Description:     "Creates a pending account that can sign in once an admin approves it. Needs no session and is rate-limited per IP. A pending request keeps its username taken until it is denied. The body carries authKey, the standard base64 of the 32-byte key the client derived from the password and the salt GET /auth/salt returned, and recoveryKey, the standard base64 of the 32-byte key the client derived from a recovery phrase it generated and the same salt; the Quark makes no phrase, and the response is an empty object. recoveryPhraseWords, optional, is how many words that phrase had, between 0 and 64; missing is 0, unknown, which GET /auth/status reports as shortRecoveryPhrase (#3183). Without recoveryKey the account cannot recover until a sign-in gives it one. A body carrying password, the raw password an app from before auth keys sends, is refused with 426 before anything is checked (#2430).",
		Tags:            []string{"auth"},
		Request:         newAccountBody{},
		RequestRequired: true,
		RequestDesc:     "The username, the authKey and the recoveryKey",
		ResponseStatus:  201,
		Response:        map[string]any{},
		Errors:          []int{400, 404, 409, 426, 429, 500},
	},
	"GET /auth/salt": {
		Summary:     "Get the salt for an auth key",
		Description: "Returns the salt a client derives the named account's auth key with, as the standard base64 of 16 bytes. Needs no session and is rate-limited per IP. A username with no account gets a salt too, the same one every time, so the answer does not say whether the account exists. legacy is true for an account that has no auth key yet: the client signs in once with the password beside the key, and the Quark moves the account to the key and forgets the password (#2430). legacyRecovery is true for an account that has no recovery key: the client gives it one at sign-in through PUT /auth/recovery-key, or recovers it once with the raw phrase and a new phrase's key. An unknown username reads false for both, like an account that has moved to keys.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "username", In: "query", Required: true, Description: "The account's username"},
		},
		Response: saltResponse{},
		Errors:   []int{400, 429, 500},
	},
	"DELETE /auth/sessions": {
		Summary:     "Revoke all other sessions (sign out everywhere else)",
		Description: "Deletes every session of the authenticated user except the one the request was authenticated with. A request authenticated without a session (HTTP Basic) has none to keep, so every session is deleted.",
		Tags:        []string{"auth"},
		Response: struct {
			Revoked bool `json:"revoked"`
		}{},
		Errors: []int{401, 500},
	},
	"GET /auth/sessions": {
		Summary:     "List active sessions",
		Description: "Returns all non-expired sessions for the authenticated user. Each session is identified by the SHA-256 hash of its token \u2014 pass this ID to DELETE /auth/sessions/{id} to revoke a specific session. The session the request was authenticated with has current=true.",
		Tags:        []string{"auth"},
		Response: struct {
			Sessions []authutil.SessionInfo `json:"sessions"`
		}{},
		Errors: []int{401, 500},
	},
	"DELETE /auth/sessions/{id}": {
		Summary:     "Revoke a session by ID",
		Description: "Deletes a specific session. The session ID is the SHA-256 hex hash of the session token, as returned by GET /auth/sessions.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Session ID (hex SHA-256 of token)"},
		},
		Response: struct {
			Revoked bool `json:"revoked"`
		}{},
		Errors: []int{401, 404, 500},
	},
	"POST /auth/setup": {
		Summary:         "First-boot user setup",
		Description:     "Creates the owner account, with a home under users/ on the internal device that it owns; an existing folder of that name under users/ becomes the home. Can only be called once. The body carries authKey, the standard base64 of the 32-byte key the client derived from the password and the salt GET /auth/salt returned, and recoveryKey, the standard base64 of the 32-byte key the client derived from a recovery phrase it generated and the same salt; the Quark makes no phrase. recoveryPhraseWords, optional, is how many words that phrase had, between 0 and 64; missing is 0, unknown, which GET /auth/status reports as shortRecoveryPhrase (#3183). Without recoveryKey the account cannot recover until a sign-in gives it one. A body carrying password, the raw password an app from before auth keys sends, is refused with 426 before anything is checked (#2430). The response carries token.",
		Tags:            []string{"auth"},
		Request:         newAccountBody{},
		RequestRequired: true,
		RequestDesc:     "The username, the authKey and the recoveryKey",
		Response:        map[string]any{},
		Errors:          []int{400, 426},
	},
	"GET /auth/status": {
		Summary:     "Check auth setup status",
		Description: "Returns whether initial setup has been completed and, once it has, accessRequestsEnabled: whether the sign-in page may offer to request an account. For a caller with a valid session it also returns that caller's username, userId, isAdmin flag and shortRecoveryPhrase, true when the account has a recovery key whose phrase had fewer than 16 words or an unknown count (one stored before #3183), so the app prompts for a new phrase through PUT /auth/recovery-key, and avatarUpdatedAt (Unix milliseconds) when they have a profile picture.",
		Tags:        []string{"auth"},
		Response:    map[string]any{},
	},
}
