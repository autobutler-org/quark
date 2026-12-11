package albums

import (
	"context"
	"database/sql"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"math"
	"net/http"
	"path"
	"sort"
	"strings"
	"time"
)

// Kind is the jobutil kind an export runs under. One export runs at a time.
const Kind = "photo-export"

// ManifestName is the manifest's file name, at the top of the export folder.
const ManifestName = "manifest.csv"

// NotInAlbumFolder holds, in a library export, the photos in no album.
const NotInAlbumFolder = "Not in an album"

// The reasons a manifest row gives for a file it could not copy.
const (
	// ReasonMissing is an original that is no longer there.
	ReasonMissing = "missing"
	// ReasonNotCopied is any other failure to copy, such as a full drive.
	ReasonNotCopied = "not copied"
)

// The failures a caller of [StartExport] can fix.
var (
	// ErrNothingToExport reports a request naming no album and not the
	// library.
	ErrNothingToExport error = serverutil.NewHttpError(http.StatusBadRequest, "choose at least one album, or the whole library")
	// ErrAlbumNotFound reports an album that does not exist or is another
	// account's.
	ErrAlbumNotFound error = serverutil.NewHttpError(http.StatusNotFound, "album not found")
	// ErrFolderNotFound reports a destination that is not a folder.
	ErrFolderNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the folder to export into does not exist")
	// ErrDestinationForbidden reports a destination the account cannot add
	// files to.
	ErrDestinationForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you can't add files to that folder")
)

// PartialError is an export that copied some files but not all of them. The
// manifest names each one it could not copy.
type PartialError struct {
	Failed int
	Total  int
}

func (e *PartialError) Error() string {
	return fmt.Sprintf("%d of %d photos could not be exported", e.Failed, e.Total)
}

// JobParams is what an export job stores. Serial and RelPath are the export
// folder, under the names [jobutil.Job.Source] reads, so the job is shown to
// whoever queued it while they can read that folder.
type JobParams struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	// AlbumIDs are the albums to export, each with its sub-albums. Ignored
	// when Library is set.
	AlbumIDs []int64 `json:"albumIds"`
	// Library exports every album and every photo in none.
	Library bool `json:"library"`
}

// StartExportParams asks for an export.
type StartExportParams struct {
	// Ctx bounds the checks made before the job is queued.
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Queue runs the export. Its Handler for [Kind] comes from [NewHandler].
	Queue *jobutil.Queue
	// Access is the account exporting. The albums are its own, and it needs
	// write access to Folder.
	Access   accessutil.Access
	AlbumIDs []int64
	Library  bool
	// Serial and Folder are the folder the export folder is made in.
	Serial string
	Folder string
}

// StartExportResult is the export that was queued.
type StartExportResult struct {
	JobID int64
	// Serial and RelPath are the new export folder.
	Serial  string
	RelPath string
}

// StartExport checks the albums are the account's and the folder is one it
// can write to, makes a new export folder inside it, named after the album
// or after the library and never one that is already there, and queues the
// job that fills it.
func StartExport(params StartExportParams) (StartExportResult, error) {
	ctx := params.Ctx
	if !params.Library && len(params.AlbumIDs) == 0 {
		return StartExportResult{}, ErrNothingToExport
	}
	userID := params.Access.Principal().UserID
	name := "Photo library export"
	if !params.Library {
		name = "Photo albums export"
		for _, id := range params.AlbumIDs {
			album, err := params.Queries.GetAlbum(ctx, db.GetAlbumParams{ID: id, UserID: userID})
			if errors.Is(err, sql.ErrNoRows) {
				return StartExportResult{}, ErrAlbumNotFound
			}
			if err != nil {
				return StartExportResult{}, fmt.Errorf("read album %d: %w", id, err)
			}
			if len(params.AlbumIDs) == 1 {
				name = folderName(album.Name)
			}
		}
	}

	folder := accessutil.Canonical(params.Folder)
	if !params.Access.Check(params.Serial, folder, accessutil.Write).Allowed {
		return StartExportResult{}, ErrDestinationForbidden
	}
	fsys, err := files.FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return StartExportResult{}, ErrFolderNotFound
	}
	if info, err := fsys.Stat(ctx, folder); err != nil || !info.IsDir {
		if err == nil || errors.Is(err, vfs.ErrNotFound) {
			return StartExportResult{}, ErrFolderNotFound
		}
		return StartExportResult{}, fmt.Errorf("stat %s: %w", folder, err)
	}
	relPath, err := freeFolder(ctx, fsys, folder, name)
	if err != nil {
		return StartExportResult{}, err
	}
	if err := prepareFolder(ctx, fsys, relPath); err != nil {
		return StartExportResult{}, err
	}

	job := JobParams{Serial: params.Serial, RelPath: relPath, AlbumIDs: params.AlbumIDs, Library: params.Library}
	if params.Library {
		job.AlbumIDs = nil
	}
	queued, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   Kind,
		Name:   "Export photos to " + path.Base(relPath),
		Params: job,
		UserID: userID,
	})
	if err != nil {
		return StartExportResult{}, fmt.Errorf("queue the export: %w", err)
	}
	return StartExportResult{JobID: queued.Job.ID, Serial: params.Serial, RelPath: relPath}, nil
}

