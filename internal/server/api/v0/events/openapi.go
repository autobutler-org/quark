package v0_events

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /events": {
		Summary:        "Stream real-time file/device events",
		Description:    "Upgrades the connection to WebSocket and pushes JSON events for file system mutations (upload, delete, move, new_folder). Each connection hears only events about paths its user can read; admins hear every event. A connection closes once its account is turned off, deleted, promoted or demoted.",
		Tags:           []string{"events"},
		ResponseStatus: 101,
		ResponseDesc:   "Switching Protocols",
		Response:       "",
		Errors:         []int{400},
	},
}
