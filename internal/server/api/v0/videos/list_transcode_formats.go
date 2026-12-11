package v0_videos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/gin-gonic/gin"
)

// listTranscodeFormats godoc
// @Summary List transcode formats
// @Description Lists the video formats POST /videos/transcode writes, in display order. With relPath, only the ones the video there can be converted to: those whose container holds its codecs and that the device can write it into, leaving out its own format. A fragmented MP4 has none. Without it, every format the device writes, whatever a given video's codecs allow. A relPath that is missing is a 404; one that cannot be read as a video, damaged or in a container the device does not read, is a 422.
// @Tags videos
// @Produce json
// @Param serial query string false "Device serial"
// @Param relPath query string false "Relative path to the video the formats are for"
// @Success 200 {object} transcodeFormatsResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 422 {object} videoRefusalJSON "Unprocessable Entity — the file can't be read as a video"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /videos/transcode/formats [get]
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