// ExportParams is an export to run.
type ExportParams struct {
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Access is the account the export runs as: its albums, and only the
	// photos it can read.
	Access accessutil.Access
	Job    JobParams
	// Storage names the drives in the manifest. Nil names them by serial.
	Storage *storageutil.StorageService
	// EventBus is told of every file copied. Nil publishes nothing.
	EventBus *eventbus.Bus
	// IOSemaphore throttles the copies to yield to interactive requests. Nil
	// does not throttle.
	IOSemaphore *iosemutil.Semaphore
	// Report receives the fraction of files done. Nil reports nothing.
	Report func(float64)
}

// Failure is a photo an export could not copy.
type Failure struct {
	// Name is the original's file name.
	Name string `json:"name"`
	// Path is where the copy would have gone, inside the export folder.
	Path string `json:"path"`
	// Reason is [ReasonMissing] or [ReasonNotCopied].
	Reason string `json:"reason"`
}

// ExportResult is what an export did.
type ExportResult struct {
	Copied   int
	Failures []Failure
}

// Export copies the job's albums into its export folder and writes the
// manifest. Files already there from an earlier run of the same job are
// replaced. A failure to copy one photo is recorded and the export goes on;
// the error is then a [PartialError]. A failure to write the export itself,
// or a canceled ctx, stops it.
func Export(params ExportParams) (ExportResult, error) {
	var result ExportResult
	ctx := params.Ctx
	dst, err := files.FilesVFS(params.Registry, params.Job.Serial)
	if err != nil {
		return result, err
	}
	if err := prepareFolder(ctx, dst, params.Job.RelPath); err != nil {
		return result, err
	}
	entries, err := plan(ctx, params)
	if err != nil {
		return result, err
	}
	taken, err := photos.TakenDates(photos.TakenDatesParams{Ctx: ctx, Queries: params.Queries})
	if err != nil {
		return result, err
	}
	names := driveNames(params.Storage)

	// Every copy is made before the manifest is written, so the manifest's
	// write is the only one under way while it streams.
	for i := range entries {
		if err := ctx.Err(); err != nil {
			return result, err
		}
		e := &entries[i]
		target := path.Join(params.Job.RelPath, e.dest)
		e.outcome = "copied"
		if copyErr := copyOne(ctx, params, *e, dst, target); copyErr != nil {
			e.outcome = ReasonNotCopied
			if errors.Is(copyErr, vfs.ErrNotFound) {
				e.outcome = ReasonMissing
			}
			result.Failures = append(result.Failures, Failure{Name: path.Base(e.relPath), Path: e.dest, Reason: e.outcome})
		} else {
			result.Copied++
			if params.EventBus != nil {
				params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: target, DeviceSerial: params.Job.Serial})
			}
		}
		if params.Report != nil {
			params.Report(float64(i+1) / float64(len(entries)))
		}
	}
	err = writeManifest(ctx, dst, path.Join(params.Job.RelPath, ManifestName), func(w *csv.Writer) error {
		if err := w.Write(manifestHeader); err != nil {
			return err
		}
		for _, e := range entries {
			takenAt := ""
			if t, ok := taken[photos.DuplicatePhoto{DeviceSerial: e.serial, RelPath: e.relPath}]; ok {
				takenAt = t.UTC().Format(time.RFC3339)
			}
			row := []string{e.dest, driveName(names, e.serial), e.relPath, takenAt, strings.Join(e.albums, "; "), e.outcome}
			if err := w.Write(row); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return result, err
	}
	if len(result.Failures) > 0 {
		return result, &PartialError{Failed: len(result.Failures), Total: len(entries)}
	}
	return result, nil
}

// ReadSummaryParams names an export folder to summarize.
type ReadSummaryParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	Serial   string
	RelPath  string
}

