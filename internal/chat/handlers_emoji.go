package chat

import (
	"net/http"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// publishEmojiChanged tells open apps to fetch the library again. It does not
// say which emoji changed.
func (r *router) publishEmojiChanged() {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventChatEmojiChanged})
	}
}

func (r *router) listEmoji(*gin.Context) *serverutil.Response {
	result, err := ListEmoji(storageutil.GetDataDir())
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getEmoji(c *gin.Context) *serverutil.Response {
	file, updatedAt, err := OpenEmoji(storageutil.GetDataDir(), c.Param("name"))
	if err != nil {
		return chatError(err)
	}
	defer file.Close()
	photos.ServeVersioned(c, file, updatedAt, "image/png")
	return nil
}

func (r *router) putEmoji(c *gin.Context) *serverutil.Response {
	part, err := apiutil.FilePart(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	defer part.Close()
	emoji, err := AddEmoji(storageutil.GetDataDir(), c.Param("name"), part)
	if err != nil {
		return chatError(err)
	}
	r.publishEmojiChanged()
	return serverutil.Ok().WithData(emoji)
}

func (r *router) deleteEmoji(c *gin.Context) *serverutil.Response {
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if !principal.IsAdmin {
		return chatError(ErrEmojiAdminOnly)
	}
	if err := RemoveEmoji(storageutil.GetDataDir(), c.Param("name")); err != nil {
		return chatError(err)
	}
	r.publishEmojiChanged()
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
