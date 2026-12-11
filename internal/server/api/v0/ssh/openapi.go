package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"PUT /ssh/enabled": {
		Summary:         "Turn SSH access on or off",
		Description:     "Starts sshd and opens port 22, or stops sshd and closes the port. The choice survives a reboot. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         setSSHEnabledBody{},
		RequestRequired: true,
		RequestDesc:     "Whether SSH access should be on",
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /ssh/keys": {
		Summary:     "Stop a public key signing in over SSH",
		Description: "Removes the allowed key with the given SHA256 fingerprint. The fingerprint is a query parameter because it can contain a slash. Admin-only.",
		Tags:        []string{"ssh"},
		Params: []serverutil.ParamSpec{
			{Name: "fingerprint", In: "query", Required: true, Description: "SHA256 fingerprint, as SHA256:..."},
		},
		Errors: []int{400, 401, 403, 404, 409, 500},
	},
	"POST /ssh/keys": {
		Summary:         "Allow a public key to sign in over SSH",
		Description:     "Adds one OpenSSH public key to those allowed to sign in as quark. Options such as command= are dropped. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         addSSHKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The public key",
		ResponseStatus:  201,
		Response:        sshutil.Key{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /ssh/password": {
		Summary:     "Clear the SSH login password",
		Description: "Removes the quark login account's password, so only allowed keys can sign in. Admin-only.",
		Tags:        []string{"ssh"},
		Errors:      []int{401, 403, 409, 500},
	},
	"PUT /ssh/password": {
		Summary:         "Set the SSH login password",
		Description:     "Sets the password for the quark login account. Quark does not store it. At least 12 characters, no control characters. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         setSSHPasswordBody{},
		RequestRequired: true,
		RequestDesc:     "The new password",
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"GET /ssh/status": {
		Summary:     "Get SSH access status",
		Description: "Whether SSH access can be managed on this Quark (and why not), whether sshd is running, and the public keys allowed to sign in as quark. Admin-only.",
		Tags:        []string{"ssh"},
		Response:    sshStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
}
