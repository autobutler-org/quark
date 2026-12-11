package v0_tags

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /photos/tags": {
		Summary:     "List the caller's photo tags",
		Description: "Returns the caller's own tags, ordered by name ignoring case, each with how many photos carry it. A count leaves out photos the caller cannot read and photos in the caller's archive or private collection. Another account's tags never appear, for an admin too.",
		Tags:        []string{"photo-tags"},
		Response:    []tagCountJSON{},
		Errors:      []int{401, 500},
	},
	"POST /photos/tags": {
		Summary:         "Create a photo tag",
		Description:     "Creates one of the caller's tags. The name is trimmed and must be 1 to 64 characters with no control characters. A name the caller already has, ignoring case, is a 409, as is a caller already at 1,000 tags. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"photo-tags"},
		Request:         tagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "Tag name",
		ResponseStatus:  201,
		Response:        tagJSON{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"POST /photos/tags/apply": {
		Summary:         "Add and remove photo tags on photos",
		Description:     "Adds the caller's tags named in add and removes the caller's tags whose ids are in remove, on every photo in photos (at most 1,000), in one transaction: either every change lands or none does. A name in add the caller does not have yet becomes a new tag. Removals apply before additions. A photo the caller cannot read, or one in their locked private collection, is skipped and counted. An id in remove that is not the caller's is a 404 and changes nothing. The photo files are never modified. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"photo-tags"},
		Request:         applyTagsRequest{},
		RequestRequired: true,
		RequestDesc:     "Photos and the tags to add and remove",
		Response:        applyTagsResponse{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"GET /photos/tags/photo": {
		Summary:     "List every account's tags on one photo",
		Description: "Returns every account's tags on a photo the caller can read, ordered by name ignoring case, each with its owner's username and whether the caller owns it. Only the owner may rename, remove or apply a tag; the others are read-only here. A photo the caller cannot read, or one in their locked private collection, is a 404, the same as one that does not exist.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for the internal drive"},
			{Name: "relPath", In: "query", Required: true, Description: "Photo path on the device"},
		},
		Response: []photoTagJSON{},
		Errors:   []int{400, 401, 404, 500},
	},
	"DELETE /photos/tags/{id}": {
		Summary:     "Delete a photo tag",
		Description: "Deletes one of the caller's tags and takes it off every photo; the photos themselves are untouched. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"PATCH /photos/tags/{id}": {
		Summary:     "Rename a photo tag",
		Description: "Renames one of the caller's tags in place; the photos carrying it keep it. Changing only the case of the name is allowed. Renaming onto another of the caller's tags is a 409, never a merge. Another account's id, or one that names nothing, is a 404, for an admin too. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		Request:         tagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "New name",
		Response:        tagJSON{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
}
