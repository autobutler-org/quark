package camera

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"log"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// The reasons a file is not imported, as the summary words them.
const (
	// ReasonUnreadable is a file the card would not give up.
	ReasonUnreadable = "could not be read from the card"
	// ReasonNotSaved is a file that could not be written, such as on a full
	// drive.
	ReasonNotSaved = "could not be saved"
	// ReasonChanged is a file whose content differed between the two reads
	// of it, the hash and the copy. The copy is removed.
	ReasonChanged = "changed while it was being copied"
)

// MaxListedFailures caps the failed files the summary names one by one; the
// count covers every one.
const MaxListedFailures = 1000

// maxNameTries bounds the numbered names tried for a file whose name is
// already taken in its day folder.
const maxNameTries = 1000

// ImportParams is an import to run.
type ImportParams struct {
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Access is the account the import runs as: a file counts as already on
	// the Quark when it holds a copy this account can read.
	Access accessutil.Access
	Job    JobParams
	// EventBus is told of every file and folder made. Nil publishes nothing.
	EventBus *eventbus.Bus
	// IOSemaphore throttles the writes to yield to interactive requests. Nil
	// does not throttle.
	IOSemaphore *iosemutil.Semaphore
	// Eject unmounts the card with a serial. Nil cannot eject.
	Eject func(serial string) error
	// Report receives the fraction done. Nil reports nothing.
	Report func(float64)
}

// Failure is one file the import could not bring in.
type Failure struct {
	// Name is the file's name on the card.
	Name string
	// Reason is one of the Reason constants.
	Reason string
}

// ImportResult is what an import did.
type ImportResult struct {
	// Imported counts the photos and videos copied.
	Imported int
	// Duplicates counts the ones skipped because the Quark already held
	// them, or the card held them twice.
	Duplicates int
	// Failed is every file neither copied nor skipped, in card order.
	Failed []Failure
	// Ejected is true when the card was ejected afterwards.
	Ejected bool
	// EjectError says why an eject that was asked for failed.
	EjectError string
}

// Import copies the job's card into its destination as the package doc says,
// ejects the card if asked, and writes the summary. A file that cannot be
// read or written is named in the summary and the rest go on; a canceled
// ctx, a card that is gone, or a destination folder that cannot be made
// stops it.
func Import(params ImportParams) (ImportResult, error) {
	card, err := vfs.DeviceRootFS(params.Registry, params.Job.CardSerial)
	if err != nil {
		return ImportResult{}, ErrCardNotFound
	}
	dest, err := vfs.FilesFS(params.Registry, params.Job.Serial)
	if err != nil {
		return ImportResult{}, ErrDestinationNotFound
	}
	scan, err := Scan(params.Ctx, card)
	if err != nil {
		return ImportResult{}, err
	}
	r := &importRun{
		params:      params,
		card:        card,
		dest:        dest,
		total:       2 * scan.Bytes,
		seen:        map[string]bool{},
		madeFolders: map[string]bool{},
		exists:      photos.ExistsIn(params.Ctx, params.Registry),
	}
	if err := r.mkdir(params.Job.RelPath); err != nil {
		return r.result, err
	}
	for _, g := range groupFiles(scan.Files) {
		if err := r.importGroup(g); err != nil {
			return r.result, err
		}
	}
	if params.Job.Eject {
		r.eject()
	}
	r.report(1)
	return r.result, r.writeSummary()
}

// importRun is one import in progress.
type importRun struct {
	params ImportParams
	card   vfs.VFS
	dest   vfs.VFS
	result ImportResult
	// done and total are bytes: each file is read twice, to hash and to copy.
	done, total int64
	// seen holds the hash of every file this run copied, so a file the card
	// holds twice is copied once.
	seen        map[string]bool
	madeFolders map[string]bool
	exists      func(serial, relPath string) bool
}

// group is the files on a card that belong together: one name in one folder,
// as a RAW+JPEG pair or a Live Photo and its video are.
type group []CardFile

