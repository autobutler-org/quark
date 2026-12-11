package v0_favorites

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /photos/favorite": {
		Summary:     "Check if a photo is favorited",
		Description: "Returns whether the specified photo is in the caller's own favorites. Needs read access on the photo.",
		Tags:        []string{"favorites"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial"},
			{Name: "relPath", In: "query", Required: true, Description: "Relative path to the photo"},
		},
		Response: favoriteResponse{},
		Errors:   []int{400, 404, 500},
	},
	"POST /photos/favorite": {
		Summary:         "Toggle a photo favorite",
		Description:     "Adds the photo to the caller's own favorites if not already favorited; removes it otherwise. Needs read access on the photo.",
		Tags:            []string{"favorites"},
		Request:         favoriteRequest{},
		RequestRequired: true,
		RequestDesc:     "Photo reference",
		Response:        favoriteResponse{},
		Errors:          []int{400, 404, 500},
	},
	"GET /photos/favorites": {
		Summary:     "List all favorited photos",
		Description: "Returns the photos the caller has favorited and can still read, newest first, leaving out the ones in the caller's private collection. Every account has its own favorites, admins included.",
		Tags:        []string{"favorites"},
		Response:    []favoriteItemJSON{},
		Errors:      []int{500},
	},
}
