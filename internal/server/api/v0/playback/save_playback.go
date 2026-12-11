package v0_playback

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/playbackutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) savePlayback(c *gin.Context) *serverutil.Response {
	var req savePlaybackRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	t, refusal := r.resolveTarget(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := playbackutil.Save(c.Request.Context(), playbackutil.SaveParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
		PositionMs:   req.PositionMs,
		DurationMs:   req.DurationMs,
	})
	return stateResponse(result.State, err)
}
