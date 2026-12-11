package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) applyPhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req applyPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if len(req.Photos) == 0 || len(req.Photos) > photopresetutil.MaxApplyPhotos {
		return serverutil.BadRequest(photopresetutil.ErrNoPhotos)
	}
	access, view, refused := r.loadEditAccess(c, req.Mode)
	if refused != nil {
		return refused
	}
	for _, photo := range req.Photos {
		if refused := checkEditOf(access, view, photo.Serial, photo.RelPath, req.Mode, ""); refused != nil {
			return refused
		}
	}
	result, err := photopresetutil.StartApply(photopresetutil.StartApplyParams{
		Ctx: c.Request.Context(), Queue: r.deps.JobQueue, UserID: v0.OptionalCallerID(c),
		Job: photopresetutil.ApplyJobParams{
			PresetName: req.PresetName, Photos: req.Photos,
			Adjustments: req.Adjustments, AsCopies: req.Mode == editModeCopy,
		},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(applyPhotoAdjustmentsResponse{JobID: result.JobID})
}
