// Package users serves per-user profile HTTP endpoints.
package users

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
	"io"
	"net/http"
	"strconv"
)

// Deps holds the dependencies required by the users router.
type Deps struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
}

// NewRouter returns the router for /api/v0/users.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// SetAvatarResponse is the body of a successful PUT /users/me/avatar.
type SetAvatarResponse struct {
	// AvatarUpdatedAt is the new picture's version in Unix milliseconds,
	// the value clients append to the avatar URL as ?v=.
	AvatarUpdatedAt int64 `json:"avatarUpdatedAt"`
}

type setLandingAppBody struct {
	LandingApp apiutil.OptionalNullableString `json:"landingApp,omitempty"`
	PinnedApps apiutil.OptionalStringSlice    `json:"pinnedApps,omitempty"`
}

// SetLandingAppResponse is the body of a successful PUT /users/me/landing-app.
type SetLandingAppResponse struct {
	LandingApp *string  `json:"landingApp"`
	PinnedApps []string `json:"pinnedApps"`
}

var routeOps = map[string]serverutil.OperationSpec{
	"DELETE /users/me/avatar": {
		Summary:        "Remove your profile picture",
		Description:    "Removes the caller's profile picture; clients fall back to initials. Removing a picture that is not there succeeds. Publishes account_changed when one was removed.",
		Tags:           []string{"users"},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{401, 500},
	},
	"PUT /users/me/avatar": {
		Summary:     "Set your profile picture",
		Description: "Replaces the caller's profile picture with the image in the multipart field \"file\" (JPEG, PNG, WebP, GIF, BMP or TIFF, at most 10 MiB). The Quark center-crops and resizes it to 256x256 and keeps only the re-encoded file, so EXIF and location data are dropped. Publishes account_changed.",
		Tags:        []string{"users"},
		Params: []serverutil.ParamSpec{
			{Name: "file", In: "formData", Type: "file", Required: true, Description: "The image"},
		},
		Response: SetAvatarResponse{},
		Errors:   []int{400, 401, 413, 500},
	},
	"PUT /users/me/landing-app": {
		Summary:         "Set your opening and pinned drawer apps",
		Description:     "Updates the caller's preferred opening app id and/or ordered pinned drawer app ids. Omitting either field preserves its stored value; null or empty string clears landingApp to automatic, and null or [] clears pinnedApps. Every non-empty app id must be a grantable app id currently granted to the caller. Publishes account_changed.",
		Tags:            []string{"users"},
		Request:         setLandingAppBody{},
		RequestRequired: true,
		RequestDesc:     "Optional landingApp (grantable app id or null/empty for automatic) and/or pinnedApps (ordered grantable app ids or null/[])",
		Response:        SetLandingAppResponse{},
		Errors:          []int{400, 401, 500},
	},
	"GET /users/{id}/avatar": {
		Summary:     "Get a user's profile picture",
		Description: "Serves a user's 256x256 profile picture to any signed-in user, with an ETag derived from its version; a matching If-None-Match gets 304. Clients add the picture's avatarUpdatedAt as the v query parameter, so a changed picture is a new URL; when v is the current avatarUpdatedAt the response is cacheable as immutable, and without it, or with a stale one, it must be revalidated. A user with no picture is a 404.",
		Tags:        []string{"users"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "User id"},
			{Name: "v", In: "query", Type: "integer", Description: "The picture's avatarUpdatedAt; when current, the response is cacheable as immutable"},
		},
		ResponseType: "image/jpeg",
		Errors:       []int{304, 400, 404, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("PUT", "/users/me/avatar", r.setAvatar, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/users/me/avatar", r.deleteAvatar, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/users/me/landing-app", r.setLandingApp),
		serverutil.ApiRoute("GET", "/users/:id/avatar", r.getAvatar, serverutil.WithQueryToken()),
	}, routeOps)
}

// publishAccountChanged tells open clients to refetch the account, and with
// it the picture's version.
func (r *router) publishAccountChanged() {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
}

// filePart returns the stream of the multipart field "file", read straight
// off the request body rather than parsed into memory or a temporary file.
func filePart(c *gin.Context) (io.ReadCloser, error) {
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return nil, fmt.Errorf("expected a multipart upload: %w", err)
	}
	for {
		part, err := reader.NextPart()
		if err == io.EOF {
			return nil, errors.New(`no "file" field in the upload`)
		}
		if err != nil {
			return nil, fmt.Errorf("read upload: %w", err)
		}
		if part.FormName() == "file" {
			return part, nil
		}
		part.Close()
	}
}

func (r *router) getAvatar(c *gin.Context) *serverutil.Response {
	userID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || userID <= 0 {
		return serverutil.BadRequest(errors.New("the user id must be a positive integer"))
	}
	opened, err := avatarutil.Open(avatarutil.OpenParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
	})
	if errors.Is(err, avatarutil.ErrNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer opened.File.Close()

	etag := photos.ETagFromModTime(opened.UpdatedAt)
	c.Header("ETag", etag)
	c.Header("Cache-Control", photos.CacheControl(c.Query("v"), photos.AvatarVersion(opened.UpdatedAt)))
	c.Header("Content-Type", opened.ContentType)
	if c.GetHeader("If-None-Match") == etag {
		c.Status(http.StatusNotModified)
		return nil
	}
	http.ServeContent(c.Writer, c.Request, "", opened.UpdatedAt, opened.File)
	return nil
}

func (r *router) setAvatar(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	part, err := filePart(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	defer part.Close()

	result, err := avatarutil.Save(avatarutil.SaveParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
		Source:  part,
	})
	switch {
	case errors.Is(err, avatarutil.ErrTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, avatarutil.ErrNotImage):
		return serverutil.BadRequest(avatarutil.ErrNotImage)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	r.publishAccountChanged()
	return serverutil.Ok().WithData(SetAvatarResponse{AvatarUpdatedAt: result.UpdatedAt.UnixMilli()})
}

func (r *router) deleteAvatar(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	result, err := avatarutil.Remove(avatarutil.RemoveParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if result.Removed {
		r.publishAccountChanged()
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) setLandingApp(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req setLandingAppBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if !req.LandingApp.Set && !req.PinnedApps.Set {
		return serverutil.BadRequest(errors.New("landingApp or pinnedApps is required"))
	}
	result, err := authutil.SetUserAppPrefs(c.Request.Context(), authutil.SetUserAppPrefsParams{
		Database:      r.deps.Database,
		UserID:        userID,
		SetLandingApp: req.LandingApp.Set,
		LandingApp:    req.LandingApp.Value,
		SetPinnedApps: req.PinnedApps.Set,
		PinnedApps:    req.PinnedApps.Value,
	})
	if errors.Is(err, authutil.ErrUserNotFound) {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publishAccountChanged()
	return serverutil.Ok().WithData(SetLandingAppResponse{
		LandingApp: result.LandingApp,
		PinnedApps: result.PinnedApps,
	})
}
