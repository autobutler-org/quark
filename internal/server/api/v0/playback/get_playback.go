package v0_playback

import (
	"github.com/autobutler-org/quark/pkg/util/playbackutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getPlayback(c *gin.Context) *serverutil.Response {
	t, refusal := r.resolveTarget(c, c.Query("deviceSerial"), c.Query("relPath"))
	if refusal != nil {
		return refusal
	}
	result, err := playbackutil.Get(c.Request.Context(), playbackutil.GetParams{
		Queries:      t.queries,
		UserID:       t.userID,
		DeviceSerial: t.deviceSerial,
		RelPath:      t.relPath,
	})
	return stateResponse(result.State, err)
}
