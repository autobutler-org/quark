package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) getRemoteAccessPaths(c *gin.Context) *serverutil.Response {
	report, err := r.deps.Remote.PathReport(remoteutil.PathReportParams{
		RefreshNetwork: c.Query("refresh") == "true",
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(report)
}
