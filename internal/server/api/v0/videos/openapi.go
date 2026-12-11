package v0_videos

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /videos/metadata": {
		Summary:     "Get metadata for a single video file",
		Description: "Returns duration, resolution, codec, bitrate, framerate, rotation, and the caller's own favorite state and album membership for the specified video.",
		Tags:        []string{"videos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the video file"},
		},
		Response: VideoMetadataJSON{},
		Errors:   []int{400, 404, 422, 500},
	},
	"POST /videos/transcode": {
		Summary:         "Queue a video transcode",
		Description:     "Queues a background job that copies the source video's streams, without re-encoding them, into a new file beside it in one of the formats GET /videos/transcode/formats lists for it. A format that cannot hold the video's codecs, or that is its own, is a 400, and so is any quality but original. A file that can't be read as a video is a 422. The output never overwrites a file. Follow the job with GET /jobs/{id} or the job_* events; an upload event announces the output file. Needs read access on the video and write access on its folder; the job runs as, and its output is owned by, the caller.",
		Tags:            []string{"videos"},
		Request:         transcodeVideoRequest{},
		RequestRequired: true,
		RequestDesc:     "Transcode request",
		ResponseStatus:  202,
		Response:        transcodeVideoResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"GET /videos/transcode/formats": {
		Summary:     "List transcode formats",
		Description: "Lists the video formats POST /videos/transcode writes, in display order. With relPath, only the ones the video there can be converted to: those whose container holds its codecs and that the device can write it into, leaving out its own format. A fragmented MP4 has none. Without it, every format the device writes, whatever a given video's codecs allow. A relPath that is missing is a 404; one that cannot be read as a video, damaged or in a container the device does not read, is a 422.",
		Tags:        []string{"videos"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Description: "Relative path to the video the formats are for"},
		},
		Response: transcodeFormatsResponse{},
		Errors:   []int{400, 404, 422, 500},
	},
	"POST /videos/trim": {
		Summary:         "Trim a video clip",
		Description:     "Copies the sub-clip [startMs, endMs] of the source video into a new file beside it without re-encoding (fast, lossless). The clip is shown from startMs: the frames back to the keyframe before it are kept but hidden, so they still decode. actualStartMs reports where the clip is shown from, which is startMs except where there is nothing to hide the lead-in behind or nothing to hide: a start before the video's first keyframe or past its last frame, or a TS output, begins at that keyframe instead. An endMs at or past the end of the video keeps the rest of it; a startMs at or past the end is a 400. The clip keeps the source's format where the device writes it and is an MP4 otherwise. The original file is not modified. An MPEG-TS or fragmented MP4 source cannot be trimmed and is a 422, and so is a file that can't be read as a video; a 422's reason names which. Needs read access on the video and write access on its folder; the caller owns the new clip.",
		Tags:            []string{"videos"},
		Request:         trimVideoRequest{},
		RequestRequired: true,
		RequestDesc:     "Trim request",
		Response:        trimVideoResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
}
