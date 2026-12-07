package v0_settings

import (
	"errors"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/provisionutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/gin-gonic/gin"
)

// callerID returns the signed-in user's id. It is the only id the /settings/me
// routes act on, so one account cannot reach another's settings.
func callerID(c *gin.Context) (int64, error) {
	userID, ok := ctxutil.Get[int64](c, "userID")
	if !ok || userID == 0 {
		return 0, errors.New("authentication required")
	}
	return userID, nil
}

// callerQueries returns the database the /settings/me routes keep an
// account's settings in.
func callerQueries(c *gin.Context) (db.Querier, error) {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok || deps.Database() == nil {
		return nil, errors.New("database unavailable")
	}
	return deps.Database().Queries, nil
}

// remoteAccessResponse pairs the derived on/off state with what the tsnet
// node is actually doing, so "on, but not connected" is visible (#1815).
// On requires enrollment. A stored flag without it is needsSetup, and the
// node status is left out so a stale node cannot read as connected (#3611).
// The support identity is there whenever the Quark has enrolled (#4543).
func remoteAccessResponse(enabled bool) RemoteAccessResponse {
	view := remoteutil.DeriveAccessState(enabled, remoteutil.Enrolled())
	identity := remoteutil.Identity()
	response := RemoteAccessResponse{
		NeedsSetup: view.NeedsSetup,
		Household:  identity.Household,
		NodeName:   identity.NodeName,
	}
	if view.On {
		status := remoteutil.Status()
		response.Enabled = true
		response.Connected = status.Connected
		response.RemoteURL = status.RemoteURL
		response.Error = status.Error
	}
	return response
}

// provisionAuthKey is remoteutil.Enable's provisionFn: a fresh key from
// the provisioning service, in the Quark's own household.
func provisionAuthKey() (string, error) {
	result, err := provisionutil.Enroll()
	return result.AuthKey, err
}
