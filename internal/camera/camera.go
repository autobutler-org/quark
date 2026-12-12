// Package camera imports photos and videos from a camera's memory card,
// or a camera in mass-storage mode, plugged into the Quark (#4186).
//
// A card is any USB drive with a DCIM folder at the top of its volume. It is
// read through its read-only [vfs.DeviceRootNamespace], so an import never
// writes to it. [Scan] lists what DCIM holds, [GetOffer] says what the
// storage page and the notification offer for a card, and [StartImport]
// queues a [Kind] job that [Import] runs.
//
// The import copies each photo and video into
// <destination>/<YYYY>/<YYYY-MM-DD>/, dated by its EXIF capture date, or by
// its modification time when it has none. A RAW+JPEG pair and a Live Photo's
// video share a name on the card and go into one day folder together. A file
// the Quark already holds, by SHA-256 rather than by name, is skipped, so a
// renamed copy is still found and running an import twice copies nothing the
// second time. Each file is streamed from the card into the destination and
// lands under its name only once it is whole; a name already taken in the day
// folder gets the upload's numbered name, IMG_0001_(1).JPG, one number for a
// whole pair. The import writes [SummaryName] into the destination when it
// ends and, when asked, ejects the card.
package camera

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Kind is the jobutil kind an import runs under. One import runs at a time.
const Kind = "camera-import"

// DCIMFolder is the folder a camera keeps its photos in, at the top of the
// card. A drive without one is not a camera card.
const DCIMFolder = "DCIM"

// DefaultFolder is the folder on built-in storage the first import goes to.
// Each later one offers the folder the one before it used.
const DefaultFolder = "Camera imports"

// SummaryName is the summary an import writes into its destination folder
// when it ends, replacing the one before.
const SummaryName = "Import summary.txt"

// The failures a caller of [StartImport] can fix.
var (
	// ErrCardNotFound reports a drive that is not attached.
	ErrCardNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that drive is not connected")
	// ErrNotCameraCard reports a drive with no DCIM folder.
	ErrNotCameraCard error = serverutil.NewHttpError(http.StatusNotFound, "that drive has no DCIM folder")
	// ErrNothingToImport reports a card with no photos or videos.
	ErrNothingToImport error = serverutil.NewHttpError(http.StatusBadRequest, "the card has no photos or videos")
	// ErrDestinationIsCard reports a destination on the card itself.
	ErrDestinationIsCard error = serverutil.NewHttpError(http.StatusBadRequest, "choose a folder on another drive than the card")
	// ErrDestinationNotFound reports a destination drive that is not attached.
	ErrDestinationNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the destination drive is not connected")
	// ErrDestinationForbidden reports a folder the account cannot add files
	// to.
	ErrDestinationForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you can't add files to that folder")
	// ErrImportRunning reports a card an import is already pending or
	// running from.
	ErrImportRunning error = serverutil.NewHttpError(http.StatusConflict, "photos are already being imported from this card")
)

// JobParams is what an import job stores. Serial and RelPath are the
// destination folder, under the names [jobutil.Job.Source] reads.
type JobParams struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	// CardSerial is the card's USB serial.
	CardSerial string `json:"cardSerial"`
	// CardName is the card's name, for the job's label.
	CardName string `json:"cardName"`
	// Fingerprint is the card's [ScanResult.Fingerprint] when the import was
	// queued. A completed import with the card's fingerprint as it is now
	// means there is nothing new on it.
	Fingerprint string `json:"fingerprint"`
	// Eject unmounts the card when the import completes.
	Eject bool `json:"eject"`
}

// CardFile is one photo or video on a card.
type CardFile struct {
	// Path is the file's path on the card, "DCIM/100CANON/IMG_0001.JPG".
	Path    string
	Size    int64
	ModTime time.Time
	// Video is true for a video, false for a photo.
	Video bool
}

// ScanResult is what a card's DCIM folder holds.
type ScanResult struct {
	// Files are the photos and videos, in the card's lexical order.
	Files  []CardFile
	Photos int
	Videos int
	// Bytes is the size of every file together.
	Bytes int64
	// Fingerprint changes whenever a file is added, removed or changed.
	Fingerprint string
}

