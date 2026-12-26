package camera

import (
	"errors"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the camera card routes.
type Deps struct {
	Database      *db.DatabaseSqlc
	JobQueue      *jobutil.Queue
	Storage       *storageutil.StorageService
	VFSRegistry   vfs.Registry
	MultiInstance bool
	// SharedHost is a Quark that manages no drives of the machine it runs on
	// (#5458), so it has no camera card to read.
	SharedHost bool
}

// ErrMultiInstanceCameraCard is returned when camera card inspection or import
// is requested in multi-instance mode (#2969).
var ErrMultiInstanceCameraCard = errors.New("camera card import is unavailable in multi-instance mode")

// ErrSharedHostCameraCard is returned for the same requests on a shared host
// (#5458).
var ErrSharedHostCameraCard = errors.New("this Quark shares its machine with other services and does not read camera cards")

// unavailable is why no camera card can be read here, or nil.
func (d Deps) unavailable() error {
	switch {
	case d.MultiInstance:
		return ErrMultiInstanceCameraCard
	case d.SharedHost:
		return ErrSharedHostCameraCard
	default:
		return nil
	}
}

// NewAdminRouter returns the camera card routes. Mount it behind
// middleware.RequireAdmin: an import reads a drive plugged into the Quark.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// router serves the camera card routes.
type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /storage/devices/camera-card": {
		Summary:     "Read what a camera card offers to import",
		Description: "Scans the DCIM folder at the top of an attached USB drive (#4186) and counts its photos and videos, by the MIME type of their names; hidden files are skipped and nothing is read but the folder listings. imported is true when the newest import from the card completed and the card has not changed since. activeJobId is the camera-import job pending or running from it, 0 for none. destinationSerial and destinationPath are the folder the newest import from any card went to, or \"Camera imports\" on built-in storage when there has been none. 404 when the drive is not attached or has no DCIM folder.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "deviceSerial", In: "query", Required: true, Description: "The card's USB serial"},
		},
		Response: Offer{},
		Errors:   []int{400, 404, 409, 500},
	},
	"POST /storage/devices/camera-card/import": {
		Summary:         "Import the photos and videos on a camera card",
		Description:     "Queues a camera-import job (#4186) that copies every photo and video under the card's DCIM folder into destinationPath on the drive destinationSerial (\"\" is built-in storage; empty destinationPath is \"Camera imports\"), into <YYYY>/<YYYY-MM-DD>/ folders by the EXIF capture date in the Quark's time zone, or the file's modification time when it has none. Files that share a name in one card folder, such as a RAW+JPEG pair or a Live Photo and its video, go into one day folder under one name. A file the Quark already holds by SHA-256, one the caller can read, is skipped, as is a second copy on the card. A name already taken gets the numbered name an upload gets, IMG_0001_(1).JPG, one number for every file of a pair. The card is read and never written. Each file lands under its name only once whole, dated by its capture date, and file events are published for it and every folder made. When the job ends it writes \"Import summary.txt\" into destinationPath: the files imported, skipped as already on the Quark, and every file that could not be imported and why. With eject true the card is unmounted once the import completes. 400 for a card with no photos or videos or a destination on the card itself, 403 for a folder the caller cannot write, 404 for a card or destination drive that is not attached or a card with no DCIM folder, 409 while an import from the card is pending or running.",
		Tags:            []string{"storage"},
		Request:         startImportRequest{},
		RequestRequired: true,
		RequestDesc:     "The card, the destination, and whether to eject the card afterwards",
		ResponseStatus:  202,
		Response:        startImportResponse{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
}

// Routes lists the routes the router serves.
func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/storage/devices/camera-card", r.getOffer),
		serverutil.ApiRoute("POST", "/storage/devices/camera-card/import", r.startImport),
	}, routeOps)
}

// startImportRequest names a card and where its photos go.
type startImportRequest struct {
	// DeviceSerial is the card's USB serial.
	DeviceSerial string `json:"deviceSerial" binding:"required"`
	// DestinationSerial is the drive to import to; "" is built-in storage.
	DestinationSerial string `json:"destinationSerial"`
	// DestinationPath is the folder on it; empty is "Camera imports".
	DestinationPath string `json:"destinationPath"`
	// Eject unmounts the card once the import completes.
	Eject bool `json:"eject"`
}

// startImportResponse is a queued import.
type startImportResponse struct {
	// JobID is the camera-import job, to follow under /jobs.
	JobID int64 `json:"jobId"`
}

// getOffer scans a card and says what to offer for it.
func (r *router) getOffer(c *gin.Context) *serverutil.Response {
	if err := r.deps.unavailable(); err != nil {
		return serverutil.Conflict(err)
	}
	serial := c.Query("deviceSerial")
	if serial == "" {
		return serverutil.BadRequest(errors.New("deviceSerial is required"))
	}
	offer, err := GetOffer(GetOfferParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Queue:    r.deps.JobQueue,
		Serial:   serial,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(offer)
}

// startImport queues the import of a card.
func (r *router) startImport(c *gin.Context) *serverutil.Response {
	if err := r.deps.unavailable(); err != nil {
		return serverutil.Conflict(err)
	}
	var req startImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid import request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	job, err := StartImport(StartImportParams{
		Ctx:               c.Request.Context(),
		Registry:          r.deps.VFSRegistry,
		Queue:             r.deps.JobQueue,
		Access:            access,
		CardSerial:        req.DeviceSerial,
		DestinationSerial: req.DestinationSerial,
		DestinationPath:   req.DestinationPath,
		Eject:             req.Eject,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(startImportResponse{JobID: job.ID})
}
