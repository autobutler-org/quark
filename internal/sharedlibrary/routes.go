package sharedlibrary

import (
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// maxPhotos is the most photos one request moves.
const maxPhotos = 500

// maxRequestBytes bounds a request body: maxPhotos paths, with room for long
// ones.
const maxRequestBytes = 4 << 20

var errOff = errors.New("there is no shared library")

// Deps holds the dependencies of the shared library's routers.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Settings     *settingsutil.Store
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the route that moves photos in and out. Mount it with the
// other Photos routes.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewSettingsRouter returns the route that reads the setting, for any
// signed-in account.
func NewSettingsRouter(deps Deps) serverutil.Router {
	return &settingsRouter{deps: deps}
}

// NewAdminRouter returns the route that changes the setting. Mount it behind
// middleware.RequireAdmin.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /settings/shared-library": {
		Summary:     "Get the shared photo library",
		Description: "Returns the household's shared photo library (#4181): the folder on the internal drive its photos are in, and the group whose members share it. Only enabled, false, comes back when the library is off, when its group is gone, and when the caller is not in the group, so nothing tells those apart. A phone backs up to it by uploading into path. Any signed-in account may ask.",
		Tags:        []string{"settings"},
		Response:    Settings{},
		Errors:      []int{401, 500},
	},
	"PUT /settings/shared-library": {
		Summary:         "Turn the shared photo library on or off",
		Description:     "Turns the household's shared photo library on for one group (#4181), making the folder Shared library in the group's own folder. groupId left out or 0 is the built-in everyone group; an unknown group is a 404. Renaming the group moves the library with it, and deleting it turns the library off. Turned off, the folder and its photos stay and are still shared as a folder. Returns what GET does. Admin-only.",
		Tags:            []string{"settings"},
		Request:         updateSettingsRequest{},
		RequestRequired: true,
		RequestDesc:     "Whether the library is on, and for which group",
		Response:        Settings{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"POST /photos/shared-library": {
		Summary:         "Move photos into or out of the shared library",
		Description:     "Moves 1 to 500 photos and videos into the household's shared library (#4181), or out of it into the caller's own home, under Photos. Either way a photo goes in a folder for the year and month it was taken, or last modified when it does not say, on the internal drive. Nothing is replaced: a name that is taken gets (1), (2) and so on. A Live Photo's video and the other half of a RAW+JPEG pair move along under the same name; asking for both halves reports both. Favorites, albums, captions and edits follow. A photo that stays is in skipped: read_only when the caller cannot change it, already_there when it is where it was asked to go, not_found when it is missing or the caller cannot see it, their own private photos included while the private collection is locked, and failed otherwise. 404 when the library is off or the caller is not in it.",
		Tags:            []string{"photos"},
		Request:         moveRequest{},
		RequestRequired: true,
		RequestDesc:     "The photos and which way they go",
		Response:        MoveResponse{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
}

// Settings is the shared library as the caller has it. Everything but Enabled
// is left out when it is off or the caller is not in it.
type Settings struct {
	Enabled bool `json:"enabled"`
	// Path is the library's folder on the internal drive.
	Path      string `json:"path,omitempty"`
	GroupID   int64  `json:"groupId,omitempty"`
	GroupName string `json:"groupName,omitempty"`
}

// updateSettingsRequest turns the library on or off. Enabled is a pointer, so
// a body that leaves it out is refused rather than read as off.
type updateSettingsRequest struct {
	Enabled *bool `json:"enabled" binding:"required"`
	// GroupID is the group that shares the library, 0 for everyone.
	GroupID int64 `json:"groupId,omitempty"`
}

type moveRequest struct {
	Action string            `json:"action" binding:"required,oneof=add remove" enum:"add,remove"`
	Photos []photos.PhotoRef `json:"photos" binding:"required" minItems:"1" maxItems:"500"`
}

// MoveResponse lists what became of each photo asked for.
type MoveResponse struct {
	Moved   []MovedPhoto   `json:"moved"`
	Skipped []SkippedPhoto `json:"skipped"`
}

type router struct{ deps Deps }

type settingsRouter struct{ deps Deps }

type adminRouter struct{ deps Deps }

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/photos/shared-library", r.movePhotos),
	}, routeOps)
}

