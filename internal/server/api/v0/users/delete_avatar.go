package v0_users

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

func (r *router) deleteAvatar(c *gin.Context) *serverutil.Response {
	userID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}
	result, err := avatarutil.Remove(avatarutil.RemoveParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if result.Removed {
		r.publishAccountChanged()
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