// groupFiles groups files by folder and by name without its extension,
// ignoring case, in the order each group first appears.
func groupFiles(files []CardFile) []group {
	var groups []group
	index := map[string]int{}
	for _, f := range files {
		base := path.Base(f.Path)
		key := strings.ToLower(path.Join(path.Dir(f.Path), strings.TrimSuffix(base, path.Ext(base))))
		i, ok := index[key]
		if !ok {
			i = len(groups)
			index[key] = i
			groups = append(groups, nil)
		}
		groups[i] = append(groups[i], f)
	}
	return groups
}

// pending is one file of a group, hashed and waiting to be copied.
type pending struct {
	file CardFile
	hash string
}

// importGroup hashes a group's files, skips the ones the Quark already
// holds, and copies the rest into the day folder of the group's capture date
// under one numbered name.
func (r *importRun) importGroup(g group) error {
	ctx := r.params.Ctx
	var copies []pending
	for _, f := range g {
		if err := ctx.Err(); err != nil {
			return err
		}
		sum, err := r.hashFile(f.Path)
		r.advance(f.Size)
		if err != nil {
			if ctxErr := ctx.Err(); ctxErr != nil {
				return ctxErr
			}
			log.Printf("[camera-import] read %s: %v", f.Path, err)
			r.fail(f, ReasonUnreadable)
			r.advance(f.Size)
			continue
		}
		known, err := r.known(sum)
		if err != nil {
			return err
		}
		if known {
			r.result.Duplicates++
			r.advance(f.Size)
			continue
		}
		copies = append(copies, pending{file: f, hash: sum})
	}
	if len(copies) == 0 {
		return nil
	}

	taken := r.takenAt(g)
	folder := path.Join(r.params.Job.RelPath, dayFolder(taken))
	if err := r.mkdir(folder); err != nil {
		return err
	}
	n := r.freeNumber(folder, copies)
	for _, p := range copies {
		if err := r.copyFile(folder, n, p, taken); err != nil {
			return err
		}
		r.advance(p.file.Size)
	}
	return nil
}

// hashFile is the SHA-256 of a file on the card, read as a stream.
func (r *importRun) hashFile(p string) (string, error) {
	f, err := r.card.Open(r.params.Ctx, p)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, contextReader{ctx: r.params.Ctx, r: f}); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// known reports whether the Quark already holds a file with this hash that
// the account can read, or this run copied one.
func (r *importRun) known(sum string) (bool, error) {
	if r.seen[sum] {
		return true, nil
	}
	found, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: r.params.Ctx, Queries: r.params.Queries, Hashes: []string{sum},
		Access: r.params.Access, Exists: r.exists,
	})
	if err != nil {
		return false, err
	}
	return len(found) > 0, nil
}

// takenAt is the date a group was taken: the first EXIF capture date among
// its photos, or else the earliest modification time among its files.
func (r *importRun) takenAt(g group) time.Time {
	for _, f := range g {
		if f.Video {
			continue
		}
		if t, ok := r.exifDate(f.Path); ok {
			return t
		}
	}
	earliest := g[0].ModTime
	for _, f := range g[1:] {
		if f.ModTime.Before(earliest) {
			earliest = f.ModTime
		}
	}
	return earliest
}

// exifDate reads a photo's EXIF capture date from the card.
func (r *importRun) exifDate(p string) (time.Time, bool) {
	f, err := r.card.Open(r.params.Ctx, p)
	if err != nil {
		return time.Time{}, false
	}
	defer f.Close()
	exif, err := photos.DecodeExif(f, photos.ImageFormatFromPath(p))
	if err != nil || exif == nil || exif.DateTaken == nil {
		return time.Time{}, false
	}
	return *exif.DateTaken, true
}

// freeNumber is the smallest n for which every file of copies is free in
// folder under its [storageutil.NumberedName], so a pair keeps one name.
func (r *importRun) freeNumber(folder string, copies []pending) int {
	for n := 0; n < maxNameTries; n++ {
		free := true
		for _, p := range copies {
			_, err := r.dest.Stat(r.params.Ctx, path.Join(folder, storageutil.NumberedName(path.Base(p.file.Path), n)))
			if !errors.Is(err, vfs.ErrNotFound) {
				free = false
				break
			}
		}
		if free {
			return n
		}
	}
	return 0
}

