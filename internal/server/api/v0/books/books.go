// Package v0_books serves GET /api/v0/books, which lists the PDF and EPUB files on every managed drive.
package v0_books

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies required by the /api/v0/books router.
type Deps struct {
	Database    *db.DatabaseSqlc
	FileIndex   *indexutil.FileIndex
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
