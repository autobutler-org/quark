package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/provisionutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
)

// remoteAccessResponse pairs the derived on/off state with what the tsnet
// node is actually doing, so "on, but not connected" is visible (#1815).
// On requires enrollment. A stored flag without it is needsSetup, and the
// node status is left out so a stale node cannot read as connected (#3611).
// The support identity is there whenever the Quark has enrolled (#4543).
func remoteAccessResponse(remote *remoteutil.Manager, enabled bool) RemoteAccessResponse {
	view := remoteutil.DeriveAccessState(enabled, remote.Enrolled())
	identity := remote.Identity()
	response := RemoteAccessResponse{
		NeedsSetup: view.NeedsSetup,
		Household:  identity.Household,
		NodeName:   identity.NodeName,
	}
	if view.On {
		status := remote.Status()
		response.Enabled = true
		response.Connected = status.Connected
		response.RemoteURL = status.RemoteURL
		response.Error = status.Error
	}
	return response
}

// provisionAuthKey is remoteutil.Manager.Enable's provisionFn: a fresh key from
// the provisioning service, in the Quark's own household.
func (r *adminRouter) provisionAuthKey() (string, error) {
	result, err := provisionutil.Enroll(r.deps.Settings)
	return result.AuthKey, err
}
