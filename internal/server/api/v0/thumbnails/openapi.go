package v0_thumbnails

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /thumbnails/{filePath}": {
		Summary:     "Get thumbnail for an image",
		Description: "Returns a thumbnail for the specified photo, video, 3D model (STL, OBJ, PLY) or music track. A 3D model's thumbnail is only ever one a client uploaded; without one the 404 carries \"clientRender\": true. A track's thumbnail is its cover art, embedded or from its folder as the music library recorded it, and a track with none is a 404. A photo or video's is resized from the thumbnail a client uploaded for it when there is a fresh one, generated from the file otherwise. When the device cannot render a video or HEIC itself, the 404 body carries \"clientRender\": true, telling a client that may write the file to render a thumbnail (JPEG, long edge 400) and PUT it to this path. For a video, its \"reason\" says why the device could not: \"unsupported\" for a codec it has no decoder for, \"unreadable\" for a file that does not parse as a video.",
		Tags:        []string{"thumbnails"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "path", Required: true, Description: "Path to the image file"},
			{Name: "serial", In: "query", Description: "Device serial number (for device-specific files)"},
			{Name: "size", In: "query", Description: "Thumbnail size tier: sm (96px), md (240px), lg (400px), cropped square; or preview, the whole photo uncropped with its long edge at most 2048px, always a JPEG, for a viewer to show before the original. A preview has the file's EXIF orientation applied but not the user's rotation, which a viewer applies to it as it does to the original. A preview is never made from a client's thumbnail, so one the device cannot render is a plain 404. Defaults to lg.", Enum: []string{"sm", "md", "lg", "preview"}},
			{Name: "v", In: "query", Description: "The photo's version from the photo listing: its mtime and rotationQuarters joined by a dot, as in 1700000000.1. When it is current the response is cacheable as immutable; otherwise it must be revalidated by ETag"},
		},
		ResponseType: "image/png",
		Errors:       []int{304, 404, 500},
	},
	"PUT /thumbnails/{filePath}": {
		Summary:     "Upload a client-rendered thumbnail for a file",
		Description: "Stores the thumbnail a client rendered for a photo, video or 3D model (STL, OBJ, PLY), replacing any stored before: a JPEG or PNG with a long edge of 400 and rotation applied, in a part named \"thumbnail\". The sm, md and lg sizes are resized from it, and a photo's thumbnail feeds near-duplicate detection. It lives in the thumbnail cache, so a move, rename or cache clear drops it and a client renders it again on view. Needs write access on the file.",
		Tags:        []string{"thumbnails"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "path", Required: true, Description: "Path to the photo, video or 3D model"},
			{Name: "serial", In: "query", Description: "Device serial number (for device-specific files)"},
			{Name: "thumbnail", In: "formData", Type: "file", Required: true, Description: "Thumbnail JPEG or PNG, long edge 400"},
		},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{400, 403, 404, 500},
	},
}