// Scan lists the photos and videos under the card's DCIM folder, by the MIME
// type every listing judges a file by. Hidden files, such as the ._ files a
// Mac leaves, are skipped. A card with no DCIM folder is [ErrNotCameraCard].
// It reads the folder listings only, never a file.
func Scan(ctx context.Context, card vfs.VFS) (ScanResult, error) {
	dcim, err := findDCIM(ctx, card)
	if err != nil {
		return ScanResult{}, err
	}
	var result ScanResult
	h := sha256.New()
	err = vfs.Walk(ctx, card, dcim, func(fi vfs.FileInfo) error {
		if strings.HasPrefix(fi.Name, ".") {
			if fi.IsDir {
				return fs.SkipDir
			}
			return nil
		}
		if fi.IsDir {
			return nil
		}
		video := strings.HasPrefix(fi.MimeType, "video/")
		if !video && !strings.HasPrefix(fi.MimeType, "image/") {
			return nil
		}
		result.Files = append(result.Files, CardFile{Path: fi.Path, Size: fi.Size, ModTime: fi.ModTime, Video: video})
		if video {
			result.Videos++
		} else {
			result.Photos++
		}
		result.Bytes += fi.Size
		_, _ = fmt.Fprintf(h, "%s\x00%d\x00%d\n", fi.Path, fi.Size, fi.ModTime.Unix())
		return nil
	})
	if err != nil {
		return ScanResult{}, err
	}
	result.Fingerprint = hex.EncodeToString(h.Sum(nil))[:16]
	return result, nil
}

// findDCIM is the card's DCIM folder, matched without regard to case as FAT
// matches names.
func findDCIM(ctx context.Context, card vfs.VFS) (string, error) {
	top, err := card.List(ctx, "", nil)
	if errors.Is(err, vfs.ErrNotFound) {
		return "", ErrCardNotFound
	}
	if err != nil {
		return "", err
	}
	for _, fi := range top {
		if fi.IsDir && strings.EqualFold(fi.Name, DCIMFolder) {
			return fi.Name, nil
		}
	}
	return "", ErrNotCameraCard
}

// IsCameraCard reports whether the drive with serial is attached and has a
// DCIM folder.
func IsCameraCard(ctx context.Context, registry vfs.Registry, serial string) bool {
	card, err := vfs.DeviceRootFS(registry, serial)
	if err != nil {
		return false
	}
	_, err = findDCIM(ctx, card)
	return err == nil
}

// Offer is what the Quark offers for one camera card.
type Offer struct {
	// DeviceSerial is the card's serial.
	DeviceSerial string `json:"deviceSerial"`
	// Photos and Videos count what the card's DCIM folder holds.
	Photos int `json:"photos"`
	Videos int `json:"videos"`
	// Bytes is their size together.
	Bytes int64 `json:"bytes"`
	// Imported is true when the newest import from the card completed and
	// the card has not changed since.
	Imported bool `json:"imported"`
	// ActiveJobID is the import pending or running from the card, 0 for none.
	ActiveJobID int64 `json:"activeJobId"`
	// DestinationSerial and DestinationPath are the folder to offer: the one
	// the newest import from any card went to, or [DefaultFolder] on built-in
	// storage.
	DestinationSerial string `json:"destinationSerial"`
	DestinationPath   string `json:"destinationPath"`
}

// GetOfferParams names the card to read an offer for.
type GetOfferParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Queue holds the earlier imports. Nil reads as none.
	Queue  *jobutil.Queue
	Serial string
}

// GetOffer scans the card with Serial and says what to offer for it: what it
// holds, whether it was imported already, and where to import it to. A drive
// that is not attached is [ErrCardNotFound], one with no DCIM folder
// [ErrNotCameraCard].
func GetOffer(params GetOfferParams) (Offer, error) {
	card, err := vfs.DeviceRootFS(params.Registry, params.Serial)
	if err != nil {
		return Offer{}, ErrCardNotFound
	}
	scan, err := Scan(params.Ctx, card)
	if err != nil {
		return Offer{}, err
	}
	offer := Offer{
		DeviceSerial:    params.Serial,
		Photos:          scan.Photos,
		Videos:          scan.Videos,
		Bytes:           scan.Bytes,
		DestinationPath: DefaultFolder,
	}
	jobs, err := imports(params.Ctx, params.Queue)
	if err != nil {
		return Offer{}, err
	}
	if len(jobs) > 0 {
		offer.DestinationSerial, offer.DestinationPath = jobs[0].params.Serial, jobs[0].params.RelPath
	}
	if active, ok := activeImport(jobs, params.Serial); ok {
		offer.ActiveJobID = active.ID
	}
	for _, j := range jobs {
		if j.params.CardSerial != params.Serial || j.Status != jobutil.StatusCompleted {
			continue
		}
		offer.Imported = j.params.Fingerprint == scan.Fingerprint
		break
	}
	return offer, nil
}

