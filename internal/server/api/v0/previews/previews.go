// Package v0_previews serves /api/v0/previews, read-only views of office documents the client cannot open itself:
// a word-processing document as a stream of blocks (GET /previews/document) and one image from inside it
// (GET /previews/part), a presentation as .qslide JSON (GET /previews/slides), and the properties a document
// carries (GET /previews/properties). Every route checks read access on the document and writes nothing. No route
// is admin-only.
package v0_previews

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Deps holds the dependencies required by the previews router.
type Deps struct {
	Database    *db.DatabaseSqlc
	IOSemaphore *iosemutil.Semaphore
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}
