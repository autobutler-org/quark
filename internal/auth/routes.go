package auth

import (
	"context"
	"crypto/tls"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log"
	"net/http"
	"strconv"
	"time"
)

// Deps holds the dependencies for the /api/v1/auth router.
type Deps struct {
	AuthRateLimiter *ratelimitutil.Limiter
	// Certificate returns the certificate this Quark serves, whose
	// fingerprint a connect code carries (#2345). Nil for plain HTTP.
	Certificate func(*tls.ClientHelloInfo) (*tls.Certificate, error)
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	// LANAddresses lists the hosts a phone at home can reach this Quark at,
	// for a connect code. Nil reads tlsutil.LANAddresses.
	LANAddresses func() []string
	LoginGuard   *ratelimitutil.LoginGuard
	// Now overrides the clock used for TOTP and invitation checks in tests; nil uses time.Now.
	Now func() time.Time
	// QuarkName returns the display name of this Quark for invitation greetings.
	QuarkName   func(context.Context) string
	Settings    *settingsutil.Store
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the router for /api/v1/auth.
func NewRouter(deps Deps) serverutil.Router {
	if deps.AuthRateLimiter == nil {
		deps.AuthRateLimiter = ratelimitutil.New()
	}
	if deps.LoginGuard == nil {
		deps.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{})
	}
	if deps.Settings == nil && deps.Database != nil {
		deps.Settings = settingsutil.NewStore(deps.Database.Queries)
	}
	if deps.LANAddresses == nil {
		deps.LANAddresses = tlsutil.LANAddresses
	}
	return &router{
		deps:           deps,
		displaySignIns: newDBSignInStore(displaySignInTTL, pendingKindDisplay, deps.Database),
		connectCodes:   newDBSignInStore(connectCodeTTL, pendingKindConnect, deps.Database),
	}
}

