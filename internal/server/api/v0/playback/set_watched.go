package v0_playback

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/playbackutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) setWatched(c *gin.Context) *serverutil.Response {
	var req setWatchedRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	t, refusal := r.resolveTarget(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := playbackutil.SetWatched(c.Request.Context(), playbackutil.SetWatchedParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
		Watched:      req.Watched,
	})
	return stateResponse(result.State, err)
}