// ReadSummaryResult is what an export's manifest says it did. It is empty for
// an export that has not written its manifest yet.
type ReadSummaryResult struct {
	Copied int
	// Failures is the first [MaxListedFailures] files not copied, in manifest
	// order; MoreFailures counts the rest.
	Failures     []Failure
	MoreFailures int
}

// MaxListedFailures caps the failures a summary names.
const MaxListedFailures = 500

// ReadSummary reads an export's manifest, a row at a time, and counts the
// files it copied and names those it did not.
func ReadSummary(params ReadSummaryParams) (ReadSummaryResult, error) {
	result := ReadSummaryResult{Failures: []Failure{}}
	fsys, err := files.FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return result, err
	}
	file, err := fsys.Open(params.Ctx, path.Join(params.RelPath, ManifestName))
	if errors.Is(err, vfs.ErrNotFound) {
		return result, nil
	}
	if err != nil {
		return result, fmt.Errorf("open the manifest: %w", err)
	}
	defer file.Close()
	reader := csv.NewReader(file)
	reader.FieldsPerRecord = len(manifestHeader)
	if _, err := reader.Read(); err != nil {
		// A manifest cut short before its header has nothing to count.
		return result, nil
	}
	for {
		row, err := reader.Read()
		if errors.Is(err, io.EOF) {
			return result, nil
		}
		if err != nil {
			return result, fmt.Errorf("read the manifest: %w", err)
		}
		switch outcome := row[colResult]; {
		case outcome == "copied":
			result.Copied++
		case len(result.Failures) < MaxListedFailures:
			result.Failures = append(result.Failures, Failure{Name: path.Base(row[colSourcePath]), Path: row[colFile], Reason: outcome})
		default:
			result.MoreFailures++
		}
	}
}

// NewHandlerParams configures [NewHandler].
type NewHandlerParams struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
}

// NewHandler returns the jobutil Handler for [Kind]. It runs the export as
// the account that queued it, with its access as it stands now, and fails at
// once if that account can no longer write to the export folder.
func NewHandler(params NewHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode export params: %w", err)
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
			_, err = Export(ExportParams{
				Ctx:         ctx,
				Queries:     params.Database.Queries,
				Registry:    params.Registry,
				Access:      creator.Access,
				Job:         job,
				Storage:     params.Storage,
				EventBus:    params.EventBus,
				IOSemaphore: params.IOSemaphore,
				Report:      report,
			})
			return err
		},
		Validate: func(raw json.RawMessage) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode export params: %w", err)
			}
			return nil
		},
	}
}

// entry is one file an export copies: the original, where the copy goes
// inside the export folder, and the album paths of the account that hold it.
type entry struct {
	serial  string
	relPath string
	dest    string
	albums  []string
	// outcome is "copied", [ReasonMissing] or [ReasonNotCopied] once the
	// copy has been tried.
	outcome string
}

// photoKey identifies an original across albums: its device and canonical
// path.
type photoKey struct {
	serial  string
	relPath string
}

// manifestHeader names the manifest's columns, in order; the col* constants
// index them.
var manifestHeader = []string{"file", "source_drive", "source_path", "taken", "albums", "result"}

const (
	colFile       = 0
	colSourcePath = 2
	colResult     = 5
)

// libraryLimit lists the whole library in one page.
const libraryLimit = math.MaxInt32

// folderUnsafe are the characters a folder name may not hold on the drives a
// family exports to, FAT and exFAT USB sticks included.
const folderUnsafe = `\/:*?"<>|`