var routeOps = map[string]serverutil.OperationSpec{
	"DELETE /auth/account": {
		Summary:     "Delete account data (factory reset)",
		Description: "Deletes the selected aspects and logs the caller out everywhere. Pass account=true to delete only the caller's own account, which is what App Store Guideline 5.1.1(v) requires; the other aspects are a factory reset of the appliance. All four are opt-in and a request selecting none is rejected, so a truncated call cannot destroy anything. The JSON body's password field must carry the caller's own auth key, which is checked before anything is deleted; a raw password, which only an app from before auth keys sends, is refused with 426 (#2430); it travels in the body rather than the URL so it never reaches an access or proxy log. Attempts share the per-IP limit of the sign-in endpoints, so this endpoint cannot be used to guess the password. A reset of the database, files or devices holds the database write lock while it drops and re-migrates, so another instance serving the same install never sees it half done, and then every instance, this one included, restarts within a few seconds: expect requests to fail briefly after a 200. Repeat calls are idempotent while the account exists. External device data is reached only when devices=true; a drive that is not attached at reset time keeps its data. Deleting the last account returns the appliance to first-boot setup by design. Aspects are independent: deleting the account or the database does NOT delete stored files, and files left behind are readable by whoever sets the appliance up next \u2014 the response reports filesRetained=true whenever that happens, so pass files=true as well to erase the data itself.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "account", In: "query", Type: "boolean", Description: "Delete the caller's own account (users row). Does NOT delete stored files unless files=true is also passed; files left behind stay readable by whoever sets the appliance up next."},
			{Name: "database", In: "query", Type: "boolean", Description: "Delete the appliance database (quark.db). Does NOT delete stored files unless files=true is also passed; files left behind stay readable by whoever sets the appliance up next."},
			{Name: "files", In: "query", Type: "boolean", Description: "Delete stored files under the data directory, the trash and cached thumbnails included"},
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
	"POST /auth/connect-code": {
		Summary:        "Make a code that signs a phone in",
		Description:    "Called by a signed-in browser to show a QR code a phone scans to reach this Quark and sign in as the same account (#2345). Returns the code, the hosts a phone on the home network can reach this Quark at (its mDNS name first, then its private IPv4 addresses, for a phone that cannot resolve .local names), and the SHA-256 of the certificate it serves, which the app pins; certificateSha256 is left out on plain HTTP. The code is redeemed once with POST /auth/connect-code/redeem and expires after expiresIn seconds. It is tied to the session that made it: once that session ends (signed out, revoked, the password changed, or the account turned off or deleted), the code signs nobody in. Only a session may make one, for its own account: HTTP Basic is refused with 403, and so is a display session. Codes are held in memory, so a restart forgets them. Shares the sign-in rate limit; 429 when too many codes are waiting.",
		Tags:           []string{"auth"},
		ResponseStatus: 201,
		Response:       connectCodeIssued{},
		Errors:         []int{401, 403, 429, 500},
	},
	"POST /auth/connect-code/redeem": {
		Summary:         "Sign a phone in with a connect code",
		Description:     "Called by the app on a phone with the code from a QR code a signed-in browser showed (#2345). Answers 200 with a new session of the account that made the code, as a token the app sends as a Bearer token, and its username; no cookie is set. The code is used up. A code that is unknown, expired, already used, or whose session has ended is a 404, and the phone signs in with a password instead. The code travels in the body so it stays out of access logs. Needs no session and shares the sign-in rate limit.",
		Tags:            []string{"auth"},
		Request:         connectRedeemBody{},
		RequestRequired: true,
		RequestDesc:     "The code from the QR code",
		Response:        connectRedeemed{},
		Errors:          []int{400, 404, 429, 500},
	},
	"GET /auth/device-passwords": {
		Summary:     "List active device passwords",
		Description: "Lists the caller's active scoped per-device passwords (id, label, scope, 4-character prefix, createdAt, lastUsedAt). Never returns secrets or hashes. Requires an interactive signed-in session; HTTP Basic and display sessions are refused with 403 (#4921).",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "scope", In: "query", Description: "Optional scope filter (e.g. books:opds, books:koreader, books:opds,books:koreader, music:subsonic, dav:read, or dav:read-write)"},
		},
		Response: listDevicePasswordsResponse{},
		Errors:   []int{400, 401, 403, 500},
	},
	"POST /auth/device-passwords": {
		Summary:         "Create a scoped per-device password",
		Description:     "Re-confirms the caller with password (carrying the account's auth key; raw passwords are refused with 426), verifies the required app grant for scope (books for books:opds, books:koreader, or books:opds,books:koreader; files for the network drive scopes dav:read and dav:read-write, #5438), and creates a server-generated 100-bit Crockford Base32 per-device password stored as a salted SHA-256 hash, salted SHA-256 verifiers over MD5 spellings for books:koreader, or an AES-256-GCM sealed copy for music:subsonic (#4921, #4922, #3003). The formatted password is returned once. Requires an interactive signed-in session; at most 20 active passwords per account.",
		Tags:            []string{"auth"},
		Request:         createDevicePasswordBody{},
		RequestRequired: true,
		RequestDesc:     "Device label, optional scope (default books:opds), and caller's auth key in password",
		ResponseStatus:  201,
		Response:        createDevicePasswordResponse{},
		Errors:          []int{400, 401, 403, 409, 426, 429, 500},
	},
	"DELETE /auth/device-passwords/{id}": {
		Summary:     "Revoke a device password by ID",
		Description: "Immediately revokes one of the caller's active device passwords so the device loses access on its next request (#4921). Requires an interactive signed-in session. Returns 404 when not found or owned by another account.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Device password ID"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"DELETE /auth/device-passwords": {
		Summary:     "Revoke all device passwords",
		Description: "Immediately revokes every active device password owned by the caller, optionally filtered by scope (#4921). Requires an interactive signed-in session.",
		Tags:        []string{"auth"},
		Params: []serverutil.ParamSpec{
			{Name: "scope", In: "query", Description: "Optional scope filter (e.g. books:opds, books:koreader, books:opds,books:koreader, music:subsonic, dav:read, or dav:read-write)"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 500},
	},
	"POST /auth/display-sign-in": {
		Summary:        "Start signing in a screen from a phone",
		Description:    "Called by a screen with no account on it, such as a photo frame (#3435). Returns a code, which the screen shows as a QR code of the app's /display-sign-in?displayCode=<code> page, and a pollToken, which never leaves the screen. A signed-in phone approves the code with POST /auth/display-sign-in/approve, and the screen collects its session with POST /auth/display-sign-in/claim. The code approves once and both expire after expiresIn seconds. Needs no session and shares the sign-in rate limit; 429 when too many screens are already waiting. Pending sign-ins are held in memory, so a restart forgets them. A screen already signed in sends unlock=true for a code that unlocks it instead (#4722): a photo frame asks for one before it leaves its album or signs out, and collecting it makes no session.",
		Tags:           []string{"auth"},
		Request:        displayStartBody{},
		RequestDesc:    "Optional. unlock asks for a code that unlocks a signed-in screen",
		ResponseStatus: 201,
		Response:       displaySignInStarted{},
		Errors:         []int{400, 429, 500},
	},
	"POST /auth/display-sign-in/approve": {
		Summary:         "Approve a screen's sign-in",
		Description:     "The signed-in caller approves the screen showing code, which then collects a view-only display session of the caller's account (#3435). A display session can list the account's albums and their items, fetch thumbnails and download photos (not other files and not the trash), and sign out; every other route answers it 403. It is an ordinary session of the account otherwise: it is listed by GET /auth/sessions and revoked like any other, and disabling the account, changing its password or deleting it ends it. A code that is unknown, expired or already approved is a 404. A display session cannot approve. Shares the sign-in rate limit. The code travels in the body so it stays out of access logs. unlock=true approves a code the screen asked for as an unlock (#4722); unlock has to match what the screen asked for, or the code is a 404, so the phone's prompt can say truthfully whether it signs a screen in or unlocks one.",
		Tags:            []string{"auth"},
		Request:         displayApproveBody{},
		RequestRequired: true,
		RequestDesc:     "The code from the screen's QR code",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 403, 404, 429},
	},
	"POST /auth/display-sign-in/claim": {
		Summary:         "Collect a screen's session",
		Description:     "Called by the screen with the pollToken from POST /auth/display-sign-in (#3435). Answers 202 with waiting=true until a phone approves the code, then 200 with the display session's token, which the screen sends as a Bearer token (or the token query parameter on a photo's address) and which is not set as a cookie, and the userId and name of the account it belongs to; the sign-in is used up. keep lists the display sessions the screen already holds, at most 16 (#3438). Unless an admin has let screens be shared (PUT /settings/shared-screens), every display session in keep is ended, so the screen holds one person and whoever was on it before is signed out. When screens may be shared, only the one belonging to the same account is ended, and shared is true so the screen keeps the rest. A token in keep that is not a display session is never ended. A pollToken that is unknown, expired or already used is a 404, and the screen starts again. Needs no session and shares the sign-in rate limit, so a screen asks every few seconds. For an unlock code (#4722) the screen claims with its own session, as a Bearer token or its cookie: once approved it answers 200 with unlocked=true and no token when the approving account owns that session or is an admin, and 403 otherwise, so a phone of another account cannot unlock someone else's frame. keep is ignored and nothing is signed out.",
		Tags:            []string{"auth"},
		Request:         displayClaimBody{},
		RequestRequired: true,
		RequestDesc:     "The screen's poll token",
		Response:        displayClaimResponse{},
		Errors:          []int{400, 403, 404, 429, 500},
	},
	"POST /auth/invitations/accept": {
		Summary:         "Accept a family member invitation",
		Description:     "Consumes a single-use invitation code and creates the invited person's active account with their chosen authKey and recoveryKey (#4450). Creates their home folder, copies the inviting admin's settings, defaults landingApp to photos when Photos is granted and no landingApp was set, and returns a new session token (plus session cookie on web/TLS). A raw password is refused with 426. An unknown, expired, canceled or already-used code answers 404. Needs no session and shares the sign-in rate limit.",
		Tags:            []string{"auth"},
		Request:         acceptInvitationBody{},
		RequestRequired: true,
		RequestDesc:     "The invitation code, the new authKey and recoveryKey, and optional recoveryPhraseWords",
		ResponseStatus:  201,
		Response:        acceptInvitationResponse{},
		Errors:          []int{400, 404, 409, 426, 429, 500},
	},
	"POST /auth/invitations/check": {
		Summary:         "Check a family member invitation",
		Description:     "Verifies that an invitation code is still live without consuming it and returns the invited username, Quark name, and expiry (#4450). The code travels in the body so it stays out of access logs. An unknown, expired, canceled or already-used code answers 404. Needs no session and shares the sign-in rate limit.",
		Tags:            []string{"auth"},
		Request:         checkInvitationBody{},
		RequestRequired: true,
		RequestDesc:     "The invitation code",
		Response:        checkInvitationResponse{},
		Errors:          []int{400, 404, 429, 500},
	},
	"POST /auth/login": {
		Summary:         "Login",
		Description:     "Authenticates with {username, authKey} and returns a session token. authKey is the standard base64 of the 32-byte key the client derived from the password and the salt GET /auth/salt returned. {username, password, authKey} is the one-time upgrade of an account GET /auth/salt calls legacy: the password is checked against the stored one, and the key, its salt and a cleared password hash are stored in one write, so the password never signs in again; a failed write refuses the sign-in with 500. An account that already has an auth key is checked by the key, and the password beside it is ignored. A body carrying password with no authKey, which only an app from before auth keys sends, is refused with 426 before anything is checked (#2430). When the account has TOTP two-factor authentication enabled (#1341), omitting totpCode returns 401 with totpRequired=true and code=totp_required without issuing a session; submitting a wrong or replayed totpCode counts toward lockout and returns 401. legacyRecovery is true for an account that has no recovery key yet, such as one an admin created: the client generates a phrase and sends its key to PUT /auth/recovery-key. A pending or disabled account with the right key gets 403 with its status, so the app can tell it from a wrong password. Repeated failures lock out the client address, the account at that address, or the account from new addresses for a while: the answer is 429 with Retry-After in seconds, whether or not the username exists.",
		Tags:            []string{"auth"},
		Request:         credentialsBody{},
		RequestRequired: true,
		RequestDesc:     "The username, the authKey, an optional 6-digit totpCode, and for the upgrade the password",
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
		Description:     "Resets the named account's password using its recoveryKey, the standard base64 of the 32-byte key the client derived from the phrase and the salt GET /auth/salt returned. A wrong key, an unknown username and an account with no recovery key all read as a wrong phrase. newAuthKey, the standard base64 of the 32-byte key the client derived from the new password and the same salt, replaces the account's auth key, clears its password hash, and removes any enabled TOTP two-factor authentication so a lost authenticator app never locks the account out (#1341). An account GET /auth/salt calls legacyRecovery recovers once with its raw recoveryPhrase in place of recoveryKey, beside newAuthKey and newRecoveryKey, the key of a phrase the client just generated, and optionally recoveryPhraseWords, how many words that phrase had (0 to 64, missing is 0, unknown): the reset stores both keys, the count and clears the phrase and password hashes. An account with a recovery key refuses every phrase as a wrong one. A recoveryPhrase without both new keys, or a newPassword, is what only an app from before auth keys sends, and is refused with 426 (#2430). chatKeys, when sent, replaces the account's chat identity in the same transaction: the client fetched it from /auth/recover/keys, opened it with the phrase and re-wrapped it under the new password (#2416). vaultKey, when sent, likewise replaces the wraps of the account's vault key in the same transaction, fetched from /auth/recover/vault-key and re-wrapped the same way (storing it as the first when the account has none), and publishes vault_changed to the account's sessions (#3459). The body is at most 8 KiB.",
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
		Response:        chat.Keys{},
		Errors:          []int{400, 403, 404, 429, 500},
	},
	"POST /auth/recover/vault-key": {
		Summary:         "Fetch the vault key for account recovery",
		Description:     "The vault's half of the first step of recovering an account (#3459), beside POST /auth/recover/keys for chat. Checks the recovery key exactly as /auth/recover does, changes nothing, and returns the account's wrapped vault key so the client can open it with the phrase wrap key and send it back re-wrapped under the new password as vaultKey in /auth/recover. Needs no session and shares the sign-in rate limit. An unknown username or a wrong key reads as a wrong phrase. A legacy account, one GET /auth/salt calls legacyRecovery, may send its raw recoveryPhrase in place of recoveryKey, as /auth/recover/keys takes it.",
		Tags:            []string{"auth"},
		Request:         recoverChatKeysBody{},
		RequestRequired: true,
		RequestDesc:     "The account and its recovery key, or a legacy account's phrase",
		Response:        vault.Key{},
		Errors:          []int{400, 403, 404, 429, 500},
	},
	"PUT /auth/recovery-key": {
		Summary:         "Set the caller's recovery key or confirm it for phrase wraps",
		Description:     "Re-confirms the caller with password, which carries the auth key, exactly as DELETE /auth/account takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is written. Then either gives the signed-in account a new recoveryKey its client derived from a recovery phrase the client generated (#2430), or checks currentRecoveryKey against the account's existing recovery key without changing the recovery credential (#3530). recoveryKey and currentRecoveryKey are mutually exclusive (400 if both or neither are sent). recoveryKey is the standard base64 of the 32-byte key derived from the phrase and the salt GET /auth/salt returned, with optional recoveryPhraseWords between 0 and 64 (missing is 0, unknown, which GET /auth/status reports as shortRecoveryPhrase, #3183). With currentRecoveryKey, recoveryPhraseWords must be absent/0 and at least one of chatKeys or vaultKey is required (else 400); a wrong or absent stored recovery key answers 403 invalid recovery phrase before anything is written. chatKeys, when sent, replaces the account's chat identity in the same transaction, re-wrapped under the phrase, and vaultKey likewise replaces the wraps of the account's vault key (storing it as the first when the account has none) and publishes vault_changed to the account's sessions; nothing changes if any part fails. Shares the sign-in rate limit, and the body is at most 8 KiB.",
		Tags:            []string{"auth"},
		Request:         setRecoveryKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key, either a new recoveryKey or currentRecoveryKey, and the re-wrapped chat keys and vault key",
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
		Description: "Returns the salt a client derives the named account's auth key with, as the standard base64 of 16 bytes. Needs no session and is rate-limited per IP. A username with no account gets a salt too, the same one every time, so the answer does not say whether the account exists. legacy is true only when a legacy password hash is still stored with no auth key: the client signs in once with the password beside the key, and the Quark moves the account to the key and forgets the password (#2430). legacyRecovery is true only when a legacy recovery phrase hash is still stored with no recovery key: the client recovers it once with the raw phrase and a new phrase's key. Modern accounts with no recovery key yet (such as admin-created accounts) read false here so they cannot be fingerprinted (#2784), and receive legacyRecovery: true from POST /auth/login after authenticating. An unknown username reads false for both, like an account that has moved to keys.",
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
		Description: "Returns whether initial setup has been completed and, once it has, accessRequestsEnabled: whether the sign-in page may offer to request an account. For a caller with a valid session it also returns that caller's username, userId, isAdmin flag, apps (the grantable app ids the account can open: files, photos, music, videos, calendar, docs, sheets, slides, books, chat, vault, feeds), grantableApps (every app id this Quark can grant, so a client can tell an app it does not know from one the account lacks), appsCustomized (false while the account follows the Quark-wide default apps, true when an admin gave it its own), landingApp (the chosen landing app id, or null for automatic order), pinnedApps (ordered grantable app ids pinned to the top of the drawer), shortRecoveryPhrase, true when the account has a recovery key whose phrase had fewer than 16 words or an unknown count (one stored before #3183), so the app prompts for a new phrase through PUT /auth/recovery-key, and avatarUpdatedAt (Unix milliseconds) when they have a profile picture.",
		Tags:        []string{"auth"},
		Response:    map[string]any{},
	},
	"GET /auth/totp": {
		Summary:     "Get two-factor authentication status",
		Description: "Returns whether TOTP two-factor authentication is enabled for the authenticated account and when it was enabled (#1341). Never returns the TOTP secret.",
		Tags:        []string{"auth"},
		Response:    totpStatusResponse{},
		Errors:      []int{401, 500},
	},
	"POST /auth/totp/setup": {
		Summary:         "Start two-factor authentication setup",
		Description:     "Re-confirms the caller with password (carrying the account's auth key), generates a fresh 160-bit Base32 TOTP secret, seals it at rest with AES-256-GCM bound to the account ID, and returns the secret and otpauth URI once (#1341). Rejects with 409 if TOTP is already enabled.",
		Tags:            []string{"auth"},
		Request:         totpSetupBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key in the password field",
		Response:        totpSetupResponse{},
		Errors:          []int{400, 401, 403, 409, 426, 429, 500},
	},
	"POST /auth/totp/verify": {
		Summary:         "Verify and enable two-factor authentication",
		Description:     "Verifies a 6-digit RFC 6238 TOTP code against the caller's pending setup secret and atomically enables two-factor authentication with replay prevention (#1341).",
		Tags:            []string{"auth"},
		Request:         totpVerifyBody{},
		RequestRequired: true,
		RequestDesc:     "The 6-digit code from the authenticator app",
		Response:        totpStatusResponse{},
		Errors:          []int{400, 401, 409, 429, 500},
	},
	"POST /auth/totp/disable": {
		Summary:         "Disable two-factor authentication",
		Description:     "Re-confirms the caller with password (carrying the account's auth key) and a valid, unplayed 6-digit TOTP code, then removes two-factor authentication from the account (#1341).",
		Tags:            []string{"auth"},
		Request:         totpDisableBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's auth key in the password field and a valid 6-digit authenticator code",
		Response:        totpStatusResponse{},
		Errors:          []int{400, 401, 403, 404, 426, 429, 500},
	},
}

