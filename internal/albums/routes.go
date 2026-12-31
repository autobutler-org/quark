package albums

import (
	"context"
	"database/sql"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log"
	"math"
	"net/http"
	"time"
)

// Deps holds the dependencies for the /api/v1/albums router and the public
// /u/:token guest upload routes.
type Deps struct {
	AuthRateLimiter        *ratelimitutil.Limiter
	BeginDirectUpload      func() func()
	Database               *db.DatabaseSqlc
	EventBus               *eventbus.Bus
	FileIndex              *indexutil.FileIndex
	GuestUploadRateLimiter *ratelimitutil.Limiter
	JobQueue               *jobutil.Queue
	// MaxGuestFileBytes overrides DefaultMaxGuestFileBytes when positive (for tests).
	MaxGuestFileBytes int64
	// Now overrides time.Now in tests. Nil uses time.Now().UTC().
	Now          func() time.Time
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
	// guestSpace is shared by every guest upload; [RegisterGuestUploads] sets it.
	guestSpace *guestSpace
}

func (d Deps) now() time.Time {
	if d.Now != nil {
		return d.Now().UTC()
	}
	return time.Now().UTC()
}

func (d Deps) maxGuestFileBytes() int64 {
	if d.MaxGuestFileBytes > 0 {
		return d.MaxGuestFileBytes
	}
	return DefaultMaxGuestFileBytes
}

