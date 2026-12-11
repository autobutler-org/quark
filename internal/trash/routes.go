package trash

import (
	"errors"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"time"
)

// Deps holds the dependencies for the /api/v0/trash router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for the trash routes.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /trash": {
		Summary:     "List the trash",
		Description: "Lists a device's trashed items, most recently trashed first, with how many days anything stays before the hourly purge deletes it. A non-admin sees what they trashed and what was trashed from a place they can read.",
		Tags:        []string{"trash"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for internal storage"},
		},
		Response: listTrashResponse{},
		Errors:   []int{404, 500},
	},
	"GET /trash/contents": {
		Summary:     "List a folder in the trash",
		Description: "Lists what a trashed folder, or a folder inside one, holds, sorted by name. Each entry's path is relative to the trashed item and can be passed back here, to restore, or to delete. Also returns where the folder would be restored to and when the trashed item expires. A trashed item the caller cannot see is not found.",
		Tags:        []string{"trash"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for internal storage"},
			{Name: "trashName", In: "query", Required: true, Description: "The trashed item"},
			{Name: "path", In: "query", Description: "Path inside the trashed item; empty for the item itself"},
		},
		Response: listTrashContentsResponse{},
		Errors:   []int{400, 404, 500},
	},
	"POST /trash/delete": {
		Summary:         "Delete items from the trash permanently",
		Description:     "Deletes the named trashed items for good. An item with a path deletes only that file or folder from inside a trashed folder. Every item is checked first, so a batch naming an unknown item deletes nothing.",
		Tags:            []string{"trash"},
		Request:         trashItemsRequest{},
		RequestRequired: true,
		RequestDesc:     "Device serial and the items to delete: a trash name, plus a path inside a trashed folder to delete only that",
		Response:        deletedResponse{},
		Errors:          []int{400, 403, 404, 500},
	},
	"POST /trash/empty": {
		Summary:         "Empty the trash",
		Description:     "Permanently deletes everything in a device's trash. A non-admin empties only the items they could delete one at a time: the ones they trashed and the ones trashed from a folder they can write.",
		Tags:            []string{"trash"},
		Request:         emptyTrashRequest{},
		RequestRequired: true,
		RequestDesc:     "Device serial; empty for internal storage",
		Response:        deletedResponse{},
		Errors:          []int{400, 404, 500},
	},
	"GET /trash/photos": {
		Summary:     "List the photos in the trash",
		Description: "Lists the images in a device's trash, for the Photos page's Recently deleted view: each trashed image, and each image inside a trashed folder, most recently trashed first. Each carries the trash name and the path inside the trashed item that restore and delete take, and that a thumbnail request names under .trash/, the trash name, then the path. A non-admin sees the photos of the trashed items listing the trash shows them.",
		Tags:        []string{"trash"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for internal storage"},
		},
		Response: listTrashPhotosResponse{},
		Errors:   []int{404, 500},
	},
	"POST /trash/restore": {
		Summary:         "Restore items from the trash",
		Description:     "Moves trashed items back to where they were deleted from. An item with a path restores only that file or folder from inside a trashed folder, to the folder's original path joined with it, recreating missing parent folders; the trashed folder keeps the rest. Every item is checked first, so a batch naming an unknown item, one whose destination is now occupied, or two whose destinations overlap restores nothing; nothing is ever overwritten.",
		Tags:            []string{"trash"},
		Request:         trashItemsRequest{},
		RequestRequired: true,
		RequestDesc:     "Device serial and the items to restore: a trash name, plus a path inside a trashed folder to restore only that",
		Response:        restoreTrashResponse{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/trash", r.listTrash),
		serverutil.ApiRoute("GET", "/trash/contents", r.listTrashContents),
		serverutil.ApiRoute("GET", "/trash/photos", r.listTrashPhotos),
		serverutil.ApiRoute("POST", "/trash/restore", r.restoreTrash),
		serverutil.ApiRoute("POST", "/trash/delete", r.deleteTrash),
		serverutil.ApiRoute("POST", "/trash/empty", r.emptyTrash),
	}, routeOps)
}

// listTrashResponse is a device's trash and how long anything stays in it.
type listTrashResponse struct {
	RetentionDays int                     `json:"retentionDays"`
	Items         []storageutil.TrashItem `json:"items"`
}

// listTrashPhotosResponse is the images in a device's trash and how long
// anything stays in it.
type listTrashPhotosResponse struct {
	RetentionDays int          `json:"retentionDays"`
	Photos        []TrashPhoto `json:"photos"`
}

// listTrashContentsResponse is what a folder in the trash holds, where it
// would be restored to, and when the trashed item it belongs to expires.
type listTrashContentsResponse struct {
	Items        []storageutil.TrashContentsItem `json:"items"`
	OriginalPath string                          `json:"originalPath"`
	ExpiresAt    time.Time                       `json:"expiresAt"`
}

// trashItemsRequest names trashed items, or things inside trashed folders, on
// one device.
type trashItemsRequest struct {
	Serial string                 `json:"serial"`
	Items  []storageutil.TrashRef `json:"items"`
}

// emptyTrashRequest names the device whose trash to empty.
type emptyTrashRequest struct {
	Serial string `json:"serial"`
}

// restoreTrashResponse lists where the restored items went, relative to the
// device's files directory.
type restoreTrashResponse struct {
	RestoredPaths []string `json:"restoredPaths"`
}

// deletedResponse counts the items a delete or empty removed.
type deletedResponse struct {
	Deleted int `json:"deleted"`
}

// trashDevice addresses the trash of the device serial names, through the
// VFS registry (#2641).
func (r *router) trashDevice(c *gin.Context, serial string) Device {
	return Device{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
	}
}

// bindTrashItems reads a restore or delete body, which must name at least one item.
func bindTrashItems(bind func(any) error) (trashItemsRequest, error) {
	var req trashItemsRequest
	if err := bind(&req); err != nil {
		return req, errors.New("invalid request body")
	}
	if len(req.Items) == 0 {
		return req, errors.New("items must name at least one item")
	}
	return req, nil
}
