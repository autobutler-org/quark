package auth

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

var (
	errDevicePasswordNeedsSession = errors.New("device passwords can only be managed from a signed-in session")
	errDevicePasswordNotFound     = errors.New("device password not found")
	errInvalidDevicePasswordID    = errors.New("invalid device password id")
)

type devicePasswordJSON struct {
	ID         int64   `json:"id"`
	Label      string  `json:"label"`
	Scope      string  `json:"scope"`
	Prefix     string  `json:"prefix"`
	CreatedAt  string  `json:"createdAt"`
	LastUsedAt *string `json:"lastUsedAt,omitempty"`
}

type listDevicePasswordsResponse struct {
	DevicePasswords []devicePasswordJSON `json:"devicePasswords"`
}

type createDevicePasswordBody struct {
	Label string `json:"label" binding:"required"`
	// Scope restricts which third-party protocol accepts this password.
	// Defaults to "books:opds" when omitted.
	Scope string `json:"scope,omitempty"`
	// Password carries the caller's auth key to re-confirm identity; a raw
	// password is refused with 426.
	Password string `json:"password" binding:"required"`
}

type createDevicePasswordResponse struct {
	devicePasswordJSON
	// Password is the one-time formatted Crockford Base32 secret shown once on creation.
	Password string `json:"password"`
}

func devicePasswordToJSON(info authutil.DevicePasswordInfo) devicePasswordJSON {
	out := devicePasswordJSON{
		ID:        info.ID,
		Label:     info.Label,
		Scope:     info.Scope,
		Prefix:    info.Prefix,
		CreatedAt: info.CreatedAt.UTC().Format(time.RFC3339),
	}
	if info.LastUsedAt != nil {
		s := info.LastUsedAt.UTC().Format(time.RFC3339)
		out.LastUsedAt = &s
	}
	return out
}

func requireInteractiveSession(c *gin.Context) *serverutil.Response {
	if apiutil.IsDisplaySession(c) {
		return serverutil.Forbidden(errDevicePasswordNeedsSession)
	}
	sessionID, ok := ctxutil.Get[string](c, "sessionID")
	if !ok || sessionID == "" {
		return serverutil.Forbidden(errDevicePasswordNeedsSession)
	}
	return nil
}

func (r *router) listDevicePasswords(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if resp := requireInteractiveSession(c); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}
	scope := c.Query("scope")
	if scope != "" && !authutil.ValidDevicePasswordScope(scope) {
		return serverutil.BadRequest(authutil.ErrInvalidDevicePasswordScope)
	}
	items, err := authutil.ListDevicePasswords(c.Request.Context(), r.deps.Database.Queries, userID, scope)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	out := make([]devicePasswordJSON, 0, len(items))
	for _, item := range items {
		out = append(out, devicePasswordToJSON(item))
	}
	return serverutil.Ok().WithData(listDevicePasswordsResponse{DevicePasswords: out})
}

func (r *router) createDevicePassword(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if resp := requireInteractiveSession(c); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	username, hasName := ctxutil.Get[string](c, "username")
	if failed != nil || !hasName || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	var req createDevicePasswordBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	scope := req.Scope
	if scope == "" {
		scope = authutil.ScopeBooksOPDS
	}
	if !authutil.ValidDevicePasswordScope(scope) {
		return serverutil.BadRequest(authutil.ErrInvalidDevicePasswordScope)
	}
	var app string
	switch {
	case authutil.ScopeRequiresBooksApp(scope):
		app = authutil.AppBooks
	case authutil.ScopeRequiresFilesApp(scope):
		app = authutil.AppFiles
	}
	if app != "" {
		if resp := apiutil.RequireApp(c, r.deps.Database, app); resp != nil {
			return resp
		}
	}

	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: req.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	var sealKey []byte
	if scope == authutil.ScopeMusicSubsonic {
		if r.deps.Settings == nil {
			return serverutil.InternalServerError(authutil.ErrDevicePasswordSealKeyRequired)
		}
		sealKey, err = r.deps.Settings.AuthSaltSecret()
		if err != nil {
			return serverutil.InternalServerError(err)
		}
	}

	created, err := authutil.CreateDevicePassword(c.Request.Context(), authutil.CreateDevicePasswordParams{
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		Label:   req.Label,
		Scope:   scope,
		SealKey: sealKey,
	})
	switch {
	case errors.Is(err, authutil.ErrInvalidDevicePasswordLabel), errors.Is(err, authutil.ErrInvalidDevicePasswordScope):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrTooManyDevicePasswords):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(createDevicePasswordResponse{
		devicePasswordJSON: devicePasswordToJSON(created.Info),
		Password:           created.Password,
	})
}

func (r *router) revokeDevicePassword(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if resp := requireInteractiveSession(c); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return serverutil.BadRequest(errInvalidDevicePasswordID)
	}
	revoked, err := authutil.RevokeDevicePassword(c.Request.Context(), r.deps.Database.Queries, userID, id)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !revoked {
		return serverutil.NotFound(errDevicePasswordNotFound)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) revokeAllDevicePasswords(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if resp := requireInteractiveSession(c); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}
	scope := c.Query("scope")
	if scope != "" && !authutil.ValidDevicePasswordScope(scope) {
		return serverutil.BadRequest(authutil.ErrInvalidDevicePasswordScope)
	}
	if err := authutil.RevokeAllDevicePasswords(c.Request.Context(), r.deps.Database.Queries, userID, scope); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