// NewRouter returns the router for /api/v1/albums.
func NewRouter(deps Deps) serverutil.Router {
	if deps.PhotoUnlocks == nil {
		deps.PhotoUnlocks = visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /albums": {
		Summary:     "List all photo albums",
		Description: "Returns the caller's own photo albums together with any albums other active household accounts have shared with the caller (#1952), creating the caller's Favorites album on first use and their To-Do collection (smartType todo, #978) once a photo has reached them by a phone backup or a Google Photos import. Admins see only their own albums and albums explicitly shared with them (#3437). Use ?tree=true to return owned albums as a nested tree with shared-with-me albums appended at the top level.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "tree", In: "query", Type: "boolean", Description: "Return as nested tree (default false)"},
		},
		Response: []AlbumJSON{},
		Errors:   []int{500},
	},
	"POST /albums": {
		Summary:         "Create a photo album or a rule-based collection",
		Description:     "Creates a photo album owned by the caller, optionally nested under one of the caller's albums. The name cannot contain / and must be unique among its siblings ignoring case; the caller's root albums, their Favorites album included, are siblings of each other. With rules, the album is a rule-based collection (#3570): its photos are the library's photos the rules keep, worked out each time it is listed, and no file is copied or moved. With preset (screenshots or documents) it is a collection started from that preset's name and rules, and name and rules are ignored; starting a preset the caller already has answers 200 with that collection.",
		Tags:            []string{"albums"},
		Request:         createAlbumRequest{},
		RequestRequired: true,
		RequestDesc:     "Album name and optional parent ID, rules or preset",
		ResponseDesc:    "The preset the caller had already started",
		Response:        AlbumJSON{},
		Responses: []serverutil.ResponseSpec{
			{Status: 201, Body: AlbumJSON{}},
		},
		Errors: []int{400, 403, 409, 500},
	},
	"POST /albums/exports": {
		Summary:         "Export albums, or the photo library, as copied files",
		Description:     "Queues a photo-export job that copies the caller's chosen albums, or their whole photo library, into a new folder inside the folder given: each album becomes a folder of real copies, a photo in several albums is copied into each, and a manifest.csv names every copy's original, capture date and albums (#3501). The library, its folders and the albums are left untouched. The new folder is named after the album, or after the library, and never replaces one already there.",
		Tags:            []string{"albums"},
		Request:         exportAlbumsRequest{},
		RequestRequired: true,
		RequestDesc:     "Albums to export, or library, and the folder to export into",
		ResponseStatus:  202,
		Response:        AlbumExportJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /albums/exports/{jobId}": {
		Summary:     "Summarize a photo export",
		Description: "Reports what a photo-export job has copied, read from its manifest, and names the photos it could not copy, so a partial export lists its failures (#3501). An export that has not written its manifest yet reports none of either.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "jobId", In: "path", Type: "integer", Required: true, Description: "The export's job ID"},
		},
		Response: AlbumExportSummaryJSON{},
		Errors:   []int{400, 404, 500},
	},
	"DELETE /albums/{id}": {
		Summary:     "Delete a photo album",
		Description: "Deletes one of the caller's albums and all its children (cascades). Does not delete photos from disk. Favorites and the To-Do collection answer 403.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{400, 403, 404, 500},
	},
	"GET /albums/{id}": {
		Summary:     "Get a photo album by ID",
		Description: "Returns one of the caller's own albums (with direct children) or an album shared with the caller (#1952, with ownerUsername and shareRole). Non-members, including admins, get 404.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: AlbumJSON{},
		Errors:   []int{400, 404, 500},
	},
	"DELETE /albums/{id}/auto-add": {
		Summary:     "Remove an album's auto-add rule",
		Description: "Removes the auto-add rule from one of the caller's albums (#3568). Every photo it added stays in the album. Removing a rule the album does not have changes nothing.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: AlbumJSON{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /albums/{id}/auto-add": {
		Summary:     "Set an album's auto-add rule",
		Description: "Gives one of the caller's ordinary albums an auto-add rule (#3568), replaces it, or pauses it. Photos taken in the date range, in one of the folders, and carrying one of the caller's own tags named in tags (matched ignoring case; another account's tags never match), the parts that are set, are put in the album as items marked autoAdded, now and as they arrive, when the caller can open them and keeps them in their library. No file is copied or moved, nothing is read from what a picture shows, a photo whose tag is later taken off stays, and a photo taken out of the album is not put back.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         setAutoAddRequest{},
		RequestRequired: true,
		RequestDesc:     "The rule, and whether it is paused",
		Response:        AlbumJSON{},
		Errors:          []int{400, 404, 500},
	},
	"POST /albums/{id}/convert": {
		Summary:     "Convert a collection into an ordinary album",
		Description: "Makes one of the caller's rule-based collections (#3570) an ordinary album holding, as album items, the photos it holds now that the caller can open. Its rules and the photos taken out of it are dropped, and photos added later that the rules would have kept stay out. No file is copied or moved. The To-Do collection (#978) answers 403.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: AlbumJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
	"DELETE /albums/{id}/exclusions": {
		Summary:     "Put a photo back in a collection",
		Description: "Undoes taking a photo out of one of the caller's rule-based collections (#3570): the photo is in it again while its rules keep it. For an album that fills itself (#3568), its auto-add rule puts the photo back at once when it matches. A photo that was not taken out changes nothing.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         addPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "Photo reference",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 404, 500},
	},
	"GET /albums/{id}/exclusions": {
		Summary:     "List the photos taken out of a collection",
		Description: "Returns the photos the caller took out of one of their rule-based collections (#3570), or out of an album that fills itself (#3568), most recent first, that they can still open. An album's auto-add rule never puts these back.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: []AlbumExclusionJSON{},
		Errors:   []int{400, 404, 500},
	},
	"DELETE /albums/{id}/items": {
		Summary:     "Remove a photo from an album",
		Description: "Removes the album membership pointer. Does not delete the photo from disk. In a rule-based collection (#3570) it takes the photo out of the collection whatever its rules say, until DELETE /albums/{id}/exclusions puts it back. In an album that fills itself (#3568) it also keeps the auto-add rule from putting the photo back.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         addPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "Photo reference",
		ResponseStatus:  204,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /albums/{id}/items": {
		Summary:     "List photos in an album",
		Description: "Returns the photo items (pointers) the caller can read in an album they own or that has been shared with them (#1952). Sharing an album grants view access to the non-private photos in that album; non-members, including admins, get 404. A rule-based collection (#3570) answers the library photos its rules keep, videos included, less the ones taken out of it; such an item has id 0 and the file's modification time as addedAt. q keeps the items whose file name, caption or one of the caller's own tags contains that text, ignoring case; tag keeps the ones that carry every listed tag of the caller's own, and favorite=true the caller's favorites. Each applies after the access check and before sorting.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
			{Name: "sort", In: "query", Description: "Sort field: added (date added), taken (date taken), name, or custom, the order the account dragged an ordinary album's photos into, with photos added since at the end (default added)"},
			{Name: "order", In: "query", Description: "Sort order: asc or desc (default desc). custom ignores it"},
			{Name: "stacks", In: "query", Type: "boolean", Description: "Mark the RAW+JPEG pairs and bursts among the album's items and list each one's members together (default false)"},
			{Name: "q", In: "query", Description: "Text to keep the items whose file name, caption or tag of the caller's contains, ignoring case. Blank lists every item"},
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Description: "Keep the items carrying every one of these tags of the caller's; repeat it for more than one"},
			{Name: "favorite", In: "query", Type: "boolean", Description: "Keep only the caller's favorites (default false)"},
		},
		Response: []AlbumItemJSON{},
		Errors:   []int{400, 404, 500},
	},
	"POST /albums/{id}/items": {
		Summary:     "Add a photo to an album",
		Description: "Adds a photo (by device serial + relative path) to an album the caller owns or is a contributor on (#1952). Viewers get 403 and non-members get 404. Idempotent: a photo already in the album answers 200 rather than 201, so the client can say nothing changed. Needs read access on the photo.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         addPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "Photo reference",
		ResponseDesc:    "Already in the album",
		Response:        AlbumItemJSON{},
		Responses: []serverutil.ResponseSpec{
			{Status: 201, Description: "Added", Body: AlbumItemJSON{}},
		},
		Errors: []int{400, 403, 404, 500},
	},
	"PATCH /albums/{id}/move": {
		Summary:     "Move a photo album to a new parent",
		Description: "Changes the parent of one of the caller's albums. Pass null parentId to move to root. The new parent must be the caller's own and must not already hold an album with the same name ignoring case; the caller's root albums, their Favorites album included, are siblings of each other. Favorites and the To-Do collection (#978) answer 403.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         moveAlbumRequest{},
		RequestRequired: true,
		RequestDesc:     "New parent ID (null for root)",
		Response:        AlbumJSON{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"PATCH /albums/{id}/rename": {
		Summary:     "Rename a photo album",
		Description: "Updates the name of one of the caller's albums. The name cannot contain / and must be unique among the album's siblings ignoring case; changing only the case of the album's own name is allowed. Favorites and the To-Do collection (#978) answer 403.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         renameAlbumRequest{},
		RequestRequired: true,
		RequestDesc:     "New album name",
		Response:        AlbumJSON{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"PUT /albums/{id}/rules": {
		Summary:     "Replace a collection's rules",
		Description: "Replaces the rules of one of the caller's rule-based collections (#3570). The collection's photos follow the new rules the next time it is listed; no file is copied or moved.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         Rules{},
		RequestRequired: true,
		RequestDesc:     "The collection's rules",
		Response:        AlbumJSON{},
		Errors:          []int{400, 404, 500},
	},
	"PUT /albums/{id}/cover": {
		Summary:     "Choose an album's cover photo",
		Description: "Makes one of the album's photos its cover (#4194), which the album shows everywhere in place of the photo added last. The cover follows the photo when it moves; when it is deleted or taken out of the album, the photo added last is the cover again. Favorites, the inbox and collections have no cover choice.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         addPhotoRequest{},
		RequestRequired: true,
		RequestDesc:     "The photo to make the cover",
		Response:        AlbumJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"PUT /albums/{id}/order": {
		Summary:     "Put an album's photos in a custom order",
		Description: "Saves the order the account dragged the album's photos into (#4194), which GET /albums/{id}/items answers under sort=custom. The items named take the order given, in the places they held between them; an item left out, or one the caller cannot see, keeps its place. A photo added later goes at the end. Favorites, the inbox and collections have no custom order.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         reorderAlbumRequest{},
		RequestRequired: true,
		RequestDesc:     "Album item ids in the order wanted",
		ResponseStatus:  204,
		ResponseDesc:    "Saved",
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /albums/{id}/shares": {
		Summary:     "List who a photo album is shared with",
		Description: "Returns every household account the album is shared with and their role (viewer or contributor) (#1952). Only the album owner may view shares; recipients get 403 and non-members (including admins) get 404. System albums and collections answer 403.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: AlbumSharesResponse{},
		Errors:   []int{400, 403, 404, 500},
	},
	"PUT /albums/{id}/shares": {
		Summary:     "Share a photo album with a household account",
		Description: "Shares an ordinary photo album with an active household account or updates their role (#1952). Defaults to viewer (view-only) when role is omitted; contributor lets them also add and remove photos. Sharing grants view access to every non-private photo in the album without exposing the rest of its folders. Only the album owner may share; recipients get 403 and non-members get 404. Publishes albums_changed to the album's audience.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         setAlbumShareRequest{},
		RequestRequired: true,
		RequestDesc:     "Household account ID and optional role (viewer or contributor)",
		Response:        AlbumSharesResponse{},
		Errors:          []int{400, 403, 404, 500},
	},
	"DELETE /albums/{id}/shares/{userId}": {
		Summary:     "Stop sharing a photo album with a household account",
		Description: "Removes one household account's access to the album and immediately revokes album-derived view access to its photos (#1952). Only the album owner may unshare; recipients get 403 and non-members get 404. Publishes albums_changed to the album's audience including the removed account.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account ID to stop sharing with"},
		},
		Response: AlbumSharesResponse{},
		Errors:   []int{400, 403, 404, 500},
	},
	"GET /albums/{id}/guest-upload-links": {
		Summary:     "List guest upload links for a photo album",
		Description: "Returns every expiring write-only guest upload link on an ordinary album owned by the caller (#4183), newest first, together with the default folder path and per-guest upload counts. Only the album owner may list links; recipients, system albums, and collections get 403, and non-members (including admins) get 404.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: GuestUploadLinksResponse{},
		Errors:   []int{400, 403, 404, 500},
	},
	"POST /albums/{id}/guest-upload-links": {
		Summary:     "Create a guest upload link for a photo album",
		Description: "Creates an expiring write-only guest upload link for one ordinary photo album owned by the caller (#4183), served without sign-in at /u/<token>. Reuses the share_links expiry default (7 days when expiresInSeconds is omitted; 0 for never). Guests can only upload photos and videos into the chosen album folder and can never list, view, or delete anything. Publishes share_links_changed.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Request:         createGuestUploadLinkRequest{},
		RequestRequired: true,
		RequestDesc:     "Optional album folder, expiry duration, and per-link photo/size caps",
		ResponseStatus:  201,
		Response:        GuestUploadLinkJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"PATCH /albums/{id}/guest-upload-links/{linkId}": {
		Summary:     "Change or extend a guest upload link's expiry",
		Description: "Sets a new expiry on an existing album guest upload link, including reviving an expired link before cleanup removes it (#4183). Pass positive expiresInSeconds for a new deadline from now, or 0 for never expires. Only the album owner may update the link. Publishes share_links_changed.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
			{Name: "linkId", In: "path", Type: "integer", Required: true, Description: "Guest upload link ID"},
		},
		Request:         updateGuestUploadLinkRequest{},
		RequestRequired: true,
		RequestDesc:     "The new expiry duration in seconds (0 for never)",
		Response:        GuestUploadLinkJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"DELETE /albums/{id}/guest-upload-links/{linkId}": {
		Summary:     "Revoke a guest upload link",
		Description: "Deletes an album guest upload link immediately so it stops accepting uploads at once (#4183). Photos already added stay in the album and folder. Only the album owner may revoke the link. Publishes share_links_changed.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
			{Name: "linkId", In: "path", Type: "integer", Required: true, Description: "Guest upload link ID"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 403, 404, 500},
	},
}

// AlbumJSON is the JSON representation of a photo album.
type AlbumJSON struct {
	ID        int64   `json:"id"`
	Name      string  `json:"name"`
	ParentID  *int64  `json:"parentId"`
	SmartType *string `json:"smartType,omitempty"`
	// Rules are a rule-based collection's (#3570), absent for an ordinary
	// album. A collection's photos are the library's photos its rules keep,
	// less the ones the account took out of it.
	Rules *Rules `json:"rules,omitempty"`
	// AutoAdd is an ordinary album's auto-add rule (#3568), absent when it
	// has none. AutoAddPaused is true while the rule is kept but adds
	// nothing.
	AutoAdd       *Rule  `json:"autoAdd,omitempty"`
	AutoAddPaused bool   `json:"autoAddPaused,omitempty"`
	CreatedAt     string `json:"createdAt"`
	UpdatedAt     string `json:"updatedAt"`
	ItemCount     int64  `json:"itemCount"`
	// Cover is the photo the album shows as its cover (#4194): the one the
	// account chose while the album holds it, else the photo added last.
	// Absent for an album with no photo the caller can read, and for a
	// collection.
	Cover    *AlbumCoverJSON `json:"cover,omitempty"`
	Children []AlbumJSON     `json:"children,omitempty"`
	// OwnerUsername is the username of the person who shared this album with
	// the caller (#1952). Absent on the caller's own albums.
	OwnerUsername string `json:"ownerUsername,omitempty"`
	// ShareRole is "viewer" or "contributor" for an album shared with the
	// caller (#1952). Absent on the caller's own albums.
	ShareRole string `json:"shareRole,omitempty" enum:"viewer,contributor"`
	// SharedWithCount is how many household accounts an owned album is
	// currently shared with (#1952). Omitted when zero or on shared-with-me albums.
	SharedWithCount int64 `json:"sharedWithCount,omitempty"`
}

// AlbumCoverJSON names an album's cover photo, which a client draws through
// the photo thumbnail endpoint.
type AlbumCoverJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// albumSummary is what countItems works out about an album for its JSON.
type albumSummary struct {
	count int64
	cover *AlbumCoverJSON
}

// reorderAlbumRequest is an album's photos in the custom order wanted.
type reorderAlbumRequest struct {
	// ItemIDs are album item ids, each once, in the order wanted. Usually
	// every item the album shows; one left out keeps its place.
	ItemIDs []int64 `json:"itemIds" binding:"required"`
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
	// AddedByGuest is true when the photo was uploaded through a write-only
	// guest upload link (#4183), shown as "Added by a guest".
	AddedByGuest bool `json:"addedByGuest,omitempty"`
	// GuestName is the optional display name the guest typed when uploading.
	GuestName string `json:"guestName,omitempty"`
}

type addPhotoRequest struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return append(serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/albums", r.listAlbums, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/albums/:id", r.getAlbum),
		serverutil.ApiRoute("POST", "/albums", r.createAlbum),
		serverutil.ApiRoute("PATCH", "/albums/:id/rename", r.renameAlbum),
		serverutil.ApiRoute("PATCH", "/albums/:id/move", r.moveAlbum),
		serverutil.ApiRoute("DELETE", "/albums/:id", r.deleteAlbum),
		serverutil.ApiRoute("GET", "/albums/:id/items", r.listAlbumItems, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("POST", "/albums/:id/items", r.addPhotoToAlbum),
		serverutil.ApiRoute("DELETE", "/albums/:id/items", r.removePhotoFromAlbum),
		serverutil.ApiRoute("POST", "/albums/exports", r.exportAlbums),
		serverutil.ApiRoute("GET", "/albums/exports/:jobId", r.getAlbumExport),
		serverutil.ApiRoute("PUT", "/albums/:id/rules", r.setAlbumRules),
		serverutil.ApiRoute("GET", "/albums/:id/exclusions", r.listAlbumExclusions),
		serverutil.ApiRoute("DELETE", "/albums/:id/exclusions", r.restoreAlbumExclusion),
		serverutil.ApiRoute("POST", "/albums/:id/convert", r.convertAlbum),
		serverutil.ApiRoute("PUT", "/albums/:id/auto-add", r.setAlbumAutoAdd),
		serverutil.ApiRoute("DELETE", "/albums/:id/auto-add", r.removeAlbumAutoAdd),
		serverutil.ApiRoute("PUT", "/albums/:id/cover", r.setAlbumCover),
		serverutil.ApiRoute("PUT", "/albums/:id/order", r.reorderAlbum),
		serverutil.ApiRoute("GET", "/albums/:id/shares", r.listAlbumShares),
		serverutil.ApiRoute("PUT", "/albums/:id/shares", r.setAlbumShare),
		serverutil.ApiRoute("DELETE", "/albums/:id/shares/:userId", r.revokeAlbumShare),
		serverutil.ApiRoute("GET", "/albums/:id/guest-upload-links", r.listGuestUploadLinks),
		serverutil.ApiRoute("POST", "/albums/:id/guest-upload-links", r.createGuestUploadLink),
		serverutil.ApiRoute("PATCH", "/albums/:id/guest-upload-links/:linkId", r.updateGuestUploadLink),
		serverutil.ApiRoute("DELETE", "/albums/:id/guest-upload-links/:linkId", r.deleteGuestUploadLink),
	}, routeOps), r.photoCommentRoutes()...)
}

