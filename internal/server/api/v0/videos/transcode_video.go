package v0_videos

import (
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// transcodeVideo godoc
// @Summary Queue a video transcode
// @Description Queues a background job that copies the source video's streams, without re-encoding them, into a new file beside it in one of the formats GET /videos/transcode/formats lists for it. A format that cannot hold the video's codecs, or that is its own, is a 400, and so is any quality but original. A file that can't be read as a video is a 422. The output never overwrites a file. Follow the job with GET /jobs/{id} or the job_* events; an upload event announces the output file. Needs read access on the video and write access on its folder; the job runs as, and its output is owned by, the caller.
// @Tags videos
// @Accept json
// @Produce json
// @Param body body transcodeVideoRequest true "Transcode request"
// @Success 202 {object} transcodeVideoResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 422 {object} videoRefusalJSON "Unprocessable Entity — the file can't be read as a video"
// @Failure 500 {object} serverutil.Response "Internal Server Error — the job could not be queued; the cause is logged"
// @Security BearerAuth
// @Router /videos/transcode [post]
func transcodeVideo(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req transcodeVideoRequest
	if err := json.NewDecoder(c.Request.Body).Decode(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}

	// Access comes before validation, so a caller who can't read the video
	// can't tell a missing file from a bad request.
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if resp := checkEdit(access, view, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	result, err := transcodeutil.Enqueue(c.Request.Context(), transcodeutil.EnqueueParams{
		Queue:    deps.JobQueue(),
		Registry: deps.VFSRegistry(),
		Params: transcodeutil.Params{
			RelPath: req.RelPath,
			Serial:  req.Serial,
			Format:  videoutil.Format(req.Format),
			Quality: req.Quality,
		},
		UserID: access.Principal().UserID,
	})
	switch {
	case errors.Is(err, transcodeutil.ErrInvalidFormat), errors.Is(err, transcodeutil.ErrInvalidQuality),
		errors.Is(err, transcodeutil.ErrInvalidPath):
		return serverutil.BadRequest(err)
	case errors.Is(err, transcodeutil.ErrSourceNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, videoutil.ErrNotAVideo):
		return openError(err, req.RelPath)
	case err != nil:
		// Nothing else records why, and the job was never created (#3422).
		slog.Error("transcode: could not queue the conversion", "path", req.RelPath, "serial", req.Serial, "format", req.Format, "err", err)
		return serverutil.InternalServerError(fmt.Errorf("couldn't queue the conversion: %w", err))
	}

	return serverutil.Accepted().WithContentType(serverutil.ContentTypeJSON).
		WithData(transcodeVideoResponse{JobID: result.Job.ID})
}

var transcodeVideoRoute = serverutil.ApiRoute(
	"POST", "/videos/transcode", transcodeVideo,
)
