package v0_playback

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.ApiRoute("GET", "/playback", r.getPlayback),
		serverutil.ApiRoute("PUT", "/playback", r.savePlayback),
		serverutil.ApiRoute("PUT", "/playback/watched", r.setWatched),
	}
}

// target is the video a request names, once the caller is known to be able to
// read it and it is known to exist.
type target struct {
	store        vfs.MetadataStore
	userID       int64
	deviceSerial string
	relPath      string
}

type savePlaybackRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	PositionMs   int64  `json:"positionMs"`
	DurationMs   int64  `json:"durationMs"`
}

type setWatchedRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	Watched      bool   `json:"watched"`
}
