package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getAlbumExport(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("jobId"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid job id"))
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	got, err := r.deps.JobQueue.Get(c.Request.Context(), jobutil.GetParams{ID: id})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return serverutil.NotFound(errExportNotFound)
	case err != nil:
		return serverutil.InternalServerError(err)
	case got.Job.Kind != albumexportutil.Kind || !access.CanSeeJob(got.Job):
		return serverutil.NotFound(errExportNotFound)
	}
	serial, relPath := got.Job.Source()
	summary, err := albumexportutil.ReadSummary(albumexportutil.ReadSummaryParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(AlbumExportSummaryJSON{
		JobID:        got.Job.ID,
		Status:       string(got.Job.Status),
		DeviceSerial: serial,
		RelPath:      relPath,
		Copied:       summary.Copied,
		Failures:     summary.Failures,
		MoreFailures: summary.MoreFailures,
	})
}
