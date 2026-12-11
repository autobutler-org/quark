package v0_users

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

func (r *router) setAvatar(c *gin.Context) *serverutil.Response {
	userID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}
	part, err := filePart(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	defer part.Close()

	result, err := avatarutil.Save(avatarutil.SaveParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
		Source:  part,
	})
	switch {
	case errors.Is(err, avatarutil.ErrTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, avatarutil.ErrNotImage):
		return serverutil.BadRequest(avatarutil.ErrNotImage)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	r.publishAccountChanged()
	return serverutil.Ok().WithData(SetAvatarResponse{AvatarUpdatedAt: result.UpdatedAt.UnixMilli()})
}