type setAlbumShareRequest struct {
	UserID int64  `json:"userId" binding:"required"`
	Role   string `json:"role,omitempty" enum:"viewer,contributor"`
}

type createAlbumRequest struct {
	// Name is required but for a preset.
	Name     string `json:"name"`
	ParentID *int64 `json:"parentId"`
	// Rules make the album a rule-based collection (#3570).
	Rules *Rules `json:"rules"`
	// Preset starts a collection from a preset, screenshots or documents.
	Preset string `json:"preset" enum:"screenshots,documents"`
}

// setAutoAddRequest is an album's auto-add rule, and whether it is paused.
type setAutoAddRequest struct {
	Rule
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
	Status       string `json:"status" enum:"pending,running,completed,failed,canceled"`
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// Copied counts the files copied.
	Copied int `json:"copied"`
	// Failures names the photos not copied, at most 500; MoreFailures counts
	// the rest.
	Failures     []Failure `json:"failures"`
	MoreFailures int       `json:"moreFailures"`
}

// albumWriteError maps sql.ErrNoRows to 404 and delegates domain HTTP errors
// to serverutil.ErrorResponse.
func albumWriteError(err error) *serverutil.Response {
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.NotFound(errAlbumNotFound)
	}
	return serverutil.ErrorResponse(err)
}

