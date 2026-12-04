// Package v0_photos serves /api/v0/photos: the photo library listing and its file name search, a photo's
// metadata, the video embedded in a motion photo, likely duplicates, which content hashes the account already
// holds, rotating or copying a photo, finishing an edit: saving it over the photo or as a copy, and reverting a
// photo to its original, exporting the companion clip of a paired photo, exporting photos as new files of a
// chosen size, format, quality and metadata, or as a download, and the backup record under
// /photos/backup-devices: which devices the account copies photos from and what each has on the Quark. The
// library index status and pausing or resuming the pass behind it, GET /photos/index-status and POST
// /photos/index/pause and /photos/index/resume, are admin-only.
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
