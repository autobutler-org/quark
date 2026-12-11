package v0_videos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listTranscodeFormats(c *gin.Context) *serverutil.Response {
	formats := videoutil.Formats()
	if relPath := c.Query("relPath"); relPath != "" {
		serial := c.Query("serial")
		access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
		if resp != nil {
			return resp
		}
		if !access.Check(serial, relPath, accessutil.Read).Readable {
			return serverutil.NotFound(v0.ErrVideoNotFound)
		}
		video, resp := r.openVideo(c, serial, relPath)
		if resp != nil {
			return resp
		}
		defer video.Close()
		var err error
		if formats, err = videoutil.Targets(video); err != nil {
			return openError(err, relPath)
		}
	}
	resp := transcodeFormatsResponse{Formats: make([]transcodeFormatJSON, 0, len(formats))}
	for _, f := range formats {
		resp.Formats = append(resp.Formats, transcodeFormatJSON{Format: string(f), Label: f.Label()})
	}
	return serverutil.Ok().WithData(resp)
}