type router struct {
	deps Deps
	// displaySignIns holds the screens waiting for a phone to sign them in
	// (#3435).
	displaySignIns *displaySignIns
	// connectCodes holds the codes a signed-in browser shows a phone
	// (#2345).
	connectCodes *displaySignIns
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		// Local auth
		serverutil.ApiRoute("GET", "/auth/status", r.getAuthStatus, serverutil.WithAuthExempt()),
		serverutil.ApiRoute("POST", "/auth/setup", r.setupAuth, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/login", r.loginUser, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("GET", "/auth/salt", r.getAuthSalt, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/logout", r.logoutUser, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("POST", "/auth/recover", r.recoverAccount, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/recover/keys", r.recoverChatKeys, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/recover/vault-key", r.recoverVaultKey, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("PUT", "/auth/recovery-key", r.setRecoveryKey, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("PUT", "/auth/password", r.changePassword, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/request-account", r.requestAccount, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("DELETE", "/auth/account", r.deleteAccount),
		// Signing in a screen from a phone (#3435)
		serverutil.ApiRoute("POST", "/auth/display-sign-in", r.startDisplaySignIn, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/display-sign-in/approve", r.approveDisplaySignIn, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/display-sign-in/claim", r.claimDisplaySignIn, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		// Connecting a phone by QR code (#2345)
		serverutil.ApiRoute("POST", "/auth/connect-code", r.issueConnectCode, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/connect-code/redeem", r.redeemConnectCode, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		// Family member invitations (#4450)
		serverutil.ApiRoute("POST", "/auth/invitations/check", r.checkInvitation, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/invitations/accept", r.acceptInvitation, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		// Two-factor authentication (#1341)
		serverutil.ApiRoute("GET", "/auth/totp", r.getTotpStatus),
		serverutil.ApiRoute("POST", "/auth/totp/setup", r.setupTotp, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/totp/verify", r.verifyTotp, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/auth/totp/disable", r.disableTotp, serverutil.WithAuthRateLimit()),
		// Session management
		serverutil.ApiRoute("GET", "/auth/sessions", r.listSessions),
		serverutil.ApiRoute("DELETE", "/auth/sessions/:id", r.revokeSession),
		serverutil.ApiRoute("DELETE", "/auth/sessions", r.revokeAllSessions),
		// Per-device scoped passwords (#4921)
		serverutil.ApiRoute("GET", "/auth/device-passwords", r.listDevicePasswords),
		serverutil.ApiRoute("POST", "/auth/device-passwords", r.createDevicePassword, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("DELETE", "/auth/device-passwords/:id", r.revokeDevicePassword),
		serverutil.ApiRoute("DELETE", "/auth/device-passwords", r.revokeAllDevicePasswords),
	}, routeOps)
}

// loginResponse is a successful sign-in.
type loginResponse struct {
	Token string `json:"token"`
	// LegacyRecovery is true for an account that has no recovery key yet, such
	// as one an admin created: the client generates a phrase and sends its key
	// to PUT /auth/recovery-key.
	LegacyRecovery bool `json:"legacyRecovery"`
}

// credentialsBody is what POST /auth/login reads.
type credentialsBody struct {
	Username string `json:"username" binding:"required"`
	// Password, beside AuthKey, upgrades an account that has no auth key yet,
	// once (#2430). Without AuthKey it is an old app's sign-in, refused with
	// 426.
	Password string `json:"password,omitempty"`
	// AuthKey is the standard base64 of the 32-byte key the client derived
	// from the password and the salt GET /auth/salt returned.
	AuthKey string `json:"authKey,omitempty"`
	// TotpCode is the optional 6-digit RFC 6238 authenticator code required
	// when the account has two-factor authentication enabled (#1341).
	TotpCode string `json:"totpCode,omitempty"`
}

// newAccountBody is what POST /auth/setup and POST /auth/request-account
// read: an authKey, and optionally the recoveryKey of a phrase the client
// generated.
type newAccountBody struct {
	Username string `json:"username" binding:"required"`
	// Password is the raw password an app from before auth keys sends. It is
	// refused with 426 (#2430).
	Password string `json:"password,omitempty"`
	// AuthKey is the standard base64 of the 32-byte key the client derived
	// from the password and the salt GET /auth/salt returned.
	AuthKey string `json:"authKey,omitempty"`
	// RecoveryKey is the standard base64 of the 32-byte key the client derived
	// from its recovery phrase and the same salt (#2430). Without it the
	// account has no recovery credential until a sign-in gives it one.
	RecoveryKey string `json:"recoveryKey,omitempty"`
	// RecoveryPhraseWords is how many words the phrase behind RecoveryKey had
	// (#3183). Missing reads as 0, unknown, which GET /auth/status calls
	// short. Between 0 and 64.
	RecoveryPhraseWords int `json:"recoveryPhraseWords,omitempty"`
}

// saltResponse is the salt a client derives its auth key with.
type saltResponse struct {
	// Salt is the standard base64 of 16 bytes.
	Salt string `json:"salt"`
	// Legacy is true when a legacy password hash is still stored with no auth
	// key: the client upgrades it by signing in once with the password beside
	// the key (#2430).
	Legacy bool `json:"legacy"`
	// LegacyRecovery is true when a legacy recovery phrase hash is still stored
	// with no recovery key: the client recovers it once with the raw phrase and
	// a new phrase's key. Modern accounts with no recovery key yet read false
	// here (#2784) and receive legacyRecovery from POST /auth/login after
	// authenticating.
	LegacyRecovery bool `json:"legacyRecovery"`
}

// accountRefusal is the 403 body of a sign-in refused for the account's status.
type accountRefusal struct {
	Error string `json:"error"`
	// Status is pending or disabled.
	Status string `json:"status"`
}

// deleteAccountBody is what DELETE /auth/account reads from its body. The
// password field travels here, never in the query string, which access and
// proxy logs keep (#2346). It carries the auth key; a raw password is refused
// with 426 (#2430).
type deleteAccountBody struct {
	Password string `json:"password" binding:"required"`
}

// recoverAccountBody is what POST /auth/recover reads.
type recoverAccountBody struct {
	Username string `json:"username" binding:"required"`
	// RecoveryPhrase is a legacy account's raw phrase, taken once in place of
	// RecoveryKey beside NewAuthKey and NewRecoveryKey (#2430). Without both it
	// is an old app's recovery, refused with 426.
	RecoveryPhrase string `json:"recoveryPhrase,omitempty"`
	// NewPassword is the raw password an app from before auth keys sends. It
	// is refused with 426.
	NewPassword string `json:"newPassword,omitempty"`
	// RecoveryKey is the standard base64 of the 32-byte key derived from the
	// phrase and the salt GET /auth/salt returned (#2430).
	RecoveryKey string `json:"recoveryKey,omitempty"`
	// NewAuthKey is the standard base64 of the 32-byte key derived from the
	// new password and the salt GET /auth/salt returned (#2430).
	NewAuthKey string `json:"newAuthKey,omitempty"`
	// NewRecoveryKey is the standard base64 of the 32-byte key derived from a
	// phrase the client just generated and the same salt. A legacy phrase
	// recovery must carry it, so the account leaves the phrase the Quark saw.
	NewRecoveryKey string `json:"newRecoveryKey,omitempty"`
	// RecoveryPhraseWords is how many words the phrase behind NewRecoveryKey had
	// (#3183). Missing reads as 0, unknown, which GET /auth/status calls
	// short. Between 0 and 64.
	RecoveryPhraseWords int `json:"recoveryPhraseWords,omitempty"`
	// ChatKeys is the account's chat identity re-wrapped under the new
	// password, stored in the same transaction as the reset (#2416). Absent
	// leaves the stored keys as they are.
	ChatKeys *chat.Keys `json:"chatKeys,omitempty"`
	// VaultKey is the account's vault key re-wrapped under the new password,
	// stored in the same transaction (#3459). Absent leaves it as it is.
	VaultKey *vault.Key `json:"vaultKey,omitempty"`
}

// recoverChatKeysBody is what POST /auth/recover/keys and
// POST /auth/recover/vault-key read: the recoveryKey, or a legacy account's
// recoveryPhrase, as POST /auth/recover takes them.
type recoverChatKeysBody struct {
	Username string `json:"username" binding:"required"`
	// RecoveryPhrase is the raw phrase of an account that has no recovery key
	// yet (#2430). An account with one refuses it as a wrong phrase.
	RecoveryPhrase string `json:"recoveryPhrase,omitempty"`
	RecoveryKey    string `json:"recoveryKey,omitempty"`
}

// setRecoveryKeyBody is what PUT /auth/recovery-key reads.
type setRecoveryKeyBody struct {
	// Password re-confirms the caller with its auth key, so a session alone
	// cannot replace the recovery credential, as delete-account takes it. A
	// raw password is refused with 426 (#2430).
	Password string `json:"password"`
	// RecoveryKey is the standard base64 of the 32-byte key the client derived
	// from a new phrase it generated and the account's auth salt. Mutually
	// exclusive with CurrentRecoveryKey.
	RecoveryKey string `json:"recoveryKey,omitempty"`
	// CurrentRecoveryKey is the standard base64 of the 32-byte key derived from
	// the account's existing recovery phrase and auth salt (#3530). When set,
	// PUT /auth/recovery-key confirms it against the stored key and stores
	// ChatKeys and/or VaultKey in the same transaction without rotating the
	// recovery credential. Mutually exclusive with RecoveryKey.
	CurrentRecoveryKey string `json:"currentRecoveryKey,omitempty"`
	// RecoveryPhraseWords is how many words the phrase behind RecoveryKey had
	// (#3183). Missing reads as 0, unknown, which GET /auth/status calls
	// short. Between 0 and 64.
	RecoveryPhraseWords int `json:"recoveryPhraseWords,omitempty"`
	// ChatKeys is the account's chat identity re-wrapped under the phrase,
	// stored in the same transaction. Absent leaves the stored keys as they are.
	ChatKeys *chat.Keys `json:"chatKeys,omitempty"`
	// VaultKey is the account's vault key re-wrapped under the phrase, stored
	// in the same transaction. Absent leaves it as it is.
	VaultKey *vault.Key `json:"vaultKey,omitempty"`
}

// changePasswordBody is what PUT /auth/password reads.
type changePasswordBody struct {
	// Password re-confirms the caller with the auth key of the password it has
	// now, so a session alone cannot change the password, as delete-account
	// takes it. A raw password is refused with 426 (#2430).
	Password string `json:"password"`
	// NewAuthKey is the standard base64 of the 32-byte key the client derived
	// from the new password and the salt GET /auth/salt returned.
	NewAuthKey string `json:"newAuthKey" binding:"required"`
	// ChatKeys is the account's chat identity re-wrapped under the new
	// password, stored in the same transaction. Absent leaves the stored keys
	// as they are.
	ChatKeys *chat.Keys `json:"chatKeys,omitempty"`
	// VaultKey is the account's vault key re-wrapped under the new password,
	// stored in the same transaction. Absent leaves it as it is.
	VaultKey *vault.Key `json:"vaultKey,omitempty"`
}

// accountRefusalResponse answers a sign-in refused for the account's status
// with 403 and that status, and returns nil for any other error. The status
// field is what the app reads; the error is the sentence to show.
func accountRefusalResponse(err error) *serverutil.Response {
	var status string
	switch {
	case errors.Is(err, authutil.ErrAccountPending):
		status = authutil.StatusPending
	case errors.Is(err, authutil.ErrAccountDisabled):
		status = authutil.StatusDisabled
	default:
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithData(accountRefusal{
		Error:  err.Error(),
		Status: status,
	})
}

func passwordRefusal(err error) *serverutil.Response {
	switch {
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	default:
		return nil
	}
}

// storeRewrappedKeys validates the chat keys and vault key a credential change
// carries, and returns the step that stores them inside that change's
// transaction, nil when the body carried neither, and the announcement to make
// once the change has committed. Recovery, a recovery-key rotation and a
// password change all hand the account's chat identity and vault key back
// re-wrapped (#2416, #2430, #3022, #3459).
func (r *router) storeRewrappedKeys(ctx context.Context, chatKeys *chat.Keys, vaultKey *vault.Key) (func(db.Querier, int64) error, func(), error) {
	if chatKeys != nil {
		if err := chat.ValidateKeys(*chatKeys); err != nil {
			return nil, nil, err
		}
	}
	if vaultKey != nil {
		if err := vault.ValidateKey(*vaultKey); err != nil {
			return nil, nil, err
		}
	}
	if chatKeys == nil && vaultKey == nil {
		return nil, func() {}, nil
	}
	// The step learns whose keys these are, which a recovery only knows once
	// it has checked the recovery key.
	var owner int64
	store := func(q db.Querier, userID int64) error {
		owner = userID
		if chatKeys != nil {
			if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: userID, Keys: *chatKeys}); err != nil {
				return err
			}
		}
		if vaultKey != nil {
			if err := vault.PutKey(vault.PutKeyParams{Ctx: ctx, Queries: q, UserID: userID, Key: *vaultKey}); err != nil {
				return err
			}
		}
		return nil
	}
	announce := func() {
		// New chat keys ask channel members to refill key grants, as
		// PUT /chat/keys/me does. Best-effort: clients also check when they
		// open a channel.
		if chatKeys != nil {
			if _, err := chat.NotifyKeyNeeded(chat.NotifyKeyNeededParams{
				Ctx: ctx, Database: r.deps.Database, EventBus: r.deps.EventBus,
			}); err != nil {
				log.Printf("[auth] chat key needs after new keys: %v", err)
			}
		}
		if vaultKey != nil {
			vault.PublishChanged(vault.PublishChangedParams{EventBus: r.deps.EventBus, UserID: owner})
		}
	}
	return store, announce, nil
}

// lockoutResponse answers a sign-in the login guard refused with 429 and
// Retry-After in whole seconds, rounded up so a client that waits exactly that
// long is let in, and returns nil for any other error.
func lockoutResponse(c *gin.Context, err error) *serverutil.Response {
	var locked *authutil.TooManyAttemptsError
	if !errors.As(err, &locked) {
		return nil
	}
	c.Header("Retry-After", strconv.Itoa(int((locked.RetryAfter+time.Second-1)/time.Second)))
	return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
}

const sessionCookieName = "session"

// The cookie outlives a session that is never renewed, which costs nothing:
// the Quark decides when a session ends, and the cookie only has to last as
// long as the longest one can (#2156).
const sessionCookieMaxAge = int(authutil.SessionMaxLifetime / time.Second)

// isTLS returns true when the underlying connection or a trusted proxy indicates
// that the request arrived over HTTPS. Setting the Secure cookie flag on HTTP
// would prevent the cookie from being sent, so we only set it on TLS connections.
func isTLS(c *gin.Context) bool {
	if c.Request.TLS != nil {
		return true
	}
	// Honor a reverse-proxy header (e.g. an ingress → Quark over plain HTTP),
	// but only from a peer QUARK_TRUSTED_PROXIES trusts.
	return c.Request.Header.Get("X-Forwarded-Proto") == "https" &&
		serverutil.IsTrustedProxy(c.RemoteIP())
}

func setSessionCookie(c *gin.Context, token string) {
	c.SetSameSite(http.SameSiteStrictMode)
	c.SetCookie(sessionCookieName, token, sessionCookieMaxAge, "/", "", isTLS(c), true)
}

func clearSessionCookie(c *gin.Context) {
	c.SetSameSite(http.SameSiteStrictMode)
	c.SetCookie(sessionCookieName, "", -1, "/", "", isTLS(c), true)
}

// externalDeviceDataDirs returns the Quark data directory on each attached
// device that is not the appliance itself.
//
// Only the quark-owned subtree of a drive is returned, never its mount point: a
// factory reset erases what Quark put on a drive, not the rest of the user's
// drive. A device that is not attached is not listed, and so keeps its data.
func (r *router) externalDeviceDataDirs() ([]string, error) {
	storage := r.deps.Storage
	if storage == nil {
		return nil, nil
	}
	devices, err := storage.GetManagedDevices()
	if err != nil {
		return nil, err
	}

	dataDirs := make([]string, 0, len(devices))
	for _, device := range devices {
		if device.IsInternal {
			continue
		}
		dataDirs = append(dataDirs, device.DataDir)
	}
	return dataDirs, nil
}

// queryBool reads an optional boolean query parameter. An absent parameter is
// false; a present but unparseable one is rejected rather than silently
// defaulting, so a typo on a destructive endpoint cannot read as "no".
func queryBool(c *gin.Context, name string) (bool, bool) {
	raw, present := c.GetQuery(name)
	if !present || raw == "" {
		return false, true
	}
	value, err := strconv.ParseBool(raw)
	if err != nil {
		return false, false
	}
	return value, true
}
