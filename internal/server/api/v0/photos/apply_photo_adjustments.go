package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// applyPhotoAdjustments godoc
// @Summary Apply one set of adjustments, a preset's, to many photos as one job
// @Description Queues one job that renders the light and color adjustments onto each photo, as POST /photos/edit/adjust does for one (#4205). With mode=replace each edit is saved over its photo, whose original is kept for revert; a photo in a format the Quark cannot save over (anything but JPEG or PNG) gets a copy instead. With mode=copy every edit is a new photo beside its own. Each photo is checked as POST /photos/edit/adjust checks it before anything is queued, and again when the job reaches it. Its progress and outcome are on GET /jobs. 1 to 5000 photos.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body applyPhotoAdjustmentsRequest true "The photos, how to save, and the adjustments"
// @Success 202 {object} applyPhotoAdjustmentsResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: a photo the caller may not change"
// @Failure 404 {object} serverutil.Response "Not Found: a photo the caller cannot see"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/edit/adjust/batch [post]
func applyPhotoAdjustments(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req applyPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if len(req.Photos) == 0 || len(req.Photos) > photopresetutil.MaxApplyPhotos {
		return serverutil.BadRequest(photopresetutil.ErrNoPhotos)
	}
	access, view, refused := loadEditAccess(c, deps, req.Mode)
	if refused != nil {
		return refused
	}
	for _, photo := range req.Photos {
		if refused := checkEditOf(access, view, photo.Serial, photo.RelPath, req.Mode, ""); refused != nil {
			return refused
		}
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	result, err := photopresetutil.StartApply(photopresetutil.StartApplyParams{
		Ctx: c.Request.Context(), Queue: deps.JobQueue(), UserID: principal.UserID,
		Job: photopresetutil.ApplyJobParams{
			PresetName: req.PresetName, Photos: req.Photos,
			Adjustments: req.Adjustments, AsCopies: req.Mode == editModeCopy,
		},
	})
	if err != nil {
		return presetError(err)
	}
	return serverutil.Accepted().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(applyPhotoAdjustmentsResponse{JobID: result.JobID})
}

var applyPhotoAdjustmentsRoute = serverutil.ApiRoute("POST", "/photos/edit/adjust/batch", applyPhotoAdjustments)
