package v0_chat

import (
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getUserKeys(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if _, failed := v0.Principal(c); failed != nil {
		return failed
	}
	userID, err := strconv.ParseInt(c.Param("userId"), 10, 64)
	if err != nil || userID <= 0 {
		return serverutil.NotFound(chatutil.ErrKeysNotFound)
	}
	result, err := chatutil.GetPublicKeys(chatutil.GetPublicKeysParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  userID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.PublicKeys)
}
