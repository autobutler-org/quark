// Package v0_photos serves /api/v0/photos: the photo library listing and its file name search, a photo's
// metadata, the video embedded in a motion photo, likely duplicates and deleting a copy into the one kept,
// which content hashes the account already holds, rotating or copying a photo, and finishing an edit: saving
// it over the photo or as a copy, and reverting a photo to its original. The library index status and pausing or resuming the pass behind it,
// GET /photos/index-status and POST /photos/index/pause and /photos/index/resume, are admin-only.
package v0_photos

import "github.com/autobutler-org/quark/pkg/util/serverutil"

func NewRouter() serverutil.Router {
	return &router{}
}

// NewAdminRouter returns the photo library index routes. Mount it behind
// middleware.RequireAdmin: the status names failed files on every device, and
// a pause holds the pass for everyone.
func NewAdminRouter() serverutil.Router {
	return &adminRouter{}
}
