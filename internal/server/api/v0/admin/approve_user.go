package v0_admin

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/requestlogutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) approveUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := authutil.ApproveRequest(c.Request.Context(), authutil.ApproveRequestParams{
		Database: r.deps.Database,
		Username: c.Param("username"),
		Files:    files,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.recordDecision(c, c.Param("username"), requestlogutil.OutcomeApproved)
	r.copyCallerSettings(c, result.UserID)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.Ok()
}
