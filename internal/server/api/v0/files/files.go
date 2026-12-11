// Package v0_files serves /api/v0/files: listing, searching and stat-ing files, uploads (including resumable upload
// sessions), downloads and archive views, moves, deletes, new folders and setting a file's modification time, spreadsheet conversions between .xlsx
// and .qsheet (the .xlsx export streamed back as a download), and a presentation's .pptx export and import. The
// .pptx routes are GET /files/export/pptx and POST /files/import/pptx. An upload that saves over a .qslide,
// .qsheet or .qdoc snapshots the old content into its version history first.
package v0_files

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// FileNodeJSON is a JSON-serializable representation of a file node. The
// listings build it in fileutil; the alias is what the endpoint annotations
// name it by.
type FileNodeJSON = fileutil.FileNode

// ConvertXlsxJSON reports the .qsheet a workbook was converted into, and what
// it holds. The client opens Path; the counts are what it tells the user it
// brought across.
type ConvertXlsxJSON struct {
	Path  string `json:"path"`
	Tabs  int    `json:"tabs"`
	Rows  int    `json:"rows"`
	Cells int    `json:"cells"`
}

// ImportPptxJSON reports the .qslide a PowerPoint file was imported as. The
// client opens Path and shows the warnings: what the import left out or
// approximated.
type ImportPptxJSON struct {
	Path string `json:"path"`
	// MediaDir is the folder the pictures were stored in, empty when the
	// presentation has none.
	MediaDir string              `json:"mediaDir,omitempty"`
	Slides   int                 `json:"slides"`
	Pictures int                 `json:"pictures"`
	Warnings []ImportWarningJSON `json:"warnings"`
}

// ImportWarningJSON is one thing an import left out or approximated, on the
// slide numbered Slide from 1; 0 is the whole presentation.
type ImportWarningJSON struct {
	Slide   int    `json:"slide"`
	Message string `json:"message"`
}

// Deps holds the dependencies for the /api/v0/files router.
type Deps struct {
	ByTypeCache    *fileutil.ByTypeCache
	Database       *db.DatabaseSqlc
	DownloadTokens *downloadutil.TokenStore
	EventBus       *eventbus.Bus
	FileIndex      *indexutil.FileIndex
	FileVersions   *fileversionutil.Store
	IOSemaphore    *iosemutil.Semaphore
	PhotoUnlocks   *visibilityutil.UnlockStore
	Storage        *storageutil.StorageService
	UploadSessions *uploadutil.SessionStore
	VFSRegistry    vfs.Registry
	ZipSlots       *downloadutil.ZipSlots
}

// SlidesDeps holds the dependencies for the /api/v0/files PowerPoint export
// and import router.
type SlidesDeps struct {
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the router for /api/v0/files.
func NewRouter(deps Deps) serverutil.Router {
	if deps.DownloadTokens == nil {
		deps.DownloadTokens = downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	}
	if deps.UploadSessions == nil {
		deps.UploadSessions = uploadutil.NewSessionStore(uploadutil.NewSessionStoreParams{})
	}
	if deps.ZipSlots == nil {
		deps.ZipSlots = downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{})
	}
	if deps.FileVersions == nil {
		deps.FileVersions = fileversionutil.NewStore(fileversionutil.NewStoreParams{})
	}
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

// NewSlidesRouter returns the routes that export and import a presentation
// as a PowerPoint file.
func NewSlidesRouter(deps SlidesDeps) serverutil.Router {
	return &slidesRouter{deps: deps}
}
