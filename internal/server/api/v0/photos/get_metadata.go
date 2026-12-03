package v0_photos

import (
	"errors"
	"fmt"
	"path/filepath"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// PhotoMetadataJSON is the full metadata response for a single photo.
type PhotoMetadataJSON struct {
	FileName           string                 `json:"fileName"`
	FileSize           int64                  `json:"fileSize"`
	MTime              int64                  `json:"mtime"`
	Width              int                    `json:"width"`
	Height             int                    `json:"height"`
	RotationQuarters   int64                  `json:"rotationQuarters"`
	IsFavorite         bool                   `json:"isFavorite"`
	Exif               *photoutil.ExifSummary `json:"exif,omitempty"`
	Albums             []photoutil.AlbumRef   `json:"albums"`
	LivePhotoVideoPath string                 `json:"livePhotoVideoPath,omitempty"`
	// OriginalPath is set once an edit has been saved over the photo: the
	// path, on the same device, of the file it held before. It downloads
	// through GET /files/download, and POST /photos/edit/revert puts it back.
	OriginalPath string `json:"originalPath,omitempty"`
	// MotionVideo is the video embedded in the photo's own file, played from
	// GET /photos/motion-video. Absent for a photo with none.
	MotionVideo *photoutil.MotionVideoInfo `json:"motionVideo,omitempty"`
	// HDR is true for a photo carrying a gain map (Ultra HDR, Apple's HDR
	// gain map, ISO 21496-1), which an HDR screen shows brighter highlights
	// with. The original from GET /files/download keeps it.
	HDR bool `json:"hdr,omitempty"`
	// Archived and Private are the caller's own marks on the photo (#3499).
	// Another account's marks are never reported.
	Archived bool `json:"archived"`
	Private  bool `json:"private"`
	// Projection marks a panorama or a 360 photo, read from its Photo Sphere
	// XMP tags or, without them, its shape. Absent for a flat photo.
	Projection *photoutil.ProjectionInfo `json:"projection,omitempty"`
}

// getMetadata godoc
// @Summary Get metadata for a single photo
// @Description Returns EXIF, file info, the caller's own favorite state, archive and private marks and album membership, and, for a photo an edit was saved over, where its original is kept. A motion photo, whose file holds a short video beside the still, carries motionVideo; its reason says why a video that cannot be played cannot. A photo carrying an HDR gain map has hdr set. A panorama or a 360 photo carries projection, read from its Photo Sphere XMP tags or, without them, a shape wider than 2.5:1.
// @Tags photos
// @Produce json
// @Param serial query string false "Device serial"
// @Param relPath query string true "Relative path to the photo file"
// @Success 200 {object} PhotoMetadataJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found, or the caller's own private photo while their private collection is locked"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/metadata [get]
func getMetadata(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	serial := c.Query("serial")

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !access.Check(serial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(errNoAccess)
	}
	view, resp := servableView(c, deps, serial, relPath)
	if resp != nil {
		return resp
	}

	result, err := photoutil.Metadata(photoutil.MetadataParams{
		Ctx:      c.Request.Context(),
		Queries:  deps.Database().Queries,
		UserID:   access.Principal().UserID,
		Registry: deps.VFSRegistry(),
		Serial:   serial,
		RelPath:  relPath,
	})
	if err != nil {
		switch {
		case errors.Is(err, storageutil.ErrPathNotFound):
			return serverutil.NotFound(fmt.Errorf("photo not found: %s", relPath))
		case errors.Is(err, photoutil.ErrInvalidRelPath):
			return serverutil.BadRequest(fmt.Errorf("invalid relPath"))
		default:
			return serverutil.InternalServerError(err)
		}
	}
	for _, softErr := range result.SoftErrors {
		_ = c.Error(softErr)
	}

	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(PhotoMetadataJSON{
		FileName:           filepath.Base(relPath),
		FileSize:           result.FileSize,
		MTime:              result.MTime,
		Width:              result.Width,
		Height:             result.Height,
		RotationQuarters:   result.RotationQuarters,
		IsFavorite:         result.IsFavorite,
		Archived:           view.Archived(serial, relPath),
		Private:            view.Private(serial, relPath),
		Exif:               result.Exif,
		Albums:             result.Albums,
		LivePhotoVideoPath: result.LivePhotoVideoPath,
		OriginalPath:       result.OriginalPath,
		MotionVideo:        result.MotionVideo,
		HDR:                result.HDR,
		Projection:         result.Projection,
	})
}

var getMetadataRoute = serverutil.ApiRoute(
	"GET", "/photos/metadata", getMetadata,
)
