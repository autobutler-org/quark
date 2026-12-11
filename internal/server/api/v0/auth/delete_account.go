package v0_auth

import (
	"errors"
	"fmt"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteAccount(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// The username is what this handler needs: the password is checked against
	// it, and the user record is looked up from it below.
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(v0.ErrNotAuthenticated)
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
	// account, and none outlives a reset database. The account's own settings
	// are a row that went with the account, or with the reset.
	dataDir := storageutil.GetDataDir()
	if result.DatabaseDeleted {
		err = avatarutil.RemoveAll(avatarutil.RemoveAllParams{DataDir: dataDir})
	} else if result.AccountDeleted {
		_, err = avatarutil.Remove(avatarutil.RemoveParams{DataDir: dataDir, UserID: user.ID})
		if err == nil {
			// Anonymous poll answers name no account, so no cascade finds
			// them (#3942).
			err = chatutil.DeleteAnonymousPollAnswers(chatutil.DeleteAnonymousPollAnswersParams{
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
