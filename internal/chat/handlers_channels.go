package chat

import (
	"bytes"
	"encoding/json"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"strconv"
)

func (r *router) createChannel(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	var body createChannelBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidName)
	}
	result, err := CreateChannel(CreateChannelParams{
		Ctx:          c.Request.Context(),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		Principal:    principal,
		Name:         body.Name,
		Topic:        body.Topic,
		Anonymous:    body.Anonymous,
		AreaID:       body.AreaID,
		AreaPosition: body.AreaPosition,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result)
}

func (r *router) deleteChannel(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	if _, err := DeleteChannel(DeleteChannelParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		DataDir:   storageutil.GetDataDir(),
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) listChannels(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	result, err := ListChannels(ListChannelsParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
		All:       c.Query("all") == "1",
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) updateChannel(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	rawBody, err := c.GetRawData()
	if err != nil {
		return serverutil.BadRequest(ErrInvalidName)
	}
	var body updateChannelBody
	if err := json.Unmarshal(rawBody, &body); err != nil {
		return serverutil.BadRequest(ErrInvalidName)
	}
	clearArea := body.ClearArea
	var rawFields map[string]json.RawMessage
	if json.Unmarshal(rawBody, &rawFields) == nil {
		if rawArea, present := rawFields["areaId"]; present && bytes.Equal(bytes.TrimSpace(rawArea), []byte("null")) {
			clearArea = true
		}
	}
	result, err := UpdateChannel(UpdateChannelParams{
		Ctx:             c.Request.Context(),
		Database:        r.deps.Database,
		EventBus:        r.deps.EventBus,
		Principal:       principal,
		ChannelID:       id,
		Name:            body.Name,
		Topic:           body.Topic,
		SlowModeSeconds: body.SlowModeSeconds,
		HideHistory:     body.HideHistory,
		AreaID:          body.AreaID,
		ClearArea:       clearArea,
		AreaPosition:    body.AreaPosition,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Channel)
}

func (r *router) setRetention(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body setRetentionBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidRetention)
	}
	result, err := SetRetention(SetRetentionParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		Days:      body.Days,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) openDirectMessage(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	var body openDirectMessageBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrDirectMessageMembers)
	}
	result, err := OpenDirectMessage(OpenDirectMessageParams{
		Ctx:           c.Request.Context(),
		Database:      r.deps.Database,
		EventBus:      r.deps.EventBus,
		Principal:     principal,
		UserIDs:       body.UserIDs,
		FromChannelID: body.FromChannelID,
	})
	if err != nil {
		return chatError(err)
	}
	status := http.StatusOK
	if result.Created {
		status = http.StatusCreated
	}
	return serverutil.NewResponse().WithStatusCode(status).WithData(result.Channel)
}

func (r *router) listMembers(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	result, err := ListMembers(ListMembersParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
		ChannelID: id,
		DataDir:   storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) setMember(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body setMemberBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	permissions, err := ParsePerms(body.Permissions)
	if err != nil {
		return chatError(err)
	}
	result, err := SetMember(SetMemberParams{
		Ctx:         c.Request.Context(),
		Database:    r.deps.Database,
		EventBus:    r.deps.EventBus,
		Principal:   principal,
		ChannelID:   id,
		UserID:      body.UserID,
		GroupID:     body.GroupID,
		Permissions: permissions,
		DataDir:     storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) removeMember(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body removeMemberBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	result, err := RemoveMember(RemoveMemberParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		UserID:    body.UserID,
		GroupID:   body.GroupID,
		DataDir:   storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) setMemberAlias(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body setMemberAliasBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidAlias)
	}
	result, err := SetAlias(SetAliasParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		UserID:    body.UserID,
		Alias:     body.Alias,
		DataDir:   storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listChannelEvents(c *gin.Context) *serverutil.Response {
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
	after, _ := strconv.ParseInt(c.Query("after"), 10, 64)
	limit := apiutil.ParseLimit(c)
	result, err := ListEvents(ListEventsParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id, After: after, Limit: limit,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) signChannelEvent(c *gin.Context) *serverutil.Response {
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
	eventID, err := strconv.ParseInt(c.Param("eventId"), 10, 64)
	if err != nil || eventID <= 0 {
		return serverutil.NotFound(ErrEventNotFound)
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxKeysRequestBytes)
	var body signEventBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(ErrInvalidGrant)
	}
	result, err := SignEvent(SignEventParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal, ChannelID: id, EventID: eventID, Signature: body.Signature,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Event)
}