// toAlbumJSON converts an album row plus its item count and cover for a
// response. A collection whose stored rules cannot be read still says it is one, with no
// rules, so the app never offers to put photos in it by hand.
func toAlbumJSON(album db.PhotoAlbum, summary albumSummary) AlbumJSON {
	var parentID *int64
	if album.ParentID.Valid {
		parentID = &album.ParentID.Int64
	}
	rules, err := Decode(album.Rules)
	if err != nil {
		log.Printf("[albums] album %d: %v", album.ID, err)
		rules = &Rules{}
	}
	autoAdd, err := DecodeAutoAdd(album.AutoAdd)
	if err != nil {
		log.Printf("[albums] album %d: %v", album.ID, err)
		autoAdd = &Rule{}
	}
	return AlbumJSON{
		AutoAdd:       autoAdd,
		AutoAddPaused: album.AutoAddPaused,
		ID:            album.ID,
		Name:          album.Name,
		ParentID:      parentID,
		SmartType:     sqlutil.NullStringPtr(album.SmartType),
		Rules:         rules,
		CreatedAt:     sqlutil.FormatTime(album.CreatedAt),
		UpdatedAt:     sqlutil.FormatTime(album.UpdatedAt),
		ItemCount:     summary.count,
		Cover:         summary.cover,
	}
}

