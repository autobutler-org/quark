package v0_albums

import (
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /albums": {
		Summary:     "List all photo albums",
		Description: "Returns the caller's own photo albums as a flat list, creating their Favorites album on first use. Admins see only their own albums too. Use ?tree=true to get a nested tree.",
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
		Description: "Deletes one of the caller's albums and all its children (cascades). Does not delete photos from disk.",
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
		Description: "Returns one of the caller's albums with its item count and direct children.",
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
		Description: "Makes one of the caller's rule-based collections (#3570) an ordinary album holding, as album items, the photos it holds now that the caller can open. Its rules and the photos taken out of it are dropped, and photos added later that the rules would have kept stay out. No file is copied or moved.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: AlbumJSON{},
		Errors:   []int{400, 404, 500},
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
		Description: "Returns the photo items (pointers) the caller can read in one of the caller's albums. A rule-based collection (#3570) answers the library photos its rules keep, videos included, less the ones taken out of it; such an item has id 0 and the file's modification time as addedAt. q keeps the items whose file name contains that text, ignoring case; tag keeps the ones that carry every listed tag of the caller's own, and favorite=true the caller's favorites. Each applies after the access check and before sorting.",
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
			{Name: "sort", In: "query", Description: "Sort field: added (date added), taken (date taken) or name (default added)"},
			{Name: "order", In: "query", Description: "Sort order: asc or desc (default desc)"},
			{Name: "stacks", In: "query", Type: "boolean", Description: "Mark the RAW+JPEG pairs and bursts among the album's items and list each one's members together (default false)"},
			{Name: "q", In: "query", Description: "File name substring to keep, ignoring case. Blank lists every item"},
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Description: "Keep the items carrying every one of these tags of the caller's; repeat it for more than one"},
			{Name: "favorite", In: "query", Type: "boolean", Description: "Keep only the caller's favorites (default false)"},
		},
		Response: []AlbumItemJSON{},
		Errors:   []int{400, 404, 500},
	},
	"POST /albums/{id}/items": {
		Summary:     "Add a photo to an album",
		Description: "Adds a photo (by device serial + relative path) to an album. Idempotent: a photo already in the album answers 200 rather than 201, so the client can say nothing changed. Needs read access on the photo.",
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
		Description: "Changes the parent of one of the caller's albums. Pass null parentId to move to root. The new parent must be the caller's own and must not already hold an album with the same name ignoring case; the caller's root albums, their Favorites album included, are siblings of each other.",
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
		Description: "Updates the name of one of the caller's albums. The name cannot contain / and must be unique among the album's siblings ignoring case; changing only the case of the album's own name is allowed.",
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
		Request:         collectionutil.Rules{},
		RequestRequired: true,
		RequestDesc:     "The collection's rules",
		Response:        AlbumJSON{},
		Errors:          []int{400, 404, 500},
	},
}
