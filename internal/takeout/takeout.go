// Package takeout serves /api/v0/photos/takeout-imports and imports a Google
// Photos export made with Google Takeout (#4446): one or more takeout-*.zip files, read in place, whose photos and
// videos arrive in the Quark with their capture dates and in their albums.
//
// Takeout keeps what a person set in Google Photos in a JSON sidecar beside
// each photo, named in several inconsistent ways (sidecar.go matches them).
// The sidecar's photoTakenTime becomes the file's modification time and, for
// a photo, its pinned capture date, which wins over the EXIF date without the
// file being rewritten. A photo with no sidecar keeps the date its EXIF
// carries. Sidecars and album metadata files are read and never copied.
//
// Every folder of the export other than the "Photos from <year>" folders, the
// archive and the trash is an album, and becomes a top-level album of the
// same name, or adds to the account's album of that name. A photo is stored
// once however many albums list it, and one the Quark already holds, by its
// content hash, is not stored again but is added to its albums where it is.
// So a second run of the same import stores nothing.
//
// Archives are streamed: a zip's directory is read through the
// [vfs.File]'s ReaderAt and each entry is decompressed straight into a hash
// and then into its destination, never held whole.
//
// The import runs as a [jobutil] job of [Kind] with the access of the account
// that queued it, and ends by writing [SummaryName] into its folder: what was
// imported, the albums made, and every item skipped and why.
package takeout

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"path"
	"regexp"
	"sort"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Kind is the jobutil kind an import runs under. One import runs at a time.
const Kind = "takeout-import"

// FolderName is the folder, beside the export's zips, that the photos are
// imported into.
const FolderName = "Google Photos"

// SummaryName is the summary the import writes into [FolderName] when it
// ends.
const SummaryName = "Import summary.txt"

// The reasons an item is skipped, as the summary words them.
const (
	// ReasonAlreadyHere is a photo the Quark already holds. It is added to
	// its albums where it is.
	ReasonAlreadyHere = "already on your Quark"
	// ReasonInTrash is a photo that was in the Google Photos trash.
	ReasonInTrash = "in the Google Photos trash"
	// ReasonUnreadable is an entry the zip will not give up, such as one
	// compressed in a way Go cannot read, or a damaged one.
	ReasonUnreadable = "could not be read from the export"
	// ReasonNotSaved is a photo that could not be written, such as on a full
	// drive.
	ReasonNotSaved = "could not be saved"
	// ReasonSmartAlbum is an album whose name an existing smart album or
	// collection holds, which photos cannot be added to by hand.
	ReasonSmartAlbum = "has the name of a smart album, so its photos were not added to it"
)

// MaxListedSkips caps the skipped items the summary names one by one; the
// counts cover every one.
const MaxListedSkips = 1000

// The failures a caller of [StartImport] can fix.
var (
	// ErrNotZip reports a file that is not a zip archive.
	ErrNotZip error = serverutil.NewHttpError(http.StatusBadRequest, "a Google Takeout export is a .zip file")
	// ErrArchiveNotFound reports an archive that is not there, or that the
	// account cannot read.
	ErrArchiveNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the export file was not found")
	// ErrDestinationForbidden reports a folder the account cannot add files
	// to.
	ErrDestinationForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you can't add files to that folder")
)

// JobParams is what an import job stores. Serial and RelPath are the folder
// the photos go to, under the names [jobutil.Job.Source] reads, so the job is
// shown to whoever queued it while they can read that folder.
type JobParams struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	// Archives are the zips of one export, on the same drive.
	Archives []string `json:"archives"`
}

// StartImportParams asks for an import.
type StartImportParams struct {
	// Ctx bounds the checks made before the job is queued.
	Ctx      context.Context
	Registry vfs.Registry
	// Queue runs the import. Its Handler for [Kind] comes from [NewHandler].
	Queue *jobutil.Queue
	// Access is the account importing. It reads the archives and writes the
	// folder beside them.
	Access accessutil.Access
	// Serial is the drive the archive is on, empty for the internal one.
	Serial string
	// ArchivePath is one zip of the export. The others of the same export,
	// named takeout-<stamp>-002.zip and so on, are found beside it.
	ArchivePath string
}

// StartImportResult is the import that was queued.
type StartImportResult struct {
	JobID int64
	// Serial and RelPath are the folder the photos go to.
	Serial  string
	RelPath string
	// Archives are the zips the import reads.
	Archives []string
}

// splitExport matches the name Takeout gives each zip of an export, the part
// number after the last dash.
var splitExport = regexp.MustCompile(`(?i)^(takeout-.+)-\d+\.zip$`)

