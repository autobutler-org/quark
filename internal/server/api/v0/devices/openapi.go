package v0_devices

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /devices": {
		Summary:     "List connected devices",
		Description: "Returns the unique client IP + User-Agent combinations that have connected to the quark, most recently seen first, with current set on the one that matches this request. The list is bounded: the least recently seen are dropped past a cap and after a month unseen.",
		Tags:        []string{"devices"},
		Response:    []ConnectedDeviceJSON{},
		Errors:      []int{500},
	},
	"DELETE /devices/{id}": {
		Summary:     "Remove a connected device record",
		Description: "Deletes a connected device entry by ID",
		Tags:        []string{"devices"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Device ID"},
		},
		Errors: []int{400, 500},
	},
}
