package v0_users

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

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
