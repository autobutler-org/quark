package v0_tags

import "github.com/autobutler-org/quark/pkg/util/serverutil"

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/photos/tags", r.listTags),
		serverutil.ApiRoute("POST", "/photos/tags", r.createTag),
		serverutil.ApiRoute("PATCH", "/photos/tags/:id", r.renameTag),
		serverutil.ApiRoute("DELETE", "/photos/tags/:id", r.deleteTag),
		serverutil.ApiRoute("POST", "/photos/tags/apply", r.applyTags),
		serverutil.ApiRoute("GET", "/photos/tags/photo", r.listPhotoTags),
	}, routeOps)
}

// tagNameRequest is the body of a create or a rename.
type tagNameRequest struct {
	Name string `json:"name"`
}

// tagJSON is one of the caller's tags.
type tagJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	CreatedAt string `json:"createdAt"`
}

// tagCountJSON is one of the caller's tags with how many photos the caller
// can read carry it.
type tagCountJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	Count     int64  `json:"count"`
	CreatedAt string `json:"createdAt"`
}

// photoRefJSON names one photo by its device and its path on that device.
type photoRefJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// applyTagsRequest adds tags by name and removes them by id on a set of
// photos.
type applyTagsRequest struct {
	Photos []photoRefJSON `json:"photos"`
	// Add names the tags to put on every photo; a new name creates the tag.
	Add []string `json:"add"`
	// Remove holds the ids of the caller's tags to take off every photo.
	Remove []int64 `json:"remove"`
}

// applyTagsResponse says what an apply did.
type applyTagsResponse struct {
	// Tagged is how many photos were changed.
	Tagged int `json:"tagged"`
	// Skipped is how many photos were left alone because the caller cannot
	// read them.
	Skipped int `json:"skipped"`
	// Tags are the tags add named, created ones included, so the caller
	// learns their ids.
	Tags []tagJSON `json:"tags"`
}

// photoTagJSON is one tag on a photo, from any account.
type photoTagJSON struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
	// Owner is the username of the account that owns the tag.
	Owner string `json:"owner"`
	// Mine reports whether the caller owns the tag, and so may change it.
	Mine bool `json:"mine"`
}