// plan lists every file the export copies, in the order it copies them: each
// chosen album's photos, then its sub-albums', then, for the library, the
// photos in no album. It reads the account's albums and pointers and the
// library listing, and writes nothing.
//
// The account's private photos are never exported: a copy in a folder would
// be a copy anyone with access to that folder sees (#3499). Its archived
// photos go with the albums they are in, and are left out of the photos in no
// album, as they are out of its library.
func plan(ctx context.Context, params ExportParams) ([]entry, error) {
	userID := params.Access.Principal().UserID
	marks, err := visibilityutil.Load(visibilityutil.LoadParams{Ctx: ctx, Queries: params.Queries, UserID: userID})
	if err != nil {
		return nil, err
	}
	view := marks.View
	albums, err := params.Queries.ListAlbums(ctx, userID)
	if err != nil {
		return nil, fmt.Errorf("list albums: %w", err)
	}
	byID := make(map[int64]db.PhotoAlbum, len(albums))
	children := map[int64][]db.PhotoAlbum{}
	var roots []db.PhotoAlbum
	for _, a := range albums {
		byID[a.ID] = a
		if a.ParentID.Valid {
			children[a.ParentID.Int64] = append(children[a.ParentID.Int64], a)
		} else {
			roots = append(roots, a)
		}
	}
	// albumPath is an album's name under its ancestors', as "Trips/Japan".
	// The depth bound keeps a parent cycle, which no write makes, finite.
	albumPath := func(a db.PhotoAlbum) string {
		parts := []string{a.Name}
		for i := 0; a.ParentID.Valid && i < len(albums); i++ {
			a = byID[a.ParentID.Int64]
			parts = append([]string{a.Name}, parts...)
		}
		return strings.Join(parts, "/")
	}

	items := map[int64][]db.PhotoAlbumItem{}
	member := map[photoKey][]string{}
	for _, a := range albums {
		listed, err := params.Queries.ListAlbumItems(ctx, a.ID)
		if err != nil {
			return nil, fmt.Errorf("list album %d: %w", a.ID, err)
		}
		// Oldest first, so the copies are numbered in the order they joined.
		for i := len(listed) - 1; i >= 0; i-- {
			item := listed[i]
			if !params.Access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable ||
				!view.InAlbums(item.DeviceSerial, item.RelPath) {
				continue
			}
			items[a.ID] = append(items[a.ID], item)
			key := photoKey{serial: item.DeviceSerial, relPath: accessutil.Canonical(item.RelPath)}
			member[key] = append(member[key], albumPath(a))
		}
	}
	for _, paths := range member {
		sort.Strings(paths)
	}

	chosen := roots
	if !params.Job.Library {
		chosen = chosenAlbums(params.Job.AlbumIDs, byID)
	}
	names := map[string]bool{strings.ToLower(ManifestName): true}
	if params.Job.Library {
		names[strings.ToLower(NotInAlbumFolder)] = true
	}
	var entries []entry
	var walk func(a db.PhotoAlbum, dir string)
	walk = func(a db.PhotoAlbum, dir string) {
		for _, item := range items[a.ID] {
			key := photoKey{serial: item.DeviceSerial, relPath: accessutil.Canonical(item.RelPath)}
			entries = append(entries, entry{
				serial:  item.DeviceSerial,
				relPath: key.relPath,
				dest:    freeName(names, dir, path.Base(key.relPath), true),
				albums:  member[key],
			})
		}
		for _, child := range children[a.ID] {
			walk(child, freeName(names, dir, folderName(child.Name), false))
		}
	}
	if !params.Job.Library && len(chosen) == 1 {
		walk(chosen[0], "")
	} else {
		for _, a := range chosen {
			walk(a, freeName(names, "", folderName(a.Name), false))
		}
	}

	if params.Job.Library {
		library, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx:           ctx,
			Registry:      params.Registry,
			Access:        params.Access,
			Limit:         libraryLimit,
			IncludeVideos: true,
			Sort:          photos.SortName,
			Order:         photos.OrderAsc,
			Visibility:    view,
		})
		if err != nil {
			return nil, fmt.Errorf("list the library: %w", err)
		}
		for _, photo := range library.Photos {
			rel := accessutil.Canonical(photo.RelPath)
			if len(member[photoKey{serial: photo.Serial, relPath: rel}]) > 0 {
				continue
			}
			dir := path.Join(NotInAlbumFolder, path.Dir(rel))
			entries = append(entries, entry{serial: photo.Serial, relPath: rel, dest: freeName(names, dir, path.Base(rel), true)})
		}
	}
	return entries, nil
}

// chosenAlbums is the albums asked for that still exist, in the order asked,
// leaving out any asked for twice or beneath another asked for: that one is
// exported inside its ancestor's folder already.
func chosenAlbums(ids []int64, byID map[int64]db.PhotoAlbum) []db.PhotoAlbum {
	asked := map[int64]bool{}
	for _, id := range ids {
		asked[id] = true
	}
	var chosen []db.PhotoAlbum
	seen := map[int64]bool{}
	for _, id := range ids {
		a, ok := byID[id]
		if !ok || seen[id] {
			continue
		}
		seen[id] = true
		beneath := false
		for p, i := a, 0; p.ParentID.Valid && i < len(byID); i++ {
			p = byID[p.ParentID.Int64]
			beneath = beneath || asked[p.ID]
		}
		if !beneath {
			chosen = append(chosen, a)
		}
	}
	return chosen
}

