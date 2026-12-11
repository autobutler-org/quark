package v0_settings

import (
	"errors"
	"io"
	"log"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// errRemoteAccessStart is what the client reads when the node fails to start.
// The Go error is a diagnostic: it goes to the log, and GET reports it as the
// status's error field.
var errRemoteAccessStart = errors.New("remote access could not start, the Quark's log has the details")

func (r *adminRouter) enableRemoteAccess(c *gin.Context) *serverutil.Response {
	var req RemoteAccessRequest
	if err := c.ShouldBindJSON(&req); err != nil && !errors.Is(err, io.EOF) {
		return serverutil.BadRequest(err)
	}
	provision := r.provisionAuthKey
	if req.AuthKey != "" {
		provision = func() (string, error) { return req.AuthKey, nil }
	}
	if err := r.deps.Remote.Enable(
		serverutil.ServingPort(),
		serverutil.ServingTLS(),
		provision,
	); err != nil {
		log.Printf("[remote] failed to enable: %v", err)
		return serverutil.InternalServerError(errRemoteAccessStart)
	}
	if err := r.deps.Settings.SetRemoteAccess(true); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, true))
}