// countItems counts the album's items the caller can read and has not put
// in their private collection (#1904, #3499), or a collection's photos
// (#3570), and finds an ordinary album's cover among them (#4194). A failed
// count reads as zero with no cover, as the unfiltered count always has.
func (r *router) countItems(c *gin.Context, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum) albumSummary {
	return r.countItemsWith(c, access, view, album, false, nil)
}

func (r *router) countItemsWith(
	c *gin.Context,
	access accessutil.Access,
	view visibilityutil.View,
	album db.PhotoAlbum,
	shared bool,
	exclude func(serial, relPath string) bool,
) albumSummary {
	if album.Rules.Valid {
		listed, err := List(r.collectionListParams(c, access, view, album))
		if err != nil {
			_ = c.Error(err)
		}
		return albumSummary{count: int64(listed.Total)}
	}
	count, cover, _ := CountItems(c.Request.Context(), CountItemsParams{
		Queries:     r.deps.Database.Queries,
		Access:      access,
		AlbumID:     album.ID,
		CoverItemID: album.CoverItemID,
		Visibility:  view,
		Shared:      shared,
		Exclude:     exclude,
	})
	summary := albumSummary{count: count}
	if cover != nil {
		summary.cover = &AlbumCoverJSON{DeviceSerial: cover.DeviceSerial, RelPath: cover.RelPath}
	}
	return summary
}