// Offers is the offer for every attached camera card that holds a photo or
// video, has no import running and has changed since its last import: the
// cards to tell an admin about.
func Offers(ctx context.Context, registry vfs.Registry, queue *jobutil.Queue) ([]Offer, error) {
	var offers []Offer
	for _, serial := range vfs.DeviceRootSerials(registry) {
		offer, err := GetOffer(GetOfferParams{Ctx: ctx, Registry: registry, Queue: queue, Serial: serial})
		if errors.Is(err, ErrNotCameraCard) || errors.Is(err, ErrCardNotFound) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if offer.Imported || offer.ActiveJobID != 0 || offer.Photos+offer.Videos == 0 {
			continue
		}
		offers = append(offers, offer)
	}
	return offers, nil
}

// importJob is a queued import with its params decoded.
type importJob struct {
	jobutil.Job
	params JobParams
}

// imports lists every import, newest first. A nil queue has none.
func imports(ctx context.Context, queue *jobutil.Queue) ([]importJob, error) {
	if queue == nil {
		return nil, nil
	}
	listed, err := queue.List(ctx, jobutil.ListParams{Kinds: []string{Kind}})
	if errors.Is(err, jobutil.ErrUnknownKind) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("list camera imports: %w", err)
	}
	out := make([]importJob, 0, len(listed.Jobs))
	for _, j := range listed.Jobs {
		var p JobParams
		if json.Unmarshal(j.Params, &p) != nil {
			continue
		}
		out = append(out, importJob{Job: j, params: p})
	}
	return out, nil
}

// activeImport is the import pending or running from the card with serial.
func activeImport(jobs []importJob, serial string) (importJob, bool) {
	for _, j := range jobs {
		if j.params.CardSerial == serial && (j.Status == jobutil.StatusPending || j.Status == jobutil.StatusRunning) {
			return j, true
		}
	}
	return importJob{}, false
}

// StartImportParams asks for an import.
type StartImportParams struct {
	// Ctx bounds the checks made before the job is queued.
	Ctx      context.Context
	Registry vfs.Registry
	// Queue runs the import. Its Handler for [Kind] comes from [NewHandler].
	Queue *jobutil.Queue
	// Access is the account importing, which must be able to write the
	// destination.
	Access accessutil.Access
	// CardSerial is the card to import from.
	CardSerial string
	// DestinationSerial is the drive to import to, "" for built-in storage.
	DestinationSerial string
	// DestinationPath is the folder on it, made if missing. Empty is
	// [DefaultFolder].
	DestinationPath string
	// Eject unmounts the card once the import completes.
	Eject bool
}

// StartImport checks the card and the destination and queues the import.
func StartImport(params StartImportParams) (jobutil.Job, error) {
	ctx := params.Ctx
	card, err := vfs.DeviceRootFS(params.Registry, params.CardSerial)
	if err != nil {
		return jobutil.Job{}, ErrCardNotFound
	}
	scan, err := Scan(ctx, card)
	if err != nil {
		return jobutil.Job{}, err
	}
	if len(scan.Files) == 0 {
		return jobutil.Job{}, ErrNothingToImport
	}
	if params.DestinationSerial == params.CardSerial {
		return jobutil.Job{}, ErrDestinationIsCard
	}
	if _, err := vfs.FilesFS(params.Registry, params.DestinationSerial); err != nil {
		return jobutil.Job{}, ErrDestinationNotFound
	}
	dest := accessutil.Canonical(params.DestinationPath)
	if dest == "" || dest == "." {
		dest = DefaultFolder
	}
	if !params.Access.Check(params.DestinationSerial, dest, accessutil.Write).Allowed {
		return jobutil.Job{}, ErrDestinationForbidden
	}
	jobs, err := imports(ctx, params.Queue)
	if err != nil {
		return jobutil.Job{}, err
	}
	if _, running := activeImport(jobs, params.CardSerial); running {
		return jobutil.Job{}, ErrImportRunning
	}

	name := params.CardSerial
	if info, err := card.Stat(ctx, ""); err == nil && info.DeviceName != "" {
		name = info.DeviceName
	}
	queued, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind: Kind,
		Name: "Import photos from " + name,
		Params: JobParams{
			Serial:      params.DestinationSerial,
			RelPath:     dest,
			CardSerial:  params.CardSerial,
			CardName:    name,
			Fingerprint: scan.Fingerprint,
			Eject:       params.Eject,
		},
		UserID: params.Access.Principal().UserID,
	})
	if err != nil {
		return jobutil.Job{}, fmt.Errorf("queue the import: %w", err)
	}
	return queued.Job, nil
}

// dayFolder is the folder under the destination a file taken at t goes in,
// "2026/2026-12-12", by the date on the Quark's clock. An EXIF date with no
// zone was read in that zone, so it keeps the day the camera wrote.
func dayFolder(t time.Time) string {
	local := t.Local()
	return path.Join(local.Format("2006"), local.Format("2006-01-02"))
}
