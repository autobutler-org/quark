package chat

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// joinRoomBody is a join of a voice room. Byte fields are base64.
type joinRoomBody struct {
	// JoinID is 16 random bytes, new for each join.
	JoinID []byte `json:"joinId"`
	// Announcement is sealed by the caller's app, at most 2 KiB.
	Announcement []byte `json:"announcement"`
	// Rejoin is true when the app is reconnecting.
	Rejoin bool `json:"rejoin,omitempty"`
}

// leaveRoomBody names the join to end, base64.
type leaveRoomBody struct {
	JoinID []byte `json:"joinId"`
}

// removeFromRoomBody names whose join to end, and which, base64.
type removeFromRoomBody struct {
	UserID int64  `json:"userId"`
	JoinID []byte `json:"joinId"`
}

// joinRefusedBody is the 409 for ErrVoiceUnavailable and ErrTakenOut, which an
// app tells apart from the other reasons a join is refused.
type joinRefusedBody struct {
	Error  string `json:"error"`
	Reason string `json:"reason" enum:"voice_unavailable,taken_out"`
}

// joinRefusals are the reasons in a joinRefusedBody.
var joinRefusals = map[error]string{ErrVoiceUnavailable: VoiceUnavailableReason, ErrTakenOut: TakenOutReason}

func (r *router) listRooms(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := ListRooms(c.Request.Context(), r.deps.Database, r.deps.Rooms, principal, r.deps.MultiInstance)
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getRoom(c *gin.Context) *serverutil.Response {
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
	result, err := GetRoom(c.Request.Context(), r.deps.Database, r.deps.Rooms, principal, id)
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) joinRoom(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "room"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxRoomRequestBytes)
	var body joinRoomBody
	// A body that doesn't decode is judged after the permission check, so an
	// outsider gets the same 404 whatever they send.
	if err := c.ShouldBindJSON(&body); err != nil {
		body = joinRoomBody{}
	}
	result, err := JoinRoom(JoinRoomParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Tracker: r.deps.Rooms, Principal: principal,
		ChannelID: id, JoinID: body.JoinID, Announcement: body.Announcement, Rejoin: body.Rejoin,
		MultiInstance: r.deps.MultiInstance,
	})
	for refusal, reason := range joinRefusals {
		if errors.Is(err, refusal) {
			return serverutil.NewResponse().WithStatusCode(http.StatusConflict).
				WithData(joinRefusedBody{Error: err.Error(), Reason: reason})
		}
	}
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) leaveRoom(c *gin.Context) *serverutil.Response {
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
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxRoomRequestBytes)
	var body leaveRoomBody
	// As in joinRoom, the permission check comes before a bad body.
	if err := c.ShouldBindJSON(&body); err != nil {
		body = leaveRoomBody{}
	}
	if err := LeaveRoom(c.Request.Context(), r.deps.Database, r.deps.Rooms, principal, id, body.JoinID); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) removeFromRoom(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "room"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxRoomRequestBytes)
	var body removeFromRoomBody
	// As in joinRoom, the permission check comes before a bad body.
	if err := c.ShouldBindJSON(&body); err != nil {
		body = removeFromRoomBody{}
	}
	if err := TakeOutOfRoom(c.Request.Context(), r.deps.Database, r.deps.Rooms, principal, id, body.UserID, body.JoinID); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// signalRoom passes an app's audio connection on to the audio server. It
// writes the response itself.
func (r *router) signalRoom(c *gin.Context) *serverutil.Response {
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if r.deps.Rooms.audio == nil {
		return chatError(ErrVoiceUnavailable)
	}
	r.deps.Rooms.audio.ServeSignal(c.Writer, c.Request, principal.UserID, c.Param("path"))
	return nil
}