// parseItemSort reads an album item listing's sort parameter: an album's own
// custom order (#4194), or one the library also sorts by.
func parseItemSort(raw string) string {
	if raw == SortCustom {
		return raw
	}
	return photos.ParseSort(raw)
}

// collectionListParams lists a collection for the caller, sorted and paged
// as the request asks; Limit is left at zero, which counts without listing.
func (r *router) collectionListParams(c *gin.Context, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum) ListParams {
	return ListParams{
		Ctx:        c.Request.Context(),
		Queries:    r.deps.Database.Queries,
		Registry:   r.deps.VFSRegistry,
		Index:      r.deps.FileIndex,
		Access:     access,
		Visibility: view,
		Album:      album,
		Sort:       photos.ParseSort(c.Query("sort")),
		Order:      photos.ParseOrder(c.Query("order")),
		Stacks:     c.Query("stacks") == "true",
	}
}

// errSystemAlbum is why a system album (Favorites) refuses a user edit. Its
// contents follow photo_favorites, which only favoritesutil writes.
var errSystemAlbum = errors.New("system albums cannot be changed")

// forbidSystemAlbum answers 403 for a system album and nil for a user one. A
// collection started from a preset is the account's to rename, move and
// delete, so only an album without rules counts.
func forbidSystemAlbum(album db.PhotoAlbum) *serverutil.Response {
	if !album.SmartType.Valid || album.Rules.Valid {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errSystemAlbum)
}