// copyFile streams one file from the card into folder under its numbered
// name, or the next free one when that was taken since freeNumber looked,
// checks it is the file that was hashed, dates it, and records its hashes. A
// file that cannot be read or written is a failure, not an error: only a
// canceled ctx stops the import.
func (r *importRun) copyFile(folder string, n int, p pending, taken time.Time) error {
	ctx := r.params.Ctx
	if sem := r.params.IOSemaphore; sem != nil {
		if !sem.AcquireDefault(ctx) {
			if err := ctx.Err(); err != nil {
				return err
			}
			r.fail(p.file, ReasonNotSaved)
			return nil
		}
		defer sem.Release()
	}
	name := path.Base(p.file.Path)
	var target string
	var copied hash.Hash
	var err error
	for k := n; k < n+maxNameTries; k++ {
		target = path.Join(folder, storageutil.NumberedName(name, k))
		copied, err = r.write(p.file.Path, target)
		if !errors.Is(err, vfs.ErrConflict) {
			break
		}
	}
	if err != nil {
		if ctxErr := ctx.Err(); ctxErr != nil {
			return ctxErr
		}
		reason := ReasonNotSaved
		if errors.Is(err, errCardRead) {
			reason = ReasonUnreadable
		}
		log.Printf("[camera-import] copy %s to %s: %v", p.file.Path, target, err)
		r.fail(p.file, reason)
		return nil
	}
	if hex.EncodeToString(copied.Sum(nil)) != p.hash {
		if err := r.dest.Delete(ctx, target, vfs.DeleteOptions{}); err != nil {
			log.Printf("[camera-import] remove changed copy %s: %v", target, err)
		}
		r.fail(p.file, ReasonChanged)
		return nil
	}
	if setter, ok := r.dest.(vfs.TimeSetter); ok {
		if err := setter.SetModTime(ctx, target, taken); err != nil {
			log.Printf("[camera-import] date %s: %v", target, err)
		}
	}
	r.storeHashes(target)
	r.seen[p.hash] = true
	r.result.Imported++
	r.publish(eventbus.EventUpload, target)
	return nil
}

// errCardRead marks a copy that failed reading the card rather than writing
// the destination.
var errCardRead = errors.New("read the card")

// write streams the card's file at src to target, refusing a taken name, and
// returns the hash of what it read. The destination's Write lands the file
// under its name only once it is whole.
func (r *importRun) write(src, target string) (hash.Hash, error) {
	ctx := r.params.Ctx
	f, err := r.card.Open(ctx, src)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", errCardRead, err)
	}
	defer f.Close()
	h := sha256.New()
	reader := &trackingReader{r: io.TeeReader(contextReader{ctx: ctx, r: f}, h)}
	if err := r.dest.Write(ctx, target, reader, vfs.WriteOptions{IfNoneMatch: "*"}); err != nil {
		if reader.err != nil && !errors.Is(err, vfs.ErrConflict) {
			return nil, fmt.Errorf("%w: %w", errCardRead, reader.err)
		}
		return nil, err
	}
	return h, nil
}

// storeHashes records a copied file's content hash, so the next import
// skips it, and its capture date. A failure is logged: the file is stored
// either way.
func (r *importRun) storeHashes(target string) {
	ctx := r.params.Ctx
	f, err := r.dest.Open(ctx, target)
	if err != nil {
		log.Printf("[camera-import] reopen %s: %v", target, err)
		return
	}
	defer f.Close()
	if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx: ctx, Queries: r.params.Queries, Serial: r.params.Job.Serial, RelPath: target, Source: f,
	}); err != nil {
		log.Printf("[camera-import] hash %s: %v", target, err)
	}
}

// mkdir makes a folder once per run and announces it when it is new.
func (r *importRun) mkdir(folder string) error {
	if r.madeFolders[folder] {
		return nil
	}
	ctx := r.params.Ctx
	_, statErr := r.dest.Stat(ctx, folder)
	if err := r.dest.MkdirAll(ctx, folder); err != nil {
		return fmt.Errorf("make %s: %w", folder, err)
	}
	r.madeFolders[folder] = true
	if errors.Is(statErr, vfs.ErrNotFound) {
		r.publish(eventbus.EventNewFolder, folder)
	}
	return nil
}

