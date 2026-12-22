package chat

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"log"
	"net/http"
	"strconv"
)

func (r *router) getMyKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := GetKeys(GetKeysParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Keys)
}

func (r *router) putMyKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxKeysRequestBytes)
	var body Keys
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidKeys)
	}
	result, err := PutKeys(PutKeysParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		Keys:    body,
	})
	if err != nil {
		return chatError(err)
	}
	// Newly published or replaced keys make the caller pending in its
	// channels. Best-effort: clients also check when they open a channel.
	if _, err := NotifyKeyNeeded(NotifyKeyNeededParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus,
	}); err != nil {
		log.Printf("[chat] key needs after new keys: %v", err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getUserKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if _, failed := apiutil.Principal(c); failed != nil {
		return failed
	}
	userID, err := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err != nil || userID <= 0 {
		return serverutil.NotFound(ErrKeysNotFound)
	}
	result, err := GetPublicKeys(GetPublicKeysParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  userID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getChannelKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	result, err := GetChannelKeys(GetChannelKeysParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) putMyChannelKeys(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body putMyChannelKeysBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidKeys)
	}
	result, err := PutChannelKeys(PutChannelKeysParams{
		Ctx:           c.Request.Context(),
		Database:      r.deps.Database,
		EventBus:      r.deps.EventBus,
		Principal:     principal,
		ChannelID:     id,
		BoxPublicKey:  body.BoxPublicKey,
		SignPublicKey: body.SignPublicKey,
		KemPublicKey:  body.KemPublicKey,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) createKeyVersion(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "keys"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxKeysRequestBytes)
	var body createKeyVersionBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGrant)
	}
	result, err := CreateKeyVersion(CreateKeyVersionParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		Version:   body.Version,
		SealedKey: body.SealedKey,
		Signature: body.Signature,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) regenerateKeyVersion(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	// The same bucket as POST /keys (#2485): regenerating is another way to
	// mint a version, and an admin must not bury the channel under them.
	if limited := r.rateLimited(principal, "keys"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxKeysRequestBytes)
	var body createKeyVersionBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGrant)
	}
	result, err := CreateKeyVersion(CreateKeyVersionParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		EventBus:   r.deps.EventBus,
		Principal:  principal,
		ChannelID:  id,
		Version:    body.Version,
		SealedKey:  body.SealedKey,
		Signature:  body.Signature,
		Regenerate: true,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listPendingGrants(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	result, err := ListPendingGrants(ListPendingGrantsParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) uploadGrants(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "grants"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxGrantsRequestBytes)
	var body uploadGrantsBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGrant)
	}
	result, err := UploadGrants(UploadGrantsParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		Grants:    body.Grants,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) deleteKeyGrant(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	version, err := strconv.ParseInt(c.Param("version"), 10, 64)
	if err != nil || version <= 0 {
		return serverutil.NotFound(ErrGrantNotFound)
	}
	// An app from before #5244 can't open an X-Wing grant and would delete
	// it for every device on the account. Only an app that sends format=2
	// knows the grant it rejects is in the current format.
	if c.Query("format") != "2" {
		return serverutil.BadRequest(ErrGrantFormat)
	}
	result, err := RejectGrant(RejectGrantParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus,
		Principal: principal, ChannelID: id, Version: version,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}
