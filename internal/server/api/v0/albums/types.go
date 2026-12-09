package v0_albums

import (
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/autoaddutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// AlbumJSON is the JSON representation of a photo album.
type AlbumJSON struct {
	ID        int64   `json:"id"`
	Name      string  `json:"name"`
	ParentID  *int64  `json:"parentId"`
	SmartType *string `json:"smartType,omitempty"`
	// Rules are a rule-based collection's (#3570), absent for an ordinary
	// album. A collection's photos are the library's photos its rules keep,
	// less the ones the account took out of it.
	Rules *collectionutil.Rules `json:"rules,omitempty"`
	// AutoAdd is an ordinary album's auto-add rule (#3568), absent when it
	// has none. AutoAddPaused is true while the rule is kept but adds
	// nothing.
	AutoAdd       *autoaddutil.Rule `json:"autoAdd,omitempty"`
	AutoAddPaused bool              `json:"autoAddPaused,omitempty"`
	CreatedAt     string            `json:"createdAt"`
	UpdatedAt     string            `json:"updatedAt"`
	ItemCount     int64             `json:"itemCount"`
	Children      []AlbumJSON       `json:"children,omitempty"`
}

// AlbumItemJSON is the JSON representation of a photo inside an album.
type AlbumItemJSON struct {
	ID           int64  `json:"id"`
	AlbumID      int64  `json:"albumId"`
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	AddedAt      string `json:"addedAt"`
	// TakenAt is the photo's EXIF capture date, sent under sort=taken when
	// it is known (#2592).
	TakenAt string `json:"takenAt,omitempty"`
	// StackID names the RAW+JPEG pair or burst among the album's items the
	// photo belongs to, sent under stacks=true (#4184).
	StackID string `json:"stackId,omitempty"`
	// StackKind is raw or burst, beside StackID.
	StackKind string `json:"stackKind,omitempty"`
	// AutoAdded is true for a photo the album's auto-add rule put in it
	// (#3568). The items carrying it are the rule's log.
	AutoAdded bool `json:"autoAdded,omitempty"`
}

type addPhotoRequest struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

type router struct{}

func (r *router) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		listAlbumsRoute,
		getAlbumRoute,
		createAlbumRoute,
		renameAlbumRoute,
		moveAlbumRoute,
		deleteAlbumRoute,
		listAlbumItemsRoute,
		addPhotoToAlbumRoute,
		removePhotoFromAlbumRoute,
		exportAlbumsRoute,
		getAlbumExportRoute,
		setAlbumRulesRoute,
		listAlbumExclusionsRoute,
		restoreAlbumExclusionRoute,
		convertAlbumRoute,
		setAlbumAutoAddRoute,
		removeAlbumAutoAddRoute,
	}
}

type createAlbumRequest struct {
	// Name is required but for a preset.
	Name     string `json:"name"`
	ParentID *int64 `json:"parentId"`
	// Rules make the album a rule-based collection (#3570).
	Rules *collectionutil.Rules `json:"rules"`
	// Preset starts a collection from a preset, screenshots or documents.
	Preset string `json:"preset" enums:"screenshots,documents"`
}

// setAutoAddRequest is an album's auto-add rule, and whether it is paused.
type setAutoAddRequest struct {
	autoaddutil.Rule
	Paused bool `json:"paused"`
}

// AlbumExclusionJSON is a photo taken out of a collection, or out of an album
// that fills itself, by hand.
type AlbumExclusionJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	ExcludedAt   string `json:"excludedAt"`
}

type moveAlbumRequest struct {
	ParentID *int64 `json:"parentId"`
}

type renameAlbumRequest struct {
	Name string `json:"name" binding:"required"`
}

// exportAlbumsRequest asks for an export of albums, or of the whole library,
// into a folder.
type exportAlbumsRequest struct {
	// AlbumIDs are the caller's albums to export, each with its sub-albums.
	AlbumIDs []int64 `json:"albumIds"`
	// Library exports every album and every photo in none, and ignores
	// AlbumIDs.
	Library bool `json:"library"`
	// DeviceSerial and Folder are the folder the export folder is made in;
	// "" is the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	Folder       string `json:"folder"`
}

// AlbumExportJSON is a queued export: its job and the folder it fills.
type AlbumExportJSON struct {
	JobID        int64  `json:"jobId"`
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// AlbumExportSummaryJSON is what an export has done, from its manifest.
type AlbumExportSummaryJSON struct {
	JobID int64 `json:"jobId"`
	// Status is the job's: pending, running, completed, failed or canceled.
	// A failed export with Copied above zero is a partial one.
	Status       string `json:"status" enums:"pending,running,completed,failed,canceled"`
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// Copied counts the files copied.
	Copied int `json:"copied"`
	// Failures names the photos not copied, at most 500; MoreFailures counts
	// the rest.
	Failures     []albumexportutil.Failure `json:"failures"`
	MoreFailures int                       `json:"moreFailures"`
}
