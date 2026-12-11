package v0_settings

import (
	"errors"
	"log"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// errPairDevice is what the client reads when the provisioning service could
// not mint a key. The Go error goes to the log.
var errPairDevice = errors.New("the Quark could not get a key for this device, the Quark's log has the details")

func (r *router) pairDevice(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(v0.ErrNotAuthenticated)
	}
	result, err := r.deps.Remote.PairDevice(remoteutil.PairDeviceParams{
		Account: username,
		Limiter: r.deps.PairDeviceRateLimiter,
	})
	switch {
	case errors.Is(err, remoteutil.ErrCustomTailnet),
		errors.Is(err, remoteutil.ErrRemoteAccessOff),
		errors.Is(err, remoteutil.ErrNoHousehold):
		return serverutil.Conflict(err)
	case errors.Is(err, remoteutil.ErrNotConnected):
		return serverutil.ServiceUnavailable(err)
	case errors.Is(err, remoteutil.ErrTooManyPairs):
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
	case err != nil:
		log.Printf("[remote] failed to pair a device: %v", err)
		return serverutil.InternalServerError(errPairDevice)
	}
	return serverutil.Ok().WithData(PairDeviceResponse(result))
}
