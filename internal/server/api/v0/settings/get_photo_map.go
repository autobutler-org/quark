package v0_settings

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getPhotoMap(c *gin.Context) *serverutil.Response {
	userID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		Settings: r.deps.Settings,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