// freeName is name inside dir, numbered "name (2).jpg", "name (3).jpg", and so
// on past every path names already holds ignoring case, which it then holds
// too. A file keeps its extension after the number; a folder has none.
func freeName(names map[string]bool, dir, name string, isFile bool) string {
	stem, ext := name, ""
	if isFile {
		ext = path.Ext(name)
		stem = strings.TrimSuffix(name, ext)
	}
	candidate := path.Join(dir, name)
	for n := 2; names[strings.ToLower(candidate)]; n++ {
		candidate = path.Join(dir, fmt.Sprintf("%s (%d)%s", stem, n, ext))
	}
	names[strings.ToLower(candidate)] = true
	return candidate
}

// folderName is an album name as a folder name any drive accepts: the
// characters [folderUnsafe] lists, and control characters, become '_', and
// trailing dots and spaces go. A name left with nothing is "Album".
func folderName(name string) string {
	safe := strings.Map(func(r rune) rune {
		if r < 0x20 || strings.ContainsRune(folderUnsafe, r) {
			return '_'
		}
		return r
	}, name)
	safe = strings.TrimRight(strings.TrimSpace(safe), ". ")
	if safe == "" {
		return "Album"
	}
	return safe
}

// freeFolder is name inside parent, numbered "name (2)" and so on past every
// entry the folder already holds.
func freeFolder(ctx context.Context, fsys vfs.VFS, parent, name string) (string, error) {
	candidate := path.Join(parent, name)
	for n := 2; ; n++ {
		_, err := fsys.Stat(ctx, candidate)
		if errors.Is(err, vfs.ErrNotFound) {
			return candidate, nil
		}
		if err != nil {
			return "", fmt.Errorf("stat %s: %w", candidate, err)
		}
		candidate = path.Join(parent, fmt.Sprintf("%s (%d)", name, n))
	}
}

// prepareFolder makes the export folder and marks it, so the photo library
// never lists the copies beside their originals.
func prepareFolder(ctx context.Context, fsys vfs.VFS, rel string) error {
	if err := fsys.MkdirAll(ctx, rel); err != nil {
		return fmt.Errorf("create %s: %w", rel, err)
	}
	return photos.MarkDocumentMedia(ctx, fsys, rel)
}

// copyOne copies one original to target, replacing a copy an earlier run of
// the export left there.
func copyOne(ctx context.Context, params ExportParams, e entry, dst vfs.VFS, target string) error {
	src, err := files.FilesVFS(params.Registry, e.serial)
	if err != nil {
		return err
	}
	if err := dst.MkdirAll(ctx, path.Dir(target)); err != nil {
		return err
	}
	if params.IOSemaphore != nil {
		if !params.IOSemaphore.AcquireDefault(ctx) {
			return fmt.Errorf("export: IO semaphore timeout copying %s", e.relPath)
		}
		defer params.IOSemaphore.Release()
	}
	return vfs.CopyBetween(ctx, src, e.relPath, dst, target, vfs.CopyOptions{})
}

// writeManifest writes rel from the CSV rows fill writes, streamed through a
// pipe rather than built up in memory. An error from fill aborts the write.
func writeManifest(ctx context.Context, fsys vfs.VFS, rel string, fill func(*csv.Writer) error) error {
	pr, pw := io.Pipe()
	go func() {
		w := csv.NewWriter(pw)
		err := fill(w)
		if err == nil {
			w.Flush()
			err = w.Error()
		}
		_ = pw.CloseWithError(err)
	}()
	err := fsys.Write(ctx, rel, pr, vfs.WriteOptions{ContentType: "text/csv"})
	// Unblock fill if the write stopped before reading everything.
	_ = pr.CloseWithError(err)
	if err != nil {
		return fmt.Errorf("write the manifest: %w", err)
	}
	return nil
}

// driveNames maps every managed drive's serial to its name, "" for the
// internal drive. A nil storage service names none.
func driveNames(storage *storageutil.StorageService) map[string]string {
	names := map[string]string{}
	if storage == nil {
		return names
	}
	managed, err := storage.GetManagedDevices()
	if err != nil {
		return names
	}
	for _, d := range managed {
		if d.UsbInfo != nil {
			names[d.UsbInfo.GetSerial()] = d.Name
		}
	}
	return names
}

// driveName is "Built-in storage" for serial "", what names calls any other
// serial, or the serial itself when it has no name.
func driveName(names map[string]string, serial string) string {
	switch {
	case serial == "":
		return "Built-in storage"
	case names[serial] != "":
		return names[serial]
	default:
		return serial
	}
}
