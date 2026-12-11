package v0_settings

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

func (r *router) updateMySettings(c *gin.Context) *serverutil.Response {
	userID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}
	settings, err := usersettingsutil.Decode(http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := usersettingsutil.Save(c.Request.Context(), usersettingsutil.SaveParams{
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		Settings: settings,
	})
	if errors.Is(err, usersettingsutil.ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Settings)
}