// errCollectionPicked is why a collection refuses a photo, or a sub-album,
// put in it by hand: its rules choose what it holds (#3570).
var errCollectionPicked = errors.New("a collection's photos follow its rules")

// forbidPicking answers 403 for an album the account cannot put things in by
// hand, a system album or a collection, and nil for an ordinary one.
func forbidPicking(album db.PhotoAlbum) *serverutil.Response {
	if album.Rules.Valid {
		return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errCollectionPicked)
	}
	return forbidSystemAlbum(album)
}

// errAlbumNotFound is what a caller hears about an album that does not exist
// or belongs to another account (#1912).
var errAlbumNotFound = errors.New("album not found")

// loadAlbumAccess resolves the caller's role on album id and enforces minRole:
// non-members (including admins) get 404, members below minRole get 403 (#1952).
func loadAlbumAccess(ctx context.Context, q db.Querier, userID, id int64, minRole AlbumRole) (AlbumAccess, *serverutil.Response) {
	acc, err := ResolveAlbumAccess(ctx, q, userID, id)
	if err != nil {
		return AlbumAccess{}, serverutil.InternalServerError(err)
	}
	if acc.Role == RoleNone {
		return AlbumAccess{}, serverutil.NotFound(errAlbumNotFound)
	}
	if acc.Role < minRole {
		return AlbumAccess{}, serverutil.Forbidden(ErrAlbumReadOnly)
	}
	return acc, nil
}

// loadAlbum loads an album owned by userID: non-members get 404 and recipients
// get 403 (#1952).
func loadAlbum(ctx context.Context, q db.Querier, userID, id int64) (db.PhotoAlbum, *serverutil.Response) {
	acc, resp := loadAlbumAccess(ctx, q, userID, id, RoleOwner)
	if resp != nil {
		return db.PhotoAlbum{}, resp
	}
	return acc.Album, nil
}

// loadExcluding loads the caller's album that keeps a list of photos taken
// out of it by hand: a rule-based collection, or an album that fills itself
// (#3568). Any other album, missing or another account's, answers 404.
func (r *router) loadExcluding(c *gin.Context, id int64) (db.PhotoAlbum, *serverutil.Response) {
	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, apiutil.OptionalCallerID(c), id)
	if resp == nil && !album.Rules.Valid && !album.AutoAdd.Valid {
		resp = serverutil.NotFound(ErrNotCollection)
	}
	return album, resp
}

// loadCollection loads the caller's rule-based collection. A missing album,
// another account's, or an ordinary album answers 404.
func (r *router) loadCollection(c *gin.Context, id int64) (db.PhotoAlbum, *serverutil.Response) {
	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, apiutil.OptionalCallerID(c), id)
	if resp == nil && !album.Rules.Valid {
		resp = serverutil.NotFound(ErrNotCollection)
	}
	return album, resp
}

// errToDoAlbum is why the To-Do collection refuses a rename, a move, a
// delete or a conversion (#978): Quark keeps it, and only its rules and the
// photos taken out of it are the account's.
var errToDoAlbum = errors.New("the To-Do album cannot be renamed, moved, deleted or converted")

