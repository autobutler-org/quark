package v0_playback

import (
	"github.com/autobutler-org/quark/pkg/util/playbackutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /playback": {
		Summary:     "Get the caller's playback state for a video",
		Description: "Returns the caller's own resume position and watched flag for the video, all zero with no updatedAt when nothing is stored. Needs read access on the video.",
		Tags:        []string{"playback"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the video"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: playbackutil.State{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /playback": {
		Summary:         "Save the caller's resume position for a video",
		Description:     "Stores where the caller's player has got to. A position at or past 95% of the duration marks the video watched and resets the position to 0; an earlier one keeps the stored watched flag. Needs read access on the video.",
		Tags:            []string{"playback"},
		Request:         savePlaybackRequest{},
		RequestRequired: true,
		RequestDesc:     "Video reference, position and duration in milliseconds",
		Response:        playbackutil.State{},
		Errors:          []int{400, 404, 500},
	},
	"PUT /playback/watched": {
		Summary:         "Mark a video watched or unwatched for the caller",
		Description:     "Marking a video watched resets the caller's resume position to 0 and keeps the stored duration. Marking it unwatched forgets the caller's state for it, resume position included, and returns the zero state. Needs read access on the video.",
		Tags:            []string{"playback"},
		Request:         setWatchedRequest{},
		RequestRequired: true,
		RequestDesc:     "Video reference and the watched flag",
		Response:        playbackutil.State{},
		Errors:          []int{400, 404, 500},
	},
}
