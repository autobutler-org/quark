// Package auth serves HTTP endpoints for account setup, authentication, sessions, and recovery.
package auth

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"net/http"
)

func (r *router) requestAccount(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req newAccountBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.Password); err != nil {
		return serverutil.UpgradeRequired(err)
	}

	_, err := authutil.RequestAccount(c.Request.Context(), r.deps.Database, authutil.RequestAccountParams{
		Username:            req.Username,
		AuthKey:             req.AuthKey,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:          r.deps.Settings.AuthSaltSecret,
		RequestsEnabled:     r.deps.Settings.GetAccessRequestsEnabled(),
	})
	switch {
	case errors.Is(err, authutil.ErrAccessRequestsOff):
		return serverutil.NotFound(err)
	case errors.Is(err, authutil.ErrUsernameTaken):
		return serverutil.Conflict(err)
	case errors.Is(err, authutil.ErrInvalidUsername), errors.Is(err, authutil.ErrReservedUsername),
		errors.Is(err, authutil.ErrInvalidAuthKey),
		errors.Is(err, authutil.ErrInvalidRecoveryKey), errors.Is(err, authutil.ErrInvalidRecoveryPhraseWords):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(gin.H{})
}

func (r *router) changePassword(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chat.MaxKeysRequestBytes)
	var req changePasswordBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	// Only the shape of the keys is checked here. ChangePassword checks the
	// caller's auth key before it or this step writes anything.
	afterChange, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	// Absent under HTTP Basic auth, which has no session to keep.
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	_, err = authutil.ChangePassword(c.Request.Context(), r.deps.Database, authutil.ChangePasswordParams{
		UserID:         userID,
		CurrentAuthKey: req.Password,
		NewAuthKey:     req.NewAuthKey,
		AfterChange:    afterChange,
		KeepSessionID:  sessionID,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	switch {
	case errors.Is(err, authutil.ErrInvalidAuthKey):
		return serverutil.BadRequest(err)
	case err != nil:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}

	r.recordOwnAction(c, audit.Caller(c), audit.ActionPasswordChanged)
	announce()
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// recordOwnAction adds something an account did to itself to the audit log
// (#5416), so its owner can see it happened.
func (r *router) recordOwnAction(c *gin.Context, account audit.Account, action string) {
	audit.Log(c.Request.Context(), r.deps.Database.Queries, audit.Entry{Actor: account, Target: account, Action: action})
}

func (r *router) deleteAccount(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// The username is what this handler needs: the password is checked against
	// it, and the user record is looked up from it below.
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	deleteAccount, ok := queryBool(c, "account")
	if !ok {
		return serverutil.BadRequest(fmt.Errorf("account must be a boolean"))
	}
	deleteDatabase, ok := queryBool(c, "database")
	if !ok {
		return serverutil.BadRequest(fmt.Errorf("database must be a boolean"))
	}
	deleteFiles, ok := queryBool(c, "files")
	if !ok {
		return serverutil.BadRequest(fmt.Errorf("files must be a boolean"))
	}
	deleteDevices, ok := queryBool(c, "devices")
	if !ok {
		return serverutil.BadRequest(fmt.Errorf("devices must be a boolean"))
	}
	if !deleteAccount && !deleteDatabase && !deleteFiles && !deleteDevices {
		return serverutil.BadRequest(fmt.Errorf("nothing selected: pass account=true, database=true, files=true, devices=true, or any combination"))
	}
	// Deleting your own account is self-service. The other aspects reset the
	// whole appliance for every account on it, so they need an admin.
	if deleteDatabase || deleteFiles || deleteDevices {
		isAdmin, err := authutil.IsAdmin(c.Request.Context(), r.deps.Database.Queries, username)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		if !isAdmin {
			return serverutil.Forbidden(errors.New("admin access required"))
		}
	}
	// Every attempt spends from the sign-in limiter before the password is
	// looked at, so this endpoint is no faster a way to guess it than login.
	if !r.deps.AuthRateLimiter.Allow(ratelimitutil.ExtractIP(c.ClientIP())) {
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(errors.New("too many requests, please slow down"))
	}
	var body deleteAccountBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("password is required"))
	}
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: body.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	database := r.deps.Database
	user, err := database.Queries.GetUserByUsername(c.Request.Context(), username)
	if err != nil {
		return serverutil.InternalServerError(fmt.Errorf("failed to resolve authenticated user: %w", err))
	}

	// Resolved only when devices are actually in scope: listing managed devices
	// probes the attached drives, and nothing should touch them otherwise.
	var deviceDataDirs []string
	if deleteDevices {
		deviceDataDirs, err = r.externalDeviceDataDirs()
		if err != nil {
			return serverutil.InternalServerError(fmt.Errorf("failed to list external devices: %w", err))
		}
	}

	result, err := authutil.DeleteAccount(c.Request.Context(), authutil.DeleteAccountParams{
		Database:       database,
		Queries:        database.Queries,
		DataDir:        storageutil.GetDataDir(),
		StateDir:       storageutil.GetStateDir(),
		DeviceDataDirs: deviceDataDirs,
		Username:       username,
		UserID:         user.ID,
		DeleteAccount:  deleteAccount,
		DeleteDatabase: deleteDatabase,
		DeleteFiles:    deleteFiles,
		DeleteDevices:  deleteDevices,
	})
	if errors.Is(err, authutil.ErrLastAdmin) {
		return serverutil.Conflict(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// Account ids can be handed out again, so a picture must not outlive the
	// account, and what only the database gave a meaning to does not outlive a
	// reset one: pictures, chat emoji and files, and the sign-ins of Google
	// Drive imports (#5636).
	// The account's own settings are a row that went with the account, or
	// with the reset.
	dataDir := storageutil.GetDataDir()
	if result.DatabaseDeleted {
		err = errors.Join(
			avatarutil.RemoveAll(avatarutil.RemoveAllParams{DataDir: dataDir}),
			chat.RemoveAllEmoji(dataDir),
			chat.RemoveAllAttachments(dataDir),
			gdrive.NewTokenStore("").DeleteAll(),
		)
	} else if result.AccountDeleted {
		_, err = avatarutil.Remove(avatarutil.RemoveParams{DataDir: dataDir, UserID: user.ID})
		if err == nil {
			// Anonymous poll answers name no account, so no cascade finds
			// them (#3942).
			err = chat.DeleteAnonymousPollAnswers(chat.DeleteAnonymousPollAnswersParams{
				Ctx: c.Request.Context(), Queries: database.Queries, DataDir: dataDir, UserID: user.ID,
			})
		}
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil && result.AccountDeleted {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}

	clearSessionCookie(c)
	return serverutil.Ok().WithData(gin.H{
		"deleted": gin.H{
			"account":  result.AccountDeleted,
			"database": result.DatabaseDeleted,
			"files":    result.FilesDeleted,
			"devices":  result.DevicesDeleted,
		},
		// The client could derive this from the params it sent, but the rule is
		// a security notice rather than arithmetic: stating it server-side means
		// one place decides what counts as data left behind, and a client keys a
		// warning off the flag instead of re-deriving it and getting it wrong.
		"filesRetained": result.FilesRetained,
	})
}

func (r *router) setRecoveryKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	username, hasName := ctxutil.Get[string](c, "username")
	if failed != nil || !hasName || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chat.MaxKeysRequestBytes)
	var req setRecoveryKeyBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	// Checked before anything is written: a stolen session must not be able to
	// swap the recovery credential for one the thief holds.
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: req.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if (req.RecoveryKey == "") == (req.CurrentRecoveryKey == "") {
		return serverutil.BadRequest(authutil.ErrInvalidRecoveryKey)
	}
	afterSet, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	if req.CurrentRecoveryKey != "" {
		if req.RecoveryPhraseWords != 0 {
			return serverutil.BadRequest(authutil.ErrInvalidRecoveryPhraseWords)
		}
		if afterSet == nil {
			return serverutil.BadRequest(errors.New("chatKeys or vaultKey is required"))
		}
		_, err = authutil.ConfirmRecoveryKey(c.Request.Context(), r.deps.Database, authutil.ConfirmRecoveryKeyParams{
			UserID:             userID,
			CurrentRecoveryKey: req.CurrentRecoveryKey,
			AfterConfirm:       afterSet,
		})
	} else {
		_, err = authutil.SetRecoveryKey(c.Request.Context(), r.deps.Database, authutil.SetRecoveryKeyParams{
			UserID:              userID,
			RecoveryKey:         req.RecoveryKey,
			RecoveryPhraseWords: req.RecoveryPhraseWords,
			AfterSet:            afterSet,
		})
	}
	switch {
	case errors.Is(err, authutil.ErrInvalidRecoveryKey), errors.Is(err, authutil.ErrInvalidRecoveryPhraseWords):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrInvalidRecoveryPhrase):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrNoAuthSalt):
		return serverutil.Conflict(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	r.recordOwnAction(c, audit.Caller(c), audit.ActionRecoveryKeyRotated)
	announce()
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) recoverAccount(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chat.MaxKeysRequestBytes)
	var req recoverAccountBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.NewPassword); err != nil {
		return serverutil.UpgradeRequired(err)
	}
	afterReset, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := authutil.Recover(c.Request.Context(), r.deps.Database, authutil.RecoverParams{
		Username:               req.Username,
		RecoveryPhrase:         req.RecoveryPhrase,
		RecoveryKey:            req.RecoveryKey,
		NewAuthKey:             req.NewAuthKey,
		NewRecoveryKey:         req.NewRecoveryKey,
		NewRecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:             r.deps.Settings.AuthSaltSecret,
		AfterReset:             afterReset,
	})
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if err != nil {
		return serverutil.BadRequest(err)
	}

	// Nobody is signed in on this request: the account is the one recovered.
	r.recordOwnAction(c, audit.AccountNamed(c.Request.Context(), r.deps.Database.Queries, req.Username), audit.ActionRecoveryCompleted)
	announce()
	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(gin.H{"token": result.SessionToken})
}

func (r *router) recoverChatKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req recoverChatKeysBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	queries := r.deps.Database.Queries
	checked, err := authutil.CheckRecovery(c.Request.Context(), queries, authutil.CheckRecoveryParams{
		Username:       req.Username,
		RecoveryPhrase: req.RecoveryPhrase,
		RecoveryKey:    req.RecoveryKey,
	})
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if err != nil {
		return serverutil.BadRequest(err)
	}
	result, err := chat.GetKeys(chat.GetKeysParams{Ctx: c.Request.Context(), Queries: queries, UserID: checked.UserID})
	if errors.Is(err, chat.ErrKeysNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Keys)
}

func (r *router) recoverVaultKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req recoverChatKeysBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	queries := r.deps.Database.Queries
	checked, err := authutil.CheckRecovery(c.Request.Context(), queries, authutil.CheckRecoveryParams{
		Username:       req.Username,
		RecoveryPhrase: req.RecoveryPhrase,
		RecoveryKey:    req.RecoveryKey,
	})
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if err != nil {
		return serverutil.BadRequest(err)
	}
	result, err := vault.GetKey(vault.GetKeyParams{Ctx: c.Request.Context(), Queries: queries, UserID: checked.UserID})
	if errors.Is(err, vault.ErrKeyNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