// forbidToDo answers 403 for the To-Do collection and nil for any other.
func forbidToDo(album db.PhotoAlbum) *serverutil.Response {
	if !IsToDo(album) {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(errToDoAlbum)
}

// rejectSystemAlbum loads the caller's album and applies forbidSystemAlbum,
// and forbidToDo for the rename, move and delete that call it. A missing
// album, or another account's, answers 404.
func rejectSystemAlbum(ctx context.Context, q db.Querier, userID, id int64) *serverutil.Response {
	album, resp := loadAlbum(ctx, q, userID, id)
	if resp != nil {
		return resp
	}
	if resp := forbidToDo(album); resp != nil {
		return resp
	}
	return forbidSystemAlbum(album)
}

// buildTree converts a flat album list into a nested tree.
// Uses a child-index map to avoid value-copy aliasing issues when building
// multi-level hierarchies.
func buildTree(albums []AlbumJSON) []AlbumJSON {
	// Map album ID → its children IDs.
	childIDs := make(map[int64][]int64, len(albums))
	byID := make(map[int64]AlbumJSON, len(albums))
	for _, a := range albums {
		byID[a.ID] = a
	}
	for _, a := range albums {
		if a.ParentID != nil {
			childIDs[*a.ParentID] = append(childIDs[*a.ParentID], a.ID)
		}
	}

	// build recursively populates Children before returning a copy.
	var build func(id int64) AlbumJSON
	build = func(id int64) AlbumJSON {
		a := byID[id]
		for _, cid := range childIDs[id] {
			a.Children = append(a.Children, build(cid))
		}
		return a
	}

	roots := []AlbumJSON{}
	for _, a := range albums {
		if a.ParentID == nil {
			roots = append(roots, build(a.ID))
		}
	}
	return roots
}

// takenAt formats an item's capture date the way AddedAt is formatted, or
// returns "" when the listing has none for it.
func takenAt(dates map[int64]time.Time, id int64) string {
	t, ok := dates[id]
	if !ok {
		return ""
	}
	return sqlutil.FormatTime(t)
}

// inAlbum reports whether the album already holds the photo at relPath on
// serial, so a repeated add can answer that nothing changed (#3361).
func inAlbum(q db.Querier, album db.PhotoAlbum, serial, relPath string) (bool, error) {
	_, err := q.GetAlbumItem(context.Background(), db.GetAlbumItemParams{
		AlbumID:      album.ID,
		DeviceSerial: serial,
		RelPath:      relPath,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return true, nil
}

// errExportNotFound is what a caller hears about an export job that does not
// exist, is not an export, or is not theirs to see.
var errExportNotFound = errors.New("export not found")

// listCollectionItems answers GET /albums/{id}/items for a collection: its
// photos, worked out now, in the album item shape. An item has no row, so its
// id is 0 and its addedAt is when the file arrived.
func (r *router) listCollectionItems(c *gin.Context, access accessutil.Access, view visibilityutil.View, album db.PhotoAlbum, keep func(serial, relPath string) bool) *serverutil.Response {
	params := r.collectionListParams(c, access, view, album)
	params.Limit = math.MaxInt
	params.Query = c.Query("q")
	params.Keep = keep
	listed, err := List(params)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result := make([]AlbumItemJSON, 0, len(listed.Photos))
	for _, photo := range listed.Photos {
		item := AlbumItemJSON{
			AlbumID:      album.ID,
			DeviceSerial: photo.Serial,
			RelPath:      photo.RelPath,
			AddedAt:      sqlutil.FormatTime(time.Unix(photo.MTime, 0)),
			StackID:      photo.StackID,
			StackKind:    photo.StackKind,
		}
		if photo.TakenAt != 0 {
			item.TakenAt = sqlutil.FormatTime(time.Unix(photo.TakenAt, 0))
		}
		result = append(result, item)
	}
	return serverutil.Ok().WithData(result)
}

// fillNow runs the auto-add rule of album id, so the caller sees it filled.
// A run that fails is recorded on the request and left for the watcher's next
// run.
func (r *router) fillNow(c *gin.Context, id int64) {
	if _, err := Fill(FillParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		Storage:  r.deps.Storage,
		Registry: r.deps.VFSRegistry,
		Index:    r.deps.FileIndex,
		AlbumID:  id,
	}); err != nil {
		_ = c.Error(err)
	}
}

// writeAutoAdd sets, pauses or (with a nil rule) removes the auto-add rule of
// the caller's album id, runs it at once so the album answers filled, and
// answers the album.
func (r *router) writeAutoAdd(c *gin.Context, id int64, rule *Rule, paused bool) *serverutil.Response {
	userID := apiutil.OptionalCallerID(c)
	if _, resp := loadAlbumAccess(c.Request.Context(), r.deps.Database.Queries, userID, id, RoleOwner); resp != nil {
		return resp
	}
	result, err := Set(SetParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		AlbumID: id,
		Rule:    rule,
		Paused:  paused,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.fillNow(c, id)
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(toAlbumJSON(result, r.countItems(c, access, view, result)))
}

// itemFilter reads the tag and favorite query parameters (#4551) into the
// predicate album items are narrowed by, or nil when neither was given. A tag
// id that is not the caller's is a 404.
func (r *router) itemFilter(c *gin.Context, userID int64) (func(serial, relPath string) bool, *serverutil.Response) {
	ids, err := photos.ParseTagIDs(c.QueryArray("tag"))
	if err != nil {
		return nil, serverutil.NotFound(err)
	}
	filter, err := photos.Filter(photos.FilterParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   userID,
		TagIDs:   ids,
		Favorite: c.Query("favorite") == "true",
	})
	if errors.Is(err, photos.ErrNotFound) {
		return nil, serverutil.NotFound(err)
	}
	if err != nil {
		return nil, serverutil.InternalServerError(err)
	}
	return filter.Keep, nil
}