// StartImport checks the account can read the archive and add files beside
// it, finds the other zips of the same export, and queues the job that
// imports them into [FolderName] beside them.
func StartImport(params StartImportParams) (StartImportResult, error) {
	ctx := params.Ctx
	archive := accessutil.Canonical(params.ArchivePath)
	if !storageutil.IsZipArchive(archive) {
		return StartImportResult{}, ErrNotZip
	}
	if !params.Access.Check(params.Serial, archive, accessutil.Read).Readable {
		return StartImportResult{}, ErrArchiveNotFound
	}
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return StartImportResult{}, ErrArchiveNotFound
	}
	if info, err := fsys.Stat(ctx, archive); err != nil || info.IsDir {
		if err == nil || errors.Is(err, vfs.ErrNotFound) {
			return StartImportResult{}, ErrArchiveNotFound
		}
		return StartImportResult{}, fmt.Errorf("stat %s: %w", archive, err)
	}
	dir := path.Dir(archive)
	if dir == "." {
		dir = ""
	}
	dest := path.Join(dir, FolderName)
	if !params.Access.Check(params.Serial, dest, accessutil.Write).Allowed {
		return StartImportResult{}, ErrDestinationForbidden
	}

	archives := []string{archive}
	if m := splitExport.FindStringSubmatch(path.Base(archive)); m != nil {
		siblings, err := fsys.List(ctx, dir, nil)
		if err != nil {
			return StartImportResult{}, fmt.Errorf("list %s: %w", dir, err)
		}
		archives = archives[:0]
		for _, s := range siblings {
			sm := splitExport.FindStringSubmatch(s.Name)
			p := path.Join(dir, s.Name)
			if s.IsDir || sm == nil || !strings.EqualFold(sm[1], m[1]) ||
				!params.Access.Check(params.Serial, p, accessutil.Read).Readable {
				continue
			}
			archives = append(archives, p)
		}
		sort.Strings(archives)
	}

	job := JobParams{Serial: params.Serial, RelPath: dest, Archives: archives}
	queued, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   Kind,
		Name:   "Import Google Photos from " + path.Base(archive),
		Params: job,
		UserID: params.Access.Principal().UserID,
	})
	if err != nil {
		return StartImportResult{}, fmt.Errorf("queue the import: %w", err)
	}
	return StartImportResult{JobID: queued.Job.ID, Serial: params.Serial, RelPath: dest, Archives: archives}, nil
}

// ImportParams is an import to run.
type ImportParams struct {
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Access is the account the import runs as: its albums, and the photos
	// it can read when looking for ones the Quark already holds.
	Access accessutil.Access
	Job    JobParams
	// EventBus is told of every file written. Nil publishes nothing.
	EventBus *eventbus.Bus
	// IOSemaphore throttles the writes to yield to interactive requests. Nil
	// does not throttle.
	IOSemaphore *iosemutil.Semaphore
	// Report receives the fraction done. Nil reports nothing.
	Report func(float64)
}

// Skip is one item the import did not store.
type Skip struct {
	// Name is the item's name in the export.
	Name string `json:"name"`
	// Folder is the export folder it was in.
	Folder string `json:"folder"`
	// Reason says why, one of the Reason constants.
	Reason string `json:"reason"`
}

// ImportResult is what an import did.
type ImportResult struct {
	// Imported counts the photos and videos stored.
	Imported int
	// AlbumsCreated counts the albums made. An album the account already had
	// by that name is added to and not counted.
	AlbumsCreated int
	// Skipped is every item not stored, in export order.
	Skipped []Skip
}

// Import reads the job's archives and stores what they hold, as the package
// doc says, then writes the summary. An item that cannot be read or written is
// skipped and named in the summary; a canceled ctx, an archive that will not
// open, or a folder that cannot be written stops it.
func Import(params ImportParams) (ImportResult, error) {
	run, err := newImportRun(params)
	if err != nil {
		return ImportResult{}, err
	}
	defer run.close()
	if err := run.scan(); err != nil {
		return ImportResult{}, err
	}
	if err := run.hash(); err != nil {
		return ImportResult{}, err
	}
	if err := run.store(); err != nil {
		return run.result, err
	}
	if err := run.writeSummary(); err != nil {
		return run.result, err
	}
	return run.result, nil
}

// NewHandlerParams configures [NewHandler].
type NewHandlerParams struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
}

// NewHandler returns the jobutil Handler for [Kind]. It runs the import as the
// account that queued it, with its access as it stands now, and fails at once
// if that account can no longer write to the import folder.
func NewHandler(params NewHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode import params: %w", err)
			}
			creator, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
				Ctx: ctx, Database: params.Database, Storage: params.Storage, UserID: jobutil.UserID(ctx),
			})
			if err != nil {
				return err
			}
			if !creator.Access.Check(job.Serial, job.RelPath, accessutil.Write).Allowed {
				return ErrDestinationForbidden
			}
			_, err = Import(ImportParams{
				Ctx:         ctx,
				Queries:     params.Database.Queries,
				Registry:    params.Registry,
				Access:      creator.Access,
				Job:         job,
				EventBus:    params.EventBus,
				IOSemaphore: params.IOSemaphore,
				Report:      report,
			})
			return err
		},
		Validate: func(raw json.RawMessage) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode import params: %w", err)
			}
			return nil
		},
	}
}
