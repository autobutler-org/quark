package sites

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"path"
	"regexp"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// sitesPrefix is where published folders are served.
const sitesPrefix = "/sites/"

// The sentinels' text is written for the app to show.
var (
	errNoFolder  error = serverutil.NewHttpError(http.StatusBadRequest, "name a folder")
	errNotFolder error = serverutil.NewHttpError(http.StatusBadRequest, "only a folder can be published")
	// errTooBroad reports a folder that holds far more than a website.
	errTooBroad error = serverutil.NewHttpError(http.StatusBadRequest, "a whole device, home or group folder can't be published; publish a folder inside it instead")
)

// Site is where a folder is published.
type Site struct {
	// Path is the site's address on this Quark, as in "/sites/blog/". It is
	// empty when the folder is not published.
	Path string `json:"path"`
}

// Find reports where the folder at the canonical path rel is published.
func Find(ctx context.Context, queries db.Querier, serial, rel string) (Site, error) {
	slug, err := queries.GetPublishedFolderSlug(ctx, db.GetPublishedFolderSlugParams{DeviceSerial: serial, RelPath: rel})
	if errors.Is(err, sql.ErrNoRows) {
		return Site{}, nil
	}
	if err != nil {
		return Site{}, err
	}
	return Site{Path: sitesPrefix + slug + "/"}, nil
}

// Publish serves the folder at the canonical path rel, under a slug made from
// its name. A published folder keeps the slug it has, including after a
// rename, so links to it keep working.
func Publish(ctx context.Context, deps Deps, serial, rel string) (Site, error) {
	if rel == "" || accessutil.IsHomeRoot(serial, rel) || accessutil.IsGroupRoot(serial, rel) ||
		(serial == "" && (rel == authutil.UsersDirName || rel == authutil.GroupsDirName)) {
		return Site{}, errTooBroad
	}
	fsys, err := vfs.FilesFS(deps.VFSRegistry, serial)
	if err != nil {
		return Site{}, publishError(err)
	}
	info, err := fsys.Stat(ctx, rel)
	if err != nil {
		return Site{}, publishError(err)
	}
	if !info.IsDir {
		return Site{}, errNotFolder
	}

	base := slugOf(path.Base(rel))
	for n, slug := 2, base; ; n, slug = n+1, fmt.Sprintf("%s-%d", base, n) {
		if err := deps.Database.Queries.PublishFolder(ctx, db.PublishFolderParams{
			Slug: slug, DeviceSerial: serial, RelPath: rel,
		}); err != nil {
			return Site{}, err
		}
		// Nothing found means another folder has the slug.
		if site, err := Find(ctx, deps.Database.Queries, serial, rel); err != nil || site.Path != "" {
			return site, err
		}
	}
}

// Unpublish takes down the site of the folder at the canonical path rel.
func Unpublish(ctx context.Context, queries db.Querier, serial, rel string) error {
	return queries.UnpublishFolder(ctx, db.UnpublishFolderParams{DeviceSerial: serial, RelPath: rel})
}

func publishError(err error) error {
	if errors.Is(err, vfs.ErrNotFound) {
		return accessutil.ErrShareNotFound
	}
	return err
}

var notSlug = regexp.MustCompile(`[^a-z0-9]+`)

// slugOf spells a folder's name for a URL: "My Blog" is "my-blog". A name with
// nothing usable in it is "site".
func slugOf(name string) string {
	slug := strings.Trim(notSlug.ReplaceAllString(strings.ToLower(name), "-"), "-")
	if slug == "" {
		return "site"
	}
	return slug
}