func (r *settingsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/settings/shared-library", r.getSettings),
	}, routeOps)
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("PUT", "/settings/shared-library", r.updateSettings),
	}, routeOps)
}

// load reads the caller's access and the shared library they are in.
func (d Deps) load(c *gin.Context) (accessutil.Access, photos.SharedLibrary, *serverutil.Response) {
	if resp := apiutil.RequireDatabase(d.Database); resp != nil {
		return accessutil.Access{}, photos.SharedLibrary{}, resp
	}
	access, resp := apiutil.LoadAccess(c, d.Database, d.Storage)
	if resp != nil {
		return access, photos.SharedLibrary{}, resp
	}
	library, err := photos.LoadSharedLibrary(c.Request.Context(), d.Database.Queries, access)
	if err != nil {
		return access, photos.SharedLibrary{}, serverutil.InternalServerError(err)
	}
	return access, library, nil
}

// settings answers with the shared library as the caller has it.
func (d Deps) settings(c *gin.Context) *serverutil.Response {
	_, library, resp := d.load(c)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(Settings{
		Enabled: library.Path != "", Path: library.Path, GroupID: library.GroupID, GroupName: library.GroupName,
	})
}

func (r *settingsRouter) getSettings(c *gin.Context) *serverutil.Response {
	return r.deps.settings(c)
}

func (r *adminRouter) updateSettings(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxRequestBytes)
	var body updateSettingsRequest
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var groupID int64
	if *body.Enabled {
		group, err := r.findGroup(c, body.GroupID)
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		folder := photos.SharedLibraryPath(group.Name)
		if folder == "" {
			return serverutil.ErrorResponse(admin.ErrInvalidGroupName)
		}
		// The group's own row on its folder lets every member write here.
		if _, err := files.CreateFolder(files.CreateFolderParams{
			Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, EventBus: r.deps.EventBus,
			FolderDir: path.Dir(folder), FolderName: path.Base(folder),
		}); err != nil {
			return serverutil.ErrorResponse(err)
		}
		groupID = group.ID
	}
	if err := r.deps.Settings.SetSharedLibraryGroup(groupID); err != nil {
		return serverutil.InternalServerError(err)
	}
	return r.deps.settings(c)
}

// findGroup is the group with id, or the built-in everyone group for 0.
func (r *adminRouter) findGroup(c *gin.Context, id int64) (db.Group, error) {
	ctx, queries := c.Request.Context(), r.deps.Database.Queries
	if id != 0 {
		group, err := queries.GetGroup(ctx, id)
		if errors.Is(err, sql.ErrNoRows) {
			return db.Group{}, admin.ErrGroupNotFound
		}
		return group, err
	}
	groups, err := queries.ListGroups(ctx)
	if err != nil {
		return db.Group{}, err
	}
	for _, group := range groups {
		if group.Builtin != 0 {
			return group, nil
		}
	}
	return db.Group{}, admin.ErrGroupNotFound
}

func (r *router) movePhotos(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxRequestBytes)
	var body moveRequest
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if len(body.Photos) == 0 || len(body.Photos) > maxPhotos {
		return serverutil.BadRequest(fmt.Errorf("photos must list 1 to %d photos", maxPhotos))
	}
	access, library, resp := r.deps.load(c)
	if resp != nil {
		return resp
	}
	if library.Path == "" {
		return serverutil.NotFound(errOff)
	}
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	dest := library.Path
	if body.Action == ActionRemove {
		username, _ := ctxutil.Get[string](c, "username")
		home := authutil.HomeRelPath(username)
		// Without a name the home would be every account's.
		if username == "" || !access.Check("", home, accessutil.Write).Allowed {
			return serverutil.Forbidden(errors.New("this account has no home to move photos to"))
		}
		dest = path.Join(home, "Photos")
	}
	moved, skipped, err := MovePhotos(MovePhotosParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Registry: r.deps.VFSRegistry, EventBus: r.deps.EventBus,
		Access: access, View: view, Library: library, Action: body.Action, DestDir: dest, Photos: body.Photos,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(MoveResponse{Moved: moved, Skipped: skipped})
}
