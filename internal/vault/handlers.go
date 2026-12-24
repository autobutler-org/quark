// Package vault owns encrypted vault key/item storage and HTTP routes.
package vault

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"net/http"
)

func (r *router) createVaultItem(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body createVaultItemBody
	if failed := bindBody(c, MaxItemRequestBytes, &body, ErrInvalidItem); failed != nil {
		return failed
	}
	result, err := CreateItem(CreateItemParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       body.ID,
		Fields:   body.ItemFields,
	})
	if errors.Is(err, ErrKeyNotFound) {
		return serverutil.Conflict(err)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: result.ID})
	c.Header("ETag", ItemETag(result))
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result)
}

func (r *router) createVaultKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body createVaultKeyBody
	if failed := bindBody(c, MaxKeyRequestBytes, &body, ErrInvalidKey); failed != nil {
		return failed
	}
	if err := ValidateKey(body.Key); err != nil {
		return serverutil.ErrorResponse(err)
	}
	// Checked before anything is written: a key wrapped under anything but the
	// login password would not open after the next password change.
	if failed := r.reconfirm(c, body.Password); failed != nil {
		return failed
	}
	if body.RecoveryKey != "" {
		username, _ := ctxutil.Get[string](c, "username")
		if _, err := authutil.CheckRecovery(c.Request.Context(), r.deps.Database.Queries, authutil.CheckRecoveryParams{
			Username:    username,
			RecoveryKey: body.RecoveryKey,
		}); err != nil {
			switch {
			case errors.Is(err, authutil.ErrInvalidRecoveryKey):
				return serverutil.BadRequest(err)
			case errors.Is(err, authutil.ErrInvalidRecoveryPhrase):
				return serverutil.Forbidden(err)
			default:
				return serverutil.InternalServerError(err)
			}
		}
	}
	result, err := CreateKey(CreateKeyParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, Key: body.Key})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID})
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result)
}

func (r *router) deleteVault(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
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
	if err := DeleteVault(DeleteVaultParams{Ctx: c.Request.Context(), Database: r.deps.Database, UserID: principal.UserID}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID})
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// maxDeleteVaultRequestBytes bounds DELETE /vault's body, which holds only
// an auth key.
const maxDeleteVaultRequestBytes = 1 << 10

// errPasswordRequired is the 400 a DELETE /vault body that is not JSON gets.
var errPasswordRequired = errors.New("password is required")

func (r *router) deleteVaultItem(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := itemID(c)
	if failed != nil {
		return failed
	}
	if err := DeleteItem(DeleteItemParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, ID: id}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: id})
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) getVaultItem(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := itemID(c)
	if failed != nil {
		return failed
	}
	result, err := GetItem(GetItemParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID, ID: id})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	c.Header("ETag", ItemETag(result))
	return serverutil.Ok().WithData(result)
}

func (r *router) getVaultKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := GetKey(GetKeyParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listVaultItems(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := ListItems(ListItemsParams{Ctx: c.Request.Context(), Queries: r.deps.Database.Queries, UserID: principal.UserID})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Items)
}

func (r *router) updateVaultItem(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := itemID(c)
	if failed != nil {
		return failed
	}
	var body ItemFields
	if failed := bindBody(c, MaxItemRequestBytes, &body, ErrInvalidItem); failed != nil {
		return failed
	}
	result, err := UpdateItem(UpdateItemParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
		Fields:   body,
		IfMatch:  c.GetHeader("If-Match"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: id})
	c.Header("ETag", ItemETag(result))
	return serverutil.Ok().WithData(result)
}

func (r *router) getVaultState(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	state, err := GetState(c.Request.Context(), r.deps.Database, principal.UserID)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) commitVault(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body CommitRequest
	if failed := bindBody(c, MaxCommitRequestBytes, &body, ErrInvalidManifest); failed != nil {
		return failed
	}
	result, itemID, err := Commit(c.Request.Context(), r.deps.Database, principal.UserID, body)
	if conflict, ok := isConflictError(err); ok {
		return serverutil.NewResponse().
			WithStatusCode(http.StatusConflict).
			WithData(map[string]any{
				"error":   ErrCommitConflict.Error(),
				"counter": conflict.Counter,
			})
	}
	if errors.Is(err, ErrKeyNotFound) {
		return serverutil.Conflict(err)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	PublishChanged(PublishChangedParams{EventBus: r.deps.EventBus, UserID: principal.UserID, ItemID: itemID})
	return serverutil.Ok().WithData(result)
}
