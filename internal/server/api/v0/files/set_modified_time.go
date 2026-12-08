package v0_files

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// setModifiedTime godoc
// @Summary Set a file's modification time
// @Description Sets one file's modification time, so a client that uploads a file can keep its real date: phone backup sets a photo's capture date (#4170). Needs write access on the file. A folder, a trashed item, or a time before 1970 or more than a day ahead is 400, and a device that cannot keep a modification time is 501.
// @Tags files
// @Accept json
// @Produce json
// @Param body body setModifiedTimeRequest true "The file and its new modification time"
// @Success 200 {object} ModifiedTimeJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 501 {object} serverutil.Response "Not Implemented"
// @Security BearerAuth
// @Router /files/modified-time [put]
func setModifiedTime(c *gin.Context) *serverutil.Response {
	var req setModifiedTimeRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	deps, access, resp := loadCaller(c)
	if resp != nil {
		return resp
	}
	if resp := gate(access, req.Serial, req.FilePath, accessutil.Write); resp != nil {
		return resp
	}

	result, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
		Ctx:        c.Request.Context(),
		Registry:   deps.VFSRegistry(),
		EventBus:   deps.EventBus(),
		Serial:     req.Serial,
		FilePath:   req.FilePath,
		ModifiedAt: req.ModifiedAt,
	})
	if errors.Is(err, fileutil.ErrModifiedTimeUnsupported) {
		return serverutil.NewResponse().WithStatusCode(http.StatusNotImplemented).WithError(err)
	}
	if err != nil {
		return fileError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(ModifiedTimeJSON{
		Name:       result.Info.Name,
		ModifiedAt: result.Info.ModTime,
	})
}

var setModifiedTimeRoute = serverutil.ApiRoute(
	"PUT", "/files/modified-time", setModifiedTime,
)
