package v0_hostname

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /hostname": {
		Summary:     "Get the device hostname",
		Description: "The device's hostname, the name it answers to on the local network when that differs (another device already had the name, so Avahi took the next free one), and whether this Quark can be renamed. A Quark that is not the installed Linux service reports available false with a reason. Admin-only.",
		Tags:        []string{"hostname"},
		Response:    hostnameResponse{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /hostname": {
		Summary:         "Rename the device",
		Description:     "Sets the device's hostname with no reboot, and publishes hostname_changed. The device then answers to the new name under .local, advertises itself as \"Quark on\" that name, and serves a regenerated TLS certificate that covers the new name, so an app that saved the old address has to move to the new one. hostname is one RFC 1123 label: 1 to 63 lowercase letters, digits or hyphens, with at least one letter and no hyphen at either end. advertisedHostname in the answer differs from hostname when another device already had the name; that can take a second to show, so read GET /hostname afterwards. Admin-only.",
		Tags:            []string{"hostname"},
		Request:         setHostnameBody{},
		RequestRequired: true,
		RequestDesc:     "The new hostname",
		Response:        hostnameResponse{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
}
