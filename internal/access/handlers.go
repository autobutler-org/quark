// Package access serves HTTP endpoints for managing per-path access grants.
package access

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listAccess(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := accessutil.ListGrants(accessutil.ListGrantsParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		Access:       access,
		DeviceSerial: c.Query("serial"),
		Path:         c.Query("relPath"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listPrincipals(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	result, err := accessutil.ListPrincipals(accessutil.ListPrincipalsParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listSharedWithMe(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	username, _ := ctxutil.Get[string](c, "username")

	result, err := accessutil.ListSharedWithMe(accessutil.ListSharedWithMeParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Access:   access,
		Username: username,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) revokeAccess(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body revokeAccessBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	owners := r.otherOwners(c, access, body.DeviceSerial, body.RelPath)

	result, err := accessutil.RevokeGrant(accessutil.RevokeGrantParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		Access:       access,
		DeviceSerial: body.DeviceSerial,
		Path:         body.RelPath,
		UserID:       body.UserID,
		GroupID:      body.GroupID,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordAdminChange(c, owners, result.RelPath, map[string]any{
		"change": "removed", "userId": body.UserID, "groupId": body.GroupID,
	})
	return serverutil.Ok().WithData(result)
}

// otherOwners is the accounts that own a path an admin is about to change the
// sharing of without owning it themselves, read before the change so an admin
// who makes themselves an owner is still recorded. It is nil for a caller who
// is not an admin, who owns the path, or when the path has no owning account.
func (r *router) otherOwners(c *gin.Context, access accessutil.Access, serial, relPath string) []audit.Account {
	caller := access.Principal()
	if !caller.IsAdmin {
		return nil
	}
	// A path that cannot be shared lists nothing, and the change is refused.
	grants, err := accessutil.ListGrants(accessutil.ListGrantsParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Access: access, DeviceSerial: serial, Path: relPath,
	})
	if err != nil {
		return nil
	}
	var owners []audit.Account
	for _, grant := range grants.Grants {
		if grant.UserID == 0 || grant.Level != accessutil.Owner.String() {
			continue
		}
		if grant.UserID == caller.UserID {
			return nil
		}
		owners = append(owners, audit.Account{ID: grant.UserID, Username: grant.Name})
	}
	return owners
}

// recordAdminChange adds an admin's change to the sharing of a path to the
// audit log (#5416), once for each account that owned it, so every owner can
// see it.
func (r *router) recordAdminChange(c *gin.Context, owners []audit.Account, relPath string, metadata map[string]any) {
	for _, owner := range owners {
		audit.Log(c.Request.Context(), r.deps.Database.Queries, audit.Entry{
			Actor:    audit.Caller(c),
			Target:   owner,
			Action:   audit.ActionPathAccessAdminChanged,
			Scope:    relPath,
			Metadata: metadata,
		})
	}
}

func (r *router) setAccess(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var body setAccessBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	owners := r.otherOwners(c, access, body.DeviceSerial, body.RelPath)

	result, err := accessutil.SetGrant(accessutil.SetGrantParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		Access:       access,
		DeviceSerial: body.DeviceSerial,
		Path:         body.RelPath,
		UserID:       body.UserID,
		GroupID:      body.GroupID,
		Level:        accessutil.ParseLevel(body.Level),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordAdminChange(c, owners, result.RelPath, map[string]any{
		"change": "set", "userId": body.UserID, "groupId": body.GroupID, "level": body.Level,
	})
	return serverutil.Ok().WithData(result)
}
