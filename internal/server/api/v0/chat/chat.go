// Package v0_chat serves /api/v0/chat: the chat channels the caller belongs to, creating, renaming and deleting
// channels, POST /chat/dms opening a direct message (#2423), which no admin outside it can see or manage, listing and changing a channel's members, PUT /chat/channels/:id/members/alias renaming a member's pseudonym in an anonymous channel (#2949), any member their own and a holder of manage_members or an admin anyone's, PUT /chat/channels/:id/keys/me publishing the caller's keys for one, and each account's chat keys, where /chat/keys/me holds the
// caller's wrapped identity and /chat/keys/:userId serves any account's public keys. /chat/channels/:id/keys serves
// a channel's key versions and the caller's key grants, with /keys/pending and /keys/grants for filling other
// members' grants, POST /keys/regenerate for an admin who already holds read_messages to mint the next version
// when the channel is stuck, and DELETE /keys/grants/:version for rejecting the caller's own, /chat/channels/:id/events its signed membership and key events, and /chat/channels/:id/messages
// its encrypted messages, which PUT /chat/messages/:id lets their author edit and DELETE deletes, GET
// /chat/messages/:id/replies pages the replies in a message's side conversation, /chat/channels/:id/branches the channel's side conversations, and PUT /chat/messages/:id/read the caller's read marker there, and /chat/channels/:id/read moves the caller's read
// marker, which the unread counts in the channel list are counted from. POST /chat/channels/:id/typing tells the
// other readers the caller is typing, and stores nothing. /chat/messages/:id/reactions adds an encrypted reaction
// to a message and /chat/reactions/:id removes one. PUT /chat/messages/:id/answer answers a poll message,
// /chat/messages/:id/answers lists the answers the caller may see, and POST /chat/messages/:id/close closes a poll
// for its author. PUT and GET /chat/channels/:id/attachments/:attachmentId store and serve an attachment's ciphertext.
// POST /chat/channels/:id/keys/regenerate is the one admin-only route, and it still needs
// read_messages: another member gets 403, and anyone without read_messages gets 404. Admins may manage any
// named channel but, like everyone else, list only the channels they are members of, and keys, events and messages
// are for members alone. A channel the caller may not see is a 404.
package v0_chat

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Deps holds the dependencies for the /api/v0/chat router.
type Deps struct {
	ChatRateLimiter *ratelimitutil.Limiter
	Database        *db.DatabaseSqlc
	EventBus        *eventbus.Bus
}

// NewRouter returns the chat routes.
func NewRouter(deps Deps) serverutil.Router {
	if deps.ChatRateLimiter == nil {
		deps.ChatRateLimiter = ratelimitutil.NewWithRate(10, 100)
	}
	return &router{deps: deps}
}