// eject unmounts the card, recording why it could not.
func (r *importRun) eject() {
	if r.params.Eject == nil {
		r.result.EjectError = "this Quark cannot eject drives"
		return
	}
	if err := r.params.Eject(r.params.Job.CardSerial); err != nil {
		log.Printf("[camera-import] eject %s: %v", r.params.Job.CardSerial, err)
		r.result.EjectError = "it may still be in use"
		return
	}
	r.result.Ejected = true
}

// publish announces a change to the destination.
func (r *importRun) publish(kind eventbus.EventKind, p string) {
	if r.params.EventBus != nil {
		r.params.EventBus.Publish(eventbus.Event{Kind: kind, Path: p, DeviceSerial: r.params.Job.Serial})
	}
}

// fail records a file that was not imported.
func (r *importRun) fail(f CardFile, reason string) {
	r.result.Failed = append(r.result.Failed, Failure{Name: path.Base(f.Path), Reason: reason})
}

// advance counts n bytes done and reports progress.
func (r *importRun) advance(n int64) {
	r.done += n
	if r.total > 0 {
		r.report(min(float64(r.done)/float64(r.total), 1))
	}
}

// report hands progress to the job, when there is one to tell.
func (r *importRun) report(fraction float64) {
	if r.params.Report != nil {
		r.params.Report(fraction)
	}
}

// writeSummary writes [SummaryName] into the destination, replacing the one
// an earlier import left. Its size is bounded by [MaxListedFailures], not by
// the card, so it is built in memory.
func (r *importRun) writeSummary() error {
	var b strings.Builder
	res := r.result
	fmt.Fprintf(&b, "Camera import from %s, finished %s\n\n", r.params.Job.CardName,
		time.Now().UTC().Format("2006-01-02 15:04 UTC"))
	fmt.Fprintf(&b, "Photos and videos imported: %d\n", res.Imported)
	fmt.Fprintf(&b, "Already on your Quark, skipped: %d\n", res.Duplicates)
	fmt.Fprintf(&b, "Could not be imported: %d\n", len(res.Failed))
	switch {
	case res.Ejected:
		b.WriteString("\nThe card was ejected. You can unplug it.\n")
	case res.EjectError != "":
		fmt.Fprintf(&b, "\nThe card could not be ejected: %s.\n", res.EjectError)
	}
	if len(res.Failed) > 0 {
		b.WriteString("\nNot imported:\n")
		for i, f := range res.Failed {
			if i == MaxListedFailures {
				fmt.Fprintf(&b, "...and %d more\n", len(res.Failed)-i)
				break
			}
			fmt.Fprintf(&b, "%s: %s\n", f.Name, f.Reason)
		}
	}
	target := path.Join(r.params.Job.RelPath, SummaryName)
	if err := r.dest.Write(r.params.Ctx, target, strings.NewReader(b.String()), vfs.WriteOptions{}); err != nil {
		return fmt.Errorf("write the summary: %w", err)
	}
	r.publish(eventbus.EventUpload, target)
	return nil
}

// contextReader stops a copy once ctx is canceled.
type contextReader struct {
	ctx context.Context
	r   io.Reader
}

func (c contextReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.r.Read(p)
}

// trackingReader remembers the error its reader failed with, so a failed
// copy can say whether the card or the destination failed.
type trackingReader struct {
	r   io.Reader
	err error
}

func (t *trackingReader) Read(p []byte) (int, error) {
	n, err := t.r.Read(p)
	if err != nil && !errors.Is(err, io.EOF) {
		t.err = err
	}
	return n, err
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
// if that account can no longer write the destination.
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
				Eject: func(serial string) error {
					_, err := deviceutil.Disable(deviceutil.DisableParams{Storage: params.Storage, Serial: serial})
					return err
				},
				Report: report,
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
