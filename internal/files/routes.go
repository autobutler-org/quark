package files

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log/slog"
	"mime"
	"net/http"
	"strings"
	"sync"
	"time"
)

// FileNodeJSON is a JSON-serializable representation of a file node. The
// listings build it in fileutil; the alias is what the endpoint annotations
// name it by.
type FileNodeJSON = FileNode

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
	MediaDir string `json:"mediaDir,omitempty"`
	Slides   int    `json:"slides"`
	Pictures int    `json:"pictures"`
	// Fonts is the number of embedded font styles stored in MediaDir.
	Fonts    int                 `json:"fonts"`
	Warnings []ImportWarningJSON `json:"warnings"`
}

// ImportOdpJSON reports the .qslide an OpenDocument presentation was imported
// as (#3274). The client opens Path and shows the warnings: what the import
// left out or approximated.
type ImportOdpJSON struct {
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

// Deps holds the dependencies for the /api/v1/files router.
type Deps struct {
	Background     *sync.WaitGroup
	Database       *db.DatabaseSqlc
	DownloadTokens *downloadutil.TokenStore
	EventBus       *eventbus.Bus
	FileIndex      *indexutil.FileIndex
	FileVersions   *versions.Store
	IOSemaphore    *iosemutil.Semaphore
	PhotoUnlocks   *visibilityutil.UnlockStore
	Storage        *storageutil.StorageService
	UploadSessions *SessionStore
	VFSRegistry    vfs.Registry
	ZipSlots       *downloadutil.ZipSlots
}

// SlidesDeps holds the dependencies for the /api/v1/files presentation export
// and import router.
type SlidesDeps struct {
	Database    *db.DatabaseSqlc
	EventBus    *eventbus.Bus
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the router for /api/v1/files.
func NewRouter(deps Deps) serverutil.Router {
	if deps.DownloadTokens == nil {
		deps.DownloadTokens = downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	}
	if deps.UploadSessions == nil {
		deps.UploadSessions = NewSessionStore(NewSessionStoreParams{})
	}
	if deps.ZipSlots == nil {
		deps.ZipSlots = downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{})
	}
	if deps.FileVersions == nil {
		deps.FileVersions = versions.NewStore(versions.NewStoreParams{})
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

type knownFilesRequest struct {
	// Hashes are SHA-256 content hashes in lowercase hex, at most 1000.
	Hashes []string `json:"hashes" binding:"required"`
}

type knownFilesResponse struct {
	// Known has one entry per hash the Quark holds a readable file for.
	Known []KnownFile `json:"known"`
}

var routeOps = map[string]serverutil.OperationSpec{
	"POST /files/known-hashes": {
		Summary:         "Report which file content hashes the account can already read, and where",
		Description:     "Takes up to 1000 SHA-256 content hashes (each 64 lowercase hex characters, request body bounded to 128 KiB) of files of any type. Returns known, one entry per hash found, in the order asked: the hash, the serial and path of one file that holds those bytes now, and inHome, whether that file is in the account's own home rather than a folder someone else owns. A file in the account's home is named ahead of any other. Files in Trash or the backups folder, on an unplugged drive, changed since they were hashed, or not readable by the account never count, and the answer does not say so: a hash left out only means it is not known, and files are hashed in the background some time after they arrive. Empty files are never known.",
		Tags:            []string{"files"},
		Request:         knownFilesRequest{},
		RequestRequired: true,
		RequestDesc:     "The hashes to ask about",
		Response:        knownFilesResponse{},
		Errors:          []int{400, 403, 413, 500},
	},
	"DELETE /files": {
		Summary:     "Delete files",
		Description: "Move files to the device's trash (internal storage included), returning immediately. They can be restored through /trash/restore until the hourly purge deletes them after the retention period. DB cleanup and events are dispatched in the background.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "rootDir", In: "query", Description: "Root directory"},
			{Name: "filePaths", In: "query", Type: "array", ItemsType: "string", Required: true, Description: "Array of file paths to delete, at most 1000 (fileutil.MaxDeleteFiles)"},
			{Name: "serial", In: "query", Description: "Device serial number to filter by"},
		},
		ResponseStatus: 202,
		ResponseDesc:   "Accepted",
		Errors:         []int{400, 403, 404, 500},
	},
	"GET /files": {
		Summary:     "Lists files",
		Description: "merges files across all managed devices for the given filePath. If deviceSerial is empty, list files across all devices. Otherwise, only for the specified device",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "rootDir", In: "query", Description: "File dir to list"},
			{Name: "serial", In: "query", Description: "Device serial number to filter by"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /files": {
		Summary:         "Move or rename a file",
		Description:     "Enqueue a file move operation between paths/devices. Needs write access on the file and on the folder it moves into. A file already at the new path is replaced; a .qslide, .qsheet or .qdoc on the internal device is first snapshotted into its version history.",
		Tags:            []string{"files"},
		Request:         moveFileRequest{},
		RequestRequired: true,
		RequestDesc:     "Move file request",
		ResponseStatus:  202,
		ResponseDesc:    "Ok",
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /files/by-tag": {
		Summary:     "List files and folders carrying tags",
		Description: "Returns every readable file and folder carrying all of the caller's specified tag ids (AND). Another account's tag id is a 404, for an admin too.",
		Tags:        []string{"files", "file-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "tag", In: "query", Type: "array", ItemsType: "integer", Required: true, Description: "One or more of the caller's tag ids"},
			{Name: "serial", In: "query", Type: "array", ItemsType: "string", Description: "Filter by device serial(s)"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{400, 401, 404, 500},
	},
	"GET /files/by-type": {
		Summary:     "List all files of a given type",
		Description: "Recursively walks all managed devices and returns files whose fileType matches the given value, sorted newest-first. A file on the default-storage drive at the same path as one on the internal drive is listed once, as the internal file.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "fileType", In: "query", Required: true, Description: "File type to filter by (e.g. qdoc, qsheet)"},
			{Name: "serial", In: "query", Type: "array", ItemsType: "string", Description: "Filter by device serial(s)"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{400, 500},
	},
	"POST /files/convert/document": {
		Summary:     "Convert a document to a Quark document",
		Description: "Reads a .docx, .docm or .odt document and writes it as a sibling .qdoc, the format the document editor opens (\"Open as Quark doc\"). The document itself is left untouched. What a .qdoc cannot hold is flattened or left out and named in warnings: a table becomes one line per row with tab-separated cells, and images are dropped. Answers 409 when a .qdoc of that name already exists and overwrite was not asked for; with overwrite on the internal device, the replaced document is first snapshotted into its version history. A file that is not what its name says is a 400. Needs read access on the document and write access on its directory; the caller owns a newly created .qdoc.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .docx, .docm or .odt file to convert"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "overwrite", In: "query", Type: "boolean", Description: "Replace an existing .qdoc of the same name"},
		},
		Response: ConvertDocumentJSON{},
		Errors:   []int{400, 403, 404, 409, 500},
	},
	"POST /files/convert/xlsx": {
		Summary:     "Convert a spreadsheet to a Quark spreadsheet",
		Description: "Reads an .xlsx, .xlsm, .ods or .xls workbook and writes it back as a sibling .qsheet, the format the Sheets editor opens. The workbook itself is left untouched. A file that is not what its name says, or an encrypted workbook, is a 400. Answers 409 when a .qsheet of that name already exists and overwrite was not asked for; with overwrite on the internal device, the replaced sheet is first snapshotted into its version history. Needs read access on the workbook and write access on its directory; the caller owns a newly created .qsheet.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .xlsx, .xlsm, .ods or .xls file to convert"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "overwrite", In: "query", Type: "boolean", Description: "Replace an existing .qsheet of the same name"},
		},
		Response: ConvertXlsxJSON{},
		Errors:   []int{400, 403, 404, 409, 500},
	},
	"GET /files/download": {
		Summary:     "Download a file or folder",
		Description: "Downloads a single file or zips a folder and streams it back to the client",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Description: "File path to download"},
			{Name: "serial", In: "query", Description: "Device serial number to filter by"},
			{Name: "format", In: "query", Description: "Output format conversion: 'jpeg' converts camera RAW and other decodable images to JPEG. HEIC and HEIF are served as they are"},
			{Name: "stripLocation", In: "query", Type: "boolean", Description: "true removes the GPS tags from a photo, false keeps them. Left out, a download through downloadToken and a folder zip follow the caller's removeDownloadLocation setting (on unless turned off), and any other request gets the stored bytes. JPEG, PNG and WebP are stripped in place at the same length, so Range requests still work; the stored file is never changed"},
			{Name: "stripCamera", In: "query", Type: "boolean", Description: "true also removes the camera details: make, model, lens, serial numbers and the maker note. Left out, it follows removeDownloadCamera (off unless turned on) the way stripLocation does"},
			{Name: "downloadToken", In: "query", Description: "Token from POST /files/download-token, for a browser link that cannot send an Authorization header. It is good for one download: the first request, then retries that resume it with a Range header or start it over without one, until the file is delivered or 10 minutes pass with no request. The response is then always an attachment."},
		},
		ResponseType: "application/octet-stream",
		Errors:       []int{400, 404, 422, 500, 503},
	},
	"HEAD /files/download": {
		Summary:     "Read a download's headers",
		Description: "Answers what GET /files/download would, headers only and no body, under the same authentication: a session, the token query parameter, or a downloadToken, which a HEAD never uses up. A file reports its Content-Length, Content-Type, Accept-Ranges and Last-Modified, so a client can size it before asking for byte ranges; the PDF viewer does, in a browser (#4901). A folder, or a file converted with format=jpeg, is built only on a GET, so its HEAD carries no Content-Length and does not check that the conversion would succeed.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Description: "File path to download"},
			{Name: "serial", In: "query", Description: "Device serial number to filter by"},
			{Name: "format", In: "query", Description: "As on GET /files/download"},
			{Name: "stripLocation", In: "query", Type: "boolean", Description: "As on GET /files/download"},
			{Name: "stripCamera", In: "query", Type: "boolean", Description: "As on GET /files/download"},
			{Name: "downloadToken", In: "query", Description: "Token from POST /files/download-token. A HEAD does not use it up."},
		},
		Errors: []int{400, 404, 422, 500, 503},
	},
	"GET /files/download-archive-file": {
		Summary:     "Download a single file from inside an archive",
		Description: "Reads the specified entry from the archive and streams it to the client. No data is extracted to disk. With format=jpeg an image entry other than camera RAW, HEIC or HEIF is converted and served as image/jpeg; every other entry is served as it is. An archive that trips a safety limit (entry count, entry or total decompressed size, folder depth), names an entry outside itself, or needs a password is refused with 400 and a message saying which.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the archive file (relative to device files directory)"},
			{Name: "entryPath", In: "query", Required: true, Description: "Path of the entry inside the archive"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "format", In: "query", Description: "Output format conversion ('jpeg' converts TIFF, BMP and other decodable images to JPEG)"},
			{Name: "downloadToken", In: "query", Description: "Token from POST /files/download-token, for a browser link that cannot send an Authorization header. It is good for one download: the first request, then retries that resume it with a Range header or start it over without one, until the file is delivered or 10 minutes pass with no request. The response is then always an attachment."},
		},
		ResponseDesc: "File content",
		ResponseType: "application/octet-stream",
		Errors:       []int{400, 404, 422, 500, 503},
	},
	"POST /files/download-selection": {
		Summary:     "Download a selection of files as one zip",
		Description: "Zips the selected files, from any folders on any devices, into one archive streamed back as selection.zip (#4195). Each entry is named after its file, and a name taken twice gets \" (1)\", \" (2)\", ... before its extension. A path the caller cannot read, that does not exist, that is a folder, or that is on a device not attached is left out and named in a skipped.txt at the end of the zip; it never fails the download. The archive is built on the fly and cannot be resumed. It is a POST form so a browser can submit it and save the response to disk; a browser authenticates with a token from POST /files/download-selection-token, passing its selection as filePath, and must send the same paths.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "paths", In: "formData", Required: true, Description: "JSON array of the selected files, each {\"serial\": \"\", \"filePath\": \"...\"}; 1 to 2000 entries"},
			{Name: "filePath", In: "query", Description: "With downloadToken: the selection the token was issued for"},
			{Name: "stripLocation", In: "query", Type: "boolean", Description: "true removes the GPS tags from every photo in the zip, false keeps them. Left out, it follows the caller's removeDownloadLocation setting (on unless turned off). A photo whose type cannot be stripped yet goes in unchanged, one whose location could not be removed is left out, and the zip ends with location-not-removed.txt naming both"},
			{Name: "stripCamera", In: "query", Type: "boolean", Description: "true also removes the camera details from every photo. Left out, it follows removeDownloadCamera (off unless turned on)"},
			{Name: "downloadToken", In: "query", Description: "Token from POST /files/download-selection-token, for a browser form that cannot send an Authorization header"},
		},
		ResponseType: "application/zip",
		Errors:       []int{400, 401, 500, 503},
	},
	"POST /files/download-selection-token": {
		Summary:         "Issue a download token for a selection",
		Description:     "Issues a token that authenticates one POST /files/download-selection of the same paths, passed as the downloadToken query parameter with the returned selection as filePath. It is the selection counterpart of POST /files/download-token, for a browser form that cannot send an Authorization header. The paths may be on any devices; each is checked for read access when the zip is built, not here. A selection names 1 to 2000 paths.",
		Tags:            []string{"files"},
		Request:         selectionRequest{},
		RequestRequired: true,
		RequestDesc:     "The selected files",
		ResponseDesc:    "OK",
		Response:        createSelectionDownloadTokenResponse{},
		Errors:          []int{400, 401, 500},
	},
	"POST /files/download-token": {
		Summary:     "Issue a download token",
		Description: "Issues a token that authenticates one download by GET /files/download (or /files/download-archive-file, where filePath is the archive) of the same filePath and serial, passed as the downloadToken query parameter. A browser link cannot send an Authorization header; this lets the web client hand the download to the browser, which streams it to disk. The token is good for one download: the first request, then retries of an interrupted one, resuming with a Range header or starting over without one, until the file is delivered or 10 minutes pass with no request. A folder is zipped on the fly and cannot be resumed. The token runs as the caller, makes the response an attachment, and expires unused after about a minute. Needs read access on the path.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "File path the token is for"},
			{Name: "serial", In: "query", Description: "Device serial number the token is for"},
		},
		ResponseDesc: "OK",
		Response:     createDownloadTokenResponse{},
		Errors:       []int{401, 404, 500},
	},
	"GET /files/export/csv": {
		Summary:     "Download one tab of a Quark spreadsheet as CSV",
		Description: "Streams one tab of a .qsheet back as a UTF-8 .csv attachment, with a byte-order mark so Excel reads it as UTF-8 (#6095). Each cell is written as it shows: text as typed, and a formula as the result the editor saved beside it, or its error code, never the formula; a formula with no saved result is left empty. Formatting and the other tabs are left out, and empty rows and columns past the last that shows anything are trimmed. Only reads: nothing is written beside the sheet. Needs read access on the .qsheet.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qsheet file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "tab", In: "query", Type: "integer", Description: "Position of the tab to export, 0 for the first (the default). A tab the sheet does not have is 404"},
		},
		ResponseDesc: "The tab",
		ResponseType: "text/csv",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/docx": {
		Summary:     "Download a Quark document as a Word document",
		Description: "Streams a .qdoc back as a .docx attachment (#5874). Headings, bold, italic, underline, strikethrough, inline code, superscript and subscript, text size, text and highlight colors, links, alignment, indents, line spacing, right-to-left lines, quotes, code blocks, and bulleted, numbered and checked lists with their nesting carry across. Pictures, other embedded objects and font choices are left out. Only reads: nothing is written beside the document. Needs read access on the .qdoc.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qdoc file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The document",
		ResponseType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/html": {
		Summary:     "Download a Quark document as a web page",
		Description: "Streams a .qdoc back as a self-contained UTF-8 .html attachment (#6095): styles sit on the elements they style, and the page loads no style sheet, font, script or picture. Headings, bold, italic, underline, strikethrough, inline code, superscript and subscript, text size, text and highlight colors, links, alignment, indents, line spacing, right-to-left lines, quotes, code blocks, and bulleted, numbered and checked lists with their nesting carry across. Pictures and other embedded objects are left out. Only reads: nothing is written beside the document. Needs read access on the .qdoc.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qdoc file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The document",
		ResponseType: "text/html",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/md": {
		Summary:     "Download a Quark document as Markdown",
		Description: "Streams a .qdoc back as a UTF-8 .md attachment (#6095), CommonMark with GitHub's strikethrough and task list items. Headings, bold, italic, strikethrough, inline code, code blocks, quotes, links, and bulleted, numbered and checked lists with their nesting carry across. Colors, highlight, underline, text size, alignment, pictures and other embedded objects are left out. Only reads: nothing is written beside the document. Needs read access on the .qdoc.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qdoc file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The document",
		ResponseType: "text/markdown",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/pptx": {
		Summary:     "Download a Quark presentation as a PowerPoint file",
		Description: "Streams a .qslide back as a .pptx attachment, one slide per slide in show order. Shapes, lines and arrows, rich text, pictures, groups, rotation, stacking order, backgrounds and speaker notes carry across. Pictures are read from the files they name on the same device and embedded; one the caller cannot read, or that is missing, too large, or not a PNG, JPEG, GIF or BMP, is drawn as a gray placeholder with its alt text. Only reads: nothing is written beside the presentation. Needs read access on the .qslide.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qslide file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The presentation",
		ResponseType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/txt": {
		Summary:     "Download a Quark document as plain text",
		Description: "Streams a .qdoc back as a UTF-8 .txt attachment, a line per paragraph (#5874). List items keep a marker and their nesting, and a link is followed by its address. Other formatting, pictures and other embedded objects are left out. Only reads: nothing is written beside the document. Needs read access on the .qdoc.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qdoc file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The document",
		ResponseType: "text/plain",
		Errors:       []int{400, 404, 500},
	},
	"GET /files/export/xlsx": {
		Summary:     "Download a Quark spreadsheet as an Excel workbook",
		Description: "Streams a .qsheet back as an .xlsx attachment, one worksheet per tab in tab order. Values, bold, italic, colors, alignment, number formats, column widths and frozen panes carry across; a formula arrives as a working Excel formula with the result it had when the sheet was last saved, or as that result when Excel has no counterpart for it. Only reads: nothing is written beside the sheet. Needs read access on the .qsheet.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .qsheet file to export"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "The workbook",
		ResponseType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
		Errors:       []int{400, 404, 500},
	},
	"POST /files/extract": {
		Summary:     "Extract an archive in place",
		Description: "Extracts a zip, tar, compressed tar (gz, bz2, xz, zst), rar or 7z archive, or a cbz, cbr, cb7, cbt, jar, apk or whl, into a new folder beside it named after the archive without its extension, numbered when that name is taken; a bare .gz, .bz2, .xz or .zst decompresses to a new file beside it. Nothing appears under the new name until the extraction is complete. Needs read access on the archive and write access on its directory; the caller owns what is extracted. An archive that trips a safety limit (entry count, entry or total decompressed size, folder depth), names an entry outside itself, or needs a password is refused with 400 and a message saying which.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the archive to extract"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "OK",
		Errors:       []int{400, 403, 404, 500},
	},
	"POST /files/folder/{folderDir}": {
		Summary:     "Create a new folder",
		Description: "Enqueue create-folder operation under the given folder directory. Needs write access on that directory; the caller owns the new folder.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "folderDir", In: "path", Required: true, Description: "Folder directory"},
			{Name: "folderName", In: "formData", Required: true, Description: "Name of the new folder"},
			{Name: "serial", In: "query", Description: "Device serial number to create folder on"},
		},
		ResponseStatus: 202,
		ResponseDesc:   "Ok",
		Errors:         []int{400, 403, 404, 500},
	},
	"POST /files/import/odp": {
		Summary:     "Import an OpenDocument presentation as a Quark presentation",
		Description: "Reads an .odp and writes it as a .qslide, the format the Slides editor opens, in rootDir \u2014 the presentation's own folder when rootDir is left out. Its pictures are copied into a <name>_media folder beside the presentation. Nothing is overwritten: a name already taken is kept, and the import lands under the next free numbered name, as Talk_(1).qslide. What the editor cannot show \u2014 charts, video, audio, animations \u2014 is skipped and listed in the warnings, slide by slide. An encrypted presentation is refused with 400. The .odp file itself is left untouched. Needs read access on it and write access on rootDir; the caller owns what the import created.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .odp file to import"},
			{Name: "rootDir", In: "query", Description: "Folder to write the presentation into; defaults to the presentation's folder"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		Response: ImportOdpJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
	"POST /files/import/pptx": {
		Summary:     "Import a PowerPoint file as a Quark presentation",
		Description: "Reads a .pptx (or .pptm or .ppsx) and writes it as a .qslide, the format the Slides editor opens, in rootDir \u2014 the PowerPoint file's own folder when rootDir is left out. Its pictures are copied into a <name>_media folder beside the presentation. Nothing is overwritten: a name already taken is kept, and the import lands under the next free numbered name, as Talk_(1).qslide. What the editor cannot show \u2014 charts, tables, SmartArt, video, animations \u2014 is skipped and listed in the warnings, slide by slide. The PowerPoint file itself is left untouched. Needs read access on it and write access on rootDir; the caller owns what the import created.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the .pptx file to import"},
			{Name: "rootDir", In: "query", Description: "Folder to write the presentation into; defaults to the .pptx's folder"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		Response: ImportPptxJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
	"GET /files/list-archive": {
		Summary:     "List contents of an archive file at a given virtual path",
		Description: "Opens the archive at filePath and returns the direct children of subPath as FileNodeJSON entries. No data is extracted to disk \u2014 only archive headers are read. An archive that trips a safety limit (entry count, entry or total decompressed size, folder depth), names an entry outside itself, or needs a password is refused with 400 and a message saying which.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the archive file (relative to device files directory)"},
			{Name: "subPath", In: "query", Description: "Virtual subdirectory inside the archive to list (empty = root)"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /files/modified-time": {
		Summary:         "Set a file's modification time",
		Description:     "Sets one file's modification time, so a client that uploads a file can keep its real date: phone backup sets a photo's capture date (#4170). Needs write access on the file. A folder, a trashed item, or a time before 1970 or more than a day ahead is 400, and a device that cannot keep a modification time is 501.",
		Tags:            []string{"files"},
		Request:         setModifiedTimeRequest{},
		RequestRequired: true,
		RequestDesc:     "The file and its new modification time",
		Response:        ModifiedTimeJSON{},
		Errors:          []int{400, 403, 404, 500, 501},
	},
	"GET /files/recent": {
		Summary:     "List recently uploaded files",
		Description: "Returns files sorted by modification time (newest first) across all managed devices.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "limit", In: "query", Type: "integer", Description: "Maximum number of files to return (default 20, max 200)"},
			{Name: "serial", In: "query", Type: "array", ItemsType: "string", Description: "Filter by device serial(s)"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{500},
	},
	"GET /files/search": {
		Summary:     "Searches for files",
		Description: "searches for a file across all managed devices for the given search term. If deviceSerial is empty, search across all devices. Otherwise, only for the specified device. Returns at most 500 files, only ones the caller can read; an empty search term returns an empty list",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "query", In: "query", Description: "Search term to find; empty finds nothing"},
			{Name: "serial", In: "query", Description: "Device serial number to filter by"},
		},
		Response: []FileNodeJSON{},
		Errors:   []int{500},
	},
	"GET /files/search/content": {
		Summary:     "Search file contents",
		Description: "Full-text search over indexed file contents with a PostgreSQL tsvector. Only text-based file formats are indexed (.txt, .md, .csv, .yaml, .json, etc.). Binary formats (images, video, PDF) are not indexed. Returns up to `limit` results ordered by relevance rank.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "q", In: "query", Required: true, Description: "Search query (FTS5 syntax: words, AND/OR/NOT, \"phrases\", prefix*)"},
			{Name: "limit", In: "query", Type: "integer", Description: "Maximum results to return (default 50, max 200)"},
		},
		Response: []ContentSearchResult{},
		Errors:   []int{400, 500},
	},
	"GET /files/stat": {
		Summary:     "Stat a file or directory",
		Description: "Returns filesystem metadata for the given files-relative path: whether it is a directory and its file type. Useful for deep-link resolution when the path extension alone is ambiguous (e.g. a folder named \"things.qdoc\").",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Files-relative path to stat"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		Response: StatFileJSON{},
		Errors:   []int{404, 500},
	},
	"POST /files/upload": {
		Summary:     "Upload files to the top-level directory",
		Description: "Upload one or more files via multipart/form-data. Needs write access on the top-level directory; the caller owns each file the upload creates. A name already in use is a 409 unless overwrite or keepBoth says what to do about it. Overwriting a .qslide, .qsheet or .qdoc on the internal device first snapshots its old content into its version history. Answers with the files-relative path each file landed at, after any keepBoth rename; a file whose name is taken by a file with the same bytes is that file, listed under existing too, and nothing is written for it. Every file name is cleaned first: : * ? \" < > | \\ and control characters become _, trailing dots and spaces go, and a name over 255 bytes loses the end of its stem. Names are compared without case and in Unicode NFC, so IMG_0001.heic is taken by IMG_0001.HEIC. With keepBoth, the files named in groupNames (a Live Photo's still and video, a RAW+JPEG pair) land under one number, the lowest free for all of them. A photo or video's client-rendered thumbnail (JPEG, long edge 400) may follow its file as a part named thumbnail whose filename is the file's; one that names no earlier file, or is not a valid JPEG, is skipped. A request with no part named files is a 400. A batch that stops partway, cut off (400) or on a taken name (409), lands the files before the failure, and its error body lists them under landed, so a retry resends only the rest. With overwrite, baseSha256 makes the save conditional: a file that no longer holds that content, or no longer exists, is a 412, and nothing is written, snapshotted or published. The check and the replacement are one step, so of two saves from one copy only one lands. It takes a request whose only part is one file; a second part, a value that is not 64 hex characters, or a missing overwrite is a 400.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial number to upload to"},
			{Name: "overwrite", In: "query", Description: "Replace a file of the same name"},
			{Name: "baseSha256", In: "query", Description: "With overwrite, the SHA-256 (64 hex characters) of the copy the edit started from; a file that no longer matches is a 412"},
			{Name: "keepBoth", In: "query", Description: "Land under the first free name, e.g. file_(1).txt, when the name is taken"},
			{Name: "groupNames", In: "query", Type: "array", ItemsType: "string", Description: "With keepBoth, file names that belong together and land under one number"},
			{Name: "files", In: "formData", Type: "array", ItemsType: "file", Required: true, Description: "One file per part; repeat the part to upload more than one"},
			{Name: "thumbnail", In: "formData", Type: "file", Description: "Thumbnail JPEG for the file of the same filename sent before it"},
		},
		ResponseDesc: "OK",
		Response:     uploadFilesResponse{},
		Errors:       []int{400, 403, 404, 409, 412, 500},
	},
	"POST /files/upload-session": {
		Summary:         "Open a resumable upload session",
		Description:     "Reserve a session for one file; the bytes follow as chunks on PUT. Needs write access on the directory the file lands in. The session belongs to the caller: it is not found for anyone else. A name already in use is a 409 unless overwrite or keepBoth says what to do about it. An optional sha256, 64 lowercase hex characters, makes the last chunk verify the file before it lands. With it, a name taken by a file with the same bytes (with keepBoth, any of its numbered names) answers existing with that file's path and opens no session: there is nothing to send. With overwrite, an optional baseSha256, 64 hex characters, names the copy the upload replaces, for a backup sending a changed file: a file that no longer holds that content, or no longer exists, is a 412 and opens no session, unless it already holds sha256, which answers existing. The replaced copy is kept in the file's version history whatever its type. Where the Quark keeps no versions, on a drive named by serial or when that copy is over 256 MiB, nothing is replaced or compared: the session is opened as keepBoth, and the file lands under a free numbered name. Every file name is cleaned first: : * ? \" < > | \\ and control characters become _, trailing dots and spaces go, and a name over 255 bytes loses the end of its stem. Names are compared without case and in Unicode NFC, so IMG_0001.heic is taken by IMG_0001.HEIC. With keepBoth, sessions sharing a group id land under one number: the first reserves the lowest number free for every name in groupNames, and the reservation lasts as long as a session would.",
		Tags:            []string{"files"},
		Request:         createUploadSessionRequest{},
		RequestRequired: true,
		RequestDesc:     "File the session will carry",
		ResponseDesc:    "OK",
		Response:        createUploadSessionResponse{},
		Errors:          []int{400, 403, 404, 409, 412, 429, 500},
	},
	"DELETE /files/upload-session/{sessionId}": {
		Summary:     "Abandon a resumable upload session",
		Description: "Drops the session and the bytes staged for it",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "sessionId", In: "path", Required: true, Description: "Upload session id"},
		},
		ResponseDesc: "OK",
		Errors:       []int{404},
	},
	"GET /files/upload-session/{sessionId}": {
		Summary:     "Ask what a resumable upload has committed",
		Description: "Returns the committed offset a resuming client continues from",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "sessionId", In: "path", Required: true, Description: "Upload session id"},
		},
		ResponseDesc: "OK",
		Response:     uploadSessionStatusResponse{},
		Errors:       []int{404},
	},
	"PUT /files/upload-session/{sessionId}": {
		Summary:     "Send one chunk of a resumable upload",
		Description: "Append the chunk named by Content-Range; the last one commits the file, and the caller owns it if it is new. A commit that replaces a .qslide, .qsheet or .qdoc on the internal device first snapshots its old content into its version history. A session opened with a baseSha256 does so for any file, however recent the last version, and replaces nothing otherwise: a file that changed or went away since is a 412 that ends the session, and a version that could not be kept is a 500 that leaves it open, so the last chunk can be sent again. A session opened by someone else is not found. A 409 carrying X-Upload-Offset is a chunk out of step; one without it is a name already in use. A session opened with a sha256 hashes the staged file on the last chunk: a match completes and returns the hash, and a mismatch is a 422 that ends the session and writes nothing. A name taken by a file with the same bytes completes as existing, with that file's path, and writes nothing. A photo or video's client-rendered thumbnail goes to PUT /thumbnails/{filePath} once the last chunk answers with where the file landed.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "sessionId", In: "path", Required: true, Description: "Upload session id"},
			{Name: "Content-Range", In: "header", Required: true, Description: "Byte range of this chunk, e.g. bytes 0-8388607/20971520"},
		},
		ResponseDesc: "OK",
		Response:     uploadChunkResponse{},
		Errors:       []int{400, 404, 409, 412, 422, 500},
	},
	"GET /files/upload-sessions": {
		Summary:      "List the caller's resumable uploads",
		Description:  "Returns the caller's upload sessions with what each has committed: those in flight (uploading, or committing while the finished file is flushed and moved into place), oldest first, then those that ended in the last 24 hours (completed, failed, canceled or expired), newest first, at most 50. Only a session's owner sees it, admins included. Sessions live in this instance's memory, so a restart empties the list. This is the source of truth; upload_session_changed events are a hint to refetch and can be dropped.",
		Tags:         []string{"files"},
		ResponseDesc: "OK",
		Response:     listUploadSessionsResponse{},
		Errors:       []int{500},
	},
	"POST /files/upload/{rootDir}": {
		Summary:     "Upload files to a nested directory",
		Description: "Upload one or more files via multipart/form-data. Needs write access on the directory; the caller owns each file the upload creates. A name already in use is a 409 unless overwrite or keepBoth says what to do about it. Overwriting a .qslide, .qsheet or .qdoc on the internal device first snapshots its old content into its version history. Answers with the files-relative path each file landed at, after any keepBoth rename; a file whose name is taken by a file with the same bytes is that file, listed under existing too, and nothing is written for it. Every file name is cleaned first: : * ? \" < > | \\ and control characters become _, trailing dots and spaces go, and a name over 255 bytes loses the end of its stem. Names are compared without case and in Unicode NFC, so IMG_0001.heic is taken by IMG_0001.HEIC. With keepBoth, the files named in groupNames (a Live Photo's still and video, a RAW+JPEG pair) land under one number, the lowest free for all of them. A photo or video's client-rendered thumbnail (JPEG, long edge 400) may follow its file as a part named thumbnail whose filename is the file's; one that names no earlier file, or is not a valid JPEG, is skipped. A request with no part named files is a 400. A batch that stops partway, cut off (400) or on a taken name (409), lands the files before the failure, and its error body lists them under landed, so a retry resends only the rest. With overwrite, baseSha256 makes the save conditional: a file that no longer holds that content, or no longer exists, is a 412, and nothing is written, snapshotted or published. The check and the replacement are one step, so of two saves from one copy only one lands. It takes a request whose only part is one file; a second part, a value that is not 64 hex characters, or a missing overwrite is a 400.",
		Tags:        []string{"files"},
		Params: []serverutil.ParamSpec{
			{Name: "rootDir", In: "path", Required: true, Description: "Directory to upload into"},
			{Name: "serial", In: "query", Description: "Device serial number to upload to"},
			{Name: "overwrite", In: "query", Description: "Replace a file of the same name"},
			{Name: "baseSha256", In: "query", Description: "With overwrite, the SHA-256 (64 hex characters) of the copy the edit started from; a file that no longer matches is a 412"},
			{Name: "keepBoth", In: "query", Description: "Land under the first free name, e.g. file_(1).txt, when the name is taken"},
			{Name: "groupNames", In: "query", Type: "array", ItemsType: "string", Description: "With keepBoth, file names that belong together and land under one number"},
			{Name: "files", In: "formData", Type: "array", ItemsType: "file", Required: true, Description: "One file per part; repeat the part to upload more than one"},
			{Name: "thumbnail", In: "formData", Type: "file", Description: "Thumbnail JPEG for the file of the same filename sent before it"},
		},
		ResponseDesc: "OK",
		Response:     uploadFilesResponse{},
		Errors:       []int{400, 403, 404, 409, 412, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	// The session endpoints sit at /files/upload-session, not the more obvious
	// /files/upload/session. POST /files//upload/*rootDir looks like it reserves
	// a different subtree, but gin runs the group prefix and the route path
	// through path.Join, which collapses that deliberate double slash — so the
	// route actually registered is /api/v1/files/upload/*rootDir, and any static
	// child under /files/upload/ panics at startup with a wildcard conflict.
	// Verified by TestUploadSessionRoutesRegisterWithoutConflict.
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/files/convert/document", r.convertDocument, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/convert/xlsx", r.convertXlsx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/download-token", r.createDownloadToken, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/download-selection-token", r.createSelectionDownloadToken, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/files", r.deleteFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/download-archive-file", r.downloadArchiveFile, serverutil.WithQueryToken(), serverutil.WithDownloadToken()),
		serverutil.ApiRoute("GET", "/files/download", r.downloadFile, serverutil.WithQueryToken(), serverutil.WithDownloadToken(), serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("HEAD", "/files/download", r.downloadFile, serverutil.WithQueryToken(), serverutil.WithDownloadToken(), serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("POST", "/files/download-selection", r.downloadSelection, serverutil.WithQueryToken(), serverutil.WithDownloadToken()),
		serverutil.ApiRoute("GET", "/files/export/docx", r.exportDocx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/export/txt", r.exportTxt, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/export/md", r.exportMarkdown, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/export/html", r.exportHTML, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/export/xlsx", r.exportXlsx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/export/csv", r.exportCSV, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/extract", r.extractFile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/known-hashes", r.knownFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/list-archive", r.listArchive, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/by-tag", r.listFilesByTag, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/by-type", r.listFilesByType, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files", r.listFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/recent", r.listRecentFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/files", r.moveFile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/files/modified-time", r.setModifiedTime, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/folder/*folderDir", r.newFolder, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/search", r.searchFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/search/content", r.searchContent, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/stat", r.statFile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/upload", r.uploadFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files//upload/*rootDir", func(c *gin.Context) *serverutil.Response {
			return r.uploadFilesNested(c, c.Param("rootDir"))
		}, serverutil.WithQueryToken()),
		serverutil.ApiRoute(http.MethodPost, "/files/upload-session", r.createUploadSession, serverutil.WithQueryToken()),
		serverutil.ApiRoute(http.MethodPut, "/files/upload-session/:"+sessionIDParam, r.uploadSessionChunk, serverutil.WithQueryToken()),
		serverutil.ApiRoute(http.MethodGet, "/files/upload-session/:"+sessionIDParam, r.getUploadSession, serverutil.WithQueryToken()),
		serverutil.ApiRoute(http.MethodDelete, "/files/upload-session/:"+sessionIDParam, r.deleteUploadSession, serverutil.WithQueryToken()),
		serverutil.ApiRoute(http.MethodGet, "/files/upload-sessions", r.listUploadSessions, serverutil.WithQueryToken()),
	}, routeOps)
}

// slidesRouter holds the presentation export and import routes.
type slidesRouter struct {
	deps SlidesDeps
}

func (r *slidesRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/files/export/pptx", r.exportPptx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/import/odp", r.importOdp, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/import/pptx", r.importPptx, serverutil.WithQueryToken()),
	}, routeOps)
}

// ConvertDocumentJSON reports the .qdoc a document was converted to. The
// client opens Path and shows the warnings: what the .qdoc left out.
type ConvertDocumentJSON struct {
	Path string `json:"path"`
	// Truncated reports a document too long to convert whole; the .qdoc
	// holds its beginning.
	Truncated bool     `json:"truncated"`
	Words     int      `json:"words"`
	Warnings  []string `json:"warnings"`
}

type createDownloadTokenResponse struct {
	Token     string    `json:"token"`
	ExpiresAt time.Time `json:"expiresAt"`
}

// selectionRequest names the files a selection download zips.
type selectionRequest struct {
	Paths []Path `json:"paths"`
}

// createSelectionDownloadTokenResponse is a token for one selection download,
// and the selection it is bound to, which the download passes as filePath.
type createSelectionDownloadTokenResponse struct {
	Token     string    `json:"token"`
	ExpiresAt time.Time `json:"expiresAt"`
	Selection string    `json:"selection"`
}

type createUploadSessionRequest struct {
	RootDir   string `json:"rootDir"`
	FileName  string `json:"fileName"`
	TotalSize int64  `json:"totalSize"`
	Serial    string `json:"serial"`
	Overwrite bool   `json:"overwrite"`
	KeepBoth  bool   `json:"keepBoth"`
	// SHA256 is optional: the file's SHA-256 as 64 lowercase hex characters.
	// When set, the upload completes only if the staged bytes hash to it.
	SHA256 string `json:"sha256"`
	// BaseSHA256 is optional, and needs overwrite: the SHA-256, 64 hex
	// characters, of the copy this upload replaces. That copy is kept as a
	// version first, or both copies stay where the Quark keeps no versions
	// (#5576).
	BaseSHA256 string `json:"baseSha256,omitempty"`
	// Group is an optional client-made id shared by the sessions of files
	// that belong together, which land under one number (#4212).
	Group string `json:"group,omitempty"`
	// GroupNames is every file name in Group, this one included.
	GroupNames []string `json:"groupNames,omitempty"`
}

// createUploadSessionResponse is the opened session, or, when existing, the
// file that already holds the upload's bytes and no session.
type createUploadSessionResponse struct {
	SessionID string    `json:"sessionId,omitempty"`
	Offset    int64     `json:"offset"`
	ExpiresAt time.Time `json:"expiresAt,omitzero"`
	// Existing is true when a file with the upload's SHA-256 already sits
	// under its name, at Path. No session was opened.
	Existing bool   `json:"existing,omitempty"`
	Path     string `json:"path,omitempty"`
}

type uploadSessionStatusResponse struct {
	SessionID string    `json:"sessionId"`
	Offset    int64     `json:"offset"`
	TotalSize int64     `json:"totalSize"`
	FileName  string    `json:"fileName"`
	RootDir   string    `json:"rootDir"`
	ExpiresAt time.Time `json:"expiresAt"`
}

// uploadSessionSummaryResponse is one upload session in
// GET /files/upload-sessions.
type uploadSessionSummaryResponse struct {
	SessionID string `json:"sessionId"`
	FileName  string `json:"fileName"`
	RootDir   string `json:"rootDir"`
	// Serial is the device the file is going to; empty is the internal drive.
	Serial    string `json:"serial"`
	TotalSize int64  `json:"totalSize"`
	// Offset is how many bytes have been committed.
	Offset int64 `json:"offset"`
	// State is uploading or committing for a session in flight, and
	// completed, failed, canceled or expired for one that ended.
	State     string    `json:"state" enum:"uploading,committing,completed,failed,canceled,expired"`
	CreatedAt time.Time `json:"createdAt"`
	// UpdatedAt is when the last chunk landed, or when the session ended.
	UpdatedAt time.Time `json:"updatedAt"`
	// Error is diagnostic text for a failed session, not copy for a user.
	Error string `json:"error"`
}

// listUploadSessionsResponse is the caller's upload sessions: those in
// flight, oldest first, then those that ended, newest first.
type listUploadSessionsResponse struct {
	Active   []uploadSessionSummaryResponse `json:"active"`
	Finished []uploadSessionSummaryResponse `json:"finished"`
}

type moveFileRequest struct {
	OldFilePath     string `json:"oldFilePath"`
	NewFilePath     string `json:"newFilePath"`
	OldDeviceSerial string `json:"oldDeviceSerial"`
	NewDeviceSerial string `json:"newDeviceSerial"`
}

// setModifiedTimeRequest names a file and the modification time to give it.
type setModifiedTimeRequest struct {
	FilePath string `json:"filePath" binding:"required"`
	// Serial is the file's device, empty for the internal one.
	Serial string `json:"serial"`
	// ModifiedAt is the new modification time, RFC 3339.
	ModifiedAt time.Time `json:"modifiedAt" binding:"required"`
}

// ModifiedTimeJSON is a file after its modification time was set.
type ModifiedTimeJSON struct {
	Name       string    `json:"name"`
	ModifiedAt time.Time `json:"modifiedAt"`
}

type uploadChunkResponse struct {
	SessionID string `json:"sessionId"`
	Offset    int64  `json:"offset"`
	Complete  bool   `json:"complete"`
	Path      string `json:"path,omitempty"`
	// SHA256 is the verified hash of the finished file, present only when the
	// session was opened with one.
	SHA256 string `json:"sha256,omitempty"`
	// Existing is true when a file with the same bytes was already at Path,
	// so the commit wrote nothing.
	Existing bool `json:"existing,omitempty"`
}

// checksumMismatchError is what a client reads when an upload did not hash to
// the SHA-256 its session was opened with.
type checksumMismatchError struct{}

func (checksumMismatchError) Error() string {
	return "The uploaded file did not match its checksum."
}

// uploadFilesResponse lists where each uploaded file landed, files-relative
// and in the order the files arrived, so a client can act on a file that
// keepBoth renamed.
type uploadFilesResponse struct {
	Paths []string `json:"paths"`
	// Existing lists the paths, among Paths, of files that were already
	// there with the same bytes, so nothing was written for them.
	Existing []string `json:"existing,omitempty"`
}

// uploadFailedResponse answers a batch upload that stopped partway: the
// error, and the files-relative path of each file that landed before it
// (#3533). A client that retries resends only the files not listed, rather
// than landing the listed ones again as keepBoth copies.
type uploadFailedResponse struct {
	Error  string   `json:"error"`
	Landed []string `json:"landed"`
}

// contentDisposition is the Content-Disposition header for a download named
// name. A request that authenticated with a download token is a browser saving
// the file, so it is always an attachment, with the name encoded per RFC 6266
// (#2226). Every other request keeps fallback: the video player and the
// in-app viewers rely on inline.
func contentDisposition(c *gin.Context, name, fallback string) string {
	if viaToken, _ := ctxutil.Get[bool](c, "downloadToken"); viaToken {
		return mime.FormatMediaType("attachment", map[string]string{"filename": name})
	}
	return fallback
}

// maxSelectionBody bounds a selection request: 2,000 paths of up to 4 KiB.
const maxSelectionBody = 8 << 20

// errHomeFolder is what a member hears when they try to delete or move a
// home folder itself.
var errHomeFolder = errors.New("a home folder can't be deleted or moved")

// errGroupFolder is what a member hears when they try to delete or move a
// group's folder itself.
var errGroupFolder = errors.New("a group's folder can't be deleted or moved")

// refuseHomeRoot answers a non-admin's delete or move of a home folder or a
// group folder itself (#2016): 404 if they may not see it, 403 if they may.
// It returns nil for anything else, including every path inside one. Admins
// pass, as they do every other access check.
func refuseHomeRoot(access accessutil.Access, serial, p string) *serverutil.Response {
	if access.Principal().IsAdmin {
		return nil
	}
	var refusal error
	switch {
	case accessutil.IsHomeRoot(serial, p):
		refusal = errHomeFolder
	case accessutil.IsGroupRoot(serial, p):
		refusal = errGroupFolder
	default:
		return nil
	}
	if !access.Check(serial, p, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	return serverutil.Forbidden(refusal)
}

// gateServable answers 404 for the caller's own private photo while their
// private collection is locked, as for a file they cannot read (#3499), and
// nil for anything else.
func (r *router) gateServable(c *gin.Context, serial, p string) (visibilityutil.View, *serverutil.Response) {
	view, resp := apiutil.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return view, resp
	}
	if !view.Servable(serial, p) {
		return view, serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	return view, nil
}

func gateReadWrite(access accessutil.Access, serial, readPath, writePath string) *serverutil.Response {
	if !access.Check(serial, readPath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	if !access.Check(serial, writePath, accessutil.Write).Allowed {
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	}
	return nil
}

func writeExport(c *gin.Context, filePath, contentType, filename, stopped string, write func() error) *serverutil.Response {
	header := c.Writer.Header()
	header.Set("Content-Type", contentType)
	header.Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": filename}))
	err := write()
	if err == nil {
		return nil
	}
	if c.Writer.Written() {
		slog.Warn(stopped, "path", filePath, "err", err)
		return nil
	}
	header.Del("Content-Type")
	header.Del("Content-Disposition")
	return serverutil.ErrorResponse(err)
}

func (r *router) grantOwners(c *gin.Context, access accessutil.Access, serial string, written []UploadedFile) {
	for _, file := range written {
		if file.Created {
			accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, file.Path)
		}
	}
}

// decodeError answers a ?format=jpeg conversion whose image would not decode:
// 422 for one refused for its pixel count (#2762), 500 for anything else.
func decodeError(err error) *serverutil.Response {
	if errors.Is(err, photos.ErrImageTooLarge) {
		return serverutil.ErrorResponse(serverutil.NewHttpError(http.StatusUnprocessableEntity, err.Error()))
	}
	return serverutil.InternalServerError(err)
}

// resolveStrip decides what a download strips from the request's
// stripLocation and stripCamera and, for a copy that is leaving, the caller's
// account settings (#4177).
func (r *router) resolveStrip(c *gin.Context, access accessutil.Access, leaving bool) (photos.StripOptions, *serverutil.Response) {
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	result, err := usersettingsutil.ResolveDownloadStrip(usersettingsutil.ResolveDownloadStripParams{
		Ctx:           c.Request.Context(),
		Queries:       queries,
		UserID:        access.Principal().UserID,
		StripLocation: c.Query("stripLocation"),
		StripCamera:   c.Query("stripCamera"),
		Leaving:       leaving,
	})
	if errors.Is(err, usersettingsutil.ErrInvalid) {
		return photos.StripOptions{}, serverutil.BadRequest(err)
	}
	if err != nil {
		return photos.StripOptions{}, serverutil.InternalServerError(err)
	}
	return result.Options, nil
}

// zipError answers a folder download whose archive failed. Once any of the
// archive has been sent the status is committed, so the failure (usually the
// client going away) is only logged: answering 500 then made gin warn that
// the headers were already written and log the write error again. The request
// is marked "downloadInterrupted" so a download token survives it, and a
// retry starts the zip over instead of getting a 401 (#2270).
func zipError(c *gin.Context, p string, err error) *serverutil.Response {
	if c.Writer.Written() {
		slog.Warn("download: folder archive stopped partway", "path", p, "err", err)
		ctxutil.With(c, "downloadInterrupted", true)
		return nil
	}
	return serverutil.InternalServerError(err)
}

// acquireZipSlot takes one of the folder-zip slots (#2757) before any of the
// archive is written. When none frees up within the wait, or the client goes
// away first, it answers 503 with a Retry-After itself and reports false; the
// caller then writes nothing. On true the caller must call release once the
// zip ends, however it ends.
func (r *router) acquireZipSlot(c *gin.Context, p string) (release func(), ok bool) {
	slots := r.deps.ZipSlots
	release, ok = slots.Acquire(c.Request.Context())
	if !ok {
		slog.Warn("download: no folder zip slot free", "path", p, "cap", slots.Cap())
		c.Header("Retry-After", downloadutil.ZipRetryAfter)
		c.JSON(http.StatusServiceUnavailable, gin.H{"error": "server busy, please retry"})
	}
	return release, ok
}

// uploadDestination is where an upload lands, for both the multipart endpoint
// and the chunked sessions: the files namespace of the device the request
// names (#1629, #2643).
func (r *router) uploadDestination() Destination {
	return Destination{
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
	}
}

// beforeSave is the hook a save runs before it replaces a file: an automatic
// snapshot of an editor document's old content (#1173, #2992). Version history
// lives on the internal device only, so a save to a device addressed by
// serial gets no hook.
func (r *router) beforeSave(c *gin.Context, serial string) BeforeOverwriteFunc {
	return r.beforeSaveFrom(c, serial, "")
}

// beforeSaveFrom is beforeSave for a save that names the SHA-256 of the copy
// it started from: a file that no longer matches is not snapshotted, since the
// save is about to be refused. An empty baseSHA256 is beforeSave.
func (r *router) beforeSaveFrom(c *gin.Context, serial, baseSHA256 string) BeforeOverwriteFunc {
	if serial != "" {
		return nil
	}
	fsys, err := FilesVFS(r.deps.VFSRegistry, "")
	if err != nil {
		return nil
	}
	return r.deps.FileVersions.BeforeSave(versions.BeforeSaveParams{
		Ctx: c.Request.Context(), FS: fsys, AuthorID: apiutil.OptionalCallerID(c), IfMatch: baseSHA256,
	})
}

// keepReplaced is the hook the commit of a session opened with a baseSha256
// runs before it replaces the copy that names: its content becomes a version,
// or the commit is refused (#5576).
func (r *router) keepReplaced(c *gin.Context) KeepReplacedFunc {
	return func(p, baseSHA256 string) (func(), error) {
		fsys, err := FilesVFS(r.deps.VFSRegistry, "")
		if err != nil {
			return nil, err
		}
		return r.deps.FileVersions.KeepReplaced(versions.KeepReplacedParams{
			Ctx: c.Request.Context(), FS: fsys, Path: p, AuthorID: apiutil.OptionalCallerID(c), SHA256: baseSHA256,
		})
	}
}

// Resumable chunked uploads (#1629). A large file no longer rides on one
// request that a dropped connection costs in full: the client opens a session,
// PUTs the bytes a chunk at a time, and after an interruption asks what landed
// and carries on from there. Small files still take the multipart endpoint in
// upload_files.go, where chunking would be pure overhead.
// sessionIDParam is the path parameter naming the session.
const sessionIDParam = "sessionId"

// uploadSessionError delegates typed uploadutil/vfs HTTP errors (including
// OffsetMismatchError's X-Upload-Offset header) to serverutil.ErrorResponse,
// preserving the client-facing message on checksum mismatches.
func uploadSessionError(_ *gin.Context, err error) *serverutil.Response {
	if errors.Is(err, ErrChecksumMismatch) {
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(checksumMismatchError{})
	}
	if errors.Is(err, vfs.ErrPreconditionFailed) {
		return serverutil.NewResponse().WithStatusCode(http.StatusPreconditionFailed).WithError(errBaseChanged)
	}
	return serverutil.ErrorResponse(err)
}

// nameTaken reports an upload refused because its name is in use and the
// caller chose neither overwrite nor keepBoth (#2016). It is a 409.
func nameTaken(err error) bool {
	return errors.Is(err, vfs.ErrConflict)
}

// errBothConflictChoices refuses an upload asking to overwrite and to keep
// both at once.
var errBothConflictChoices = errors.New("choose overwrite or keepBoth, not both")

// errBadBaseSHA256 refuses a baseSha256 that is no SHA-256, or one sent
// without the overwrite it is a condition on.
var errBadBaseSHA256 = errors.New("baseSha256 must be 64 hex characters and sent with overwrite=true")

// errBaseChanged refuses a save whose baseSha256 no longer matches the file.
var errBaseChanged = errors.New("the file was changed or removed since the copy being saved was opened")

// errNoDevice refuses an upload to a serial with no files namespace: a drive
// that is not attached.
var errNoDevice = errors.New("storage device not found")

// publishUpload announces the files an upload landed, so every open client
// sees them. Nothing is published when nothing was written — including a
// refused upload, which changed no file tree.
func (r *router) publishUpload(serial, rootDir string, written []UploadedFile) {
	if len(written) == 0 || r.deps.EventBus == nil {
		return
	}
	r.deps.EventBus.Publish(eventbus.Event{
		Kind:         eventbus.EventUpload,
		Path:         rootDir,
		DeviceSerial: serial,
	})
}

// publishUploadSessionChanged tells the session's owner, and only them, that
// one of their upload sessions moved, so an open Jobs page fetches
// GET /files/upload-sessions (#3971).
func (r *router) publishUploadSessionChanged(userID int64, sessionID string) {
	if r.deps.EventBus == nil || sessionID == "" {
		return
	}
	r.deps.EventBus.Publish(eventbus.Event{
		Kind: eventbus.EventUploadSessionChanged,
		Data: eventbus.UploadSessionChanged{SessionID: sessionID, UserID: userID},
	})
}

// uploadSessionJSON describes one upload session for the Jobs page.
func uploadSessionJSON(summary SessionSummary) uploadSessionSummaryResponse {
	return uploadSessionSummaryResponse{
		SessionID: summary.SessionID,
		FileName:  summary.FileName,
		RootDir:   summary.RootDir,
		Serial:    summary.Serial,
		TotalSize: summary.TotalSize,
		Offset:    summary.Offset,
		State:     string(summary.State),
		CreatedAt: summary.CreatedAt.UTC(),
		UpdatedAt: summary.UpdatedAt.UTC(),
		Error:     summary.Error,
	}
}

// uploadedPaths is the answer to an upload: where each file landed. The
// nested route's rootDir keeps gin's leading slash on the VFS branch, so it is
// trimmed to match the files-relative paths the photo and album APIs use.
func uploadedPaths(written []UploadedFile) uploadFilesResponse {
	response := uploadFilesResponse{Paths: make([]string, 0, len(written))}
	for _, file := range written {
		p := strings.TrimPrefix(file.Path, "/")
		response.Paths = append(response.Paths, p)
		if file.Existing {
			response.Existing = append(response.Existing, p)
		}
	}
	return response
}

// uploadFailed carries failed's status and error into a body that also lists
// the files that landed before the failure (#3533), an empty list when none
// did.
func uploadFailed(c *gin.Context, failed *serverutil.Response, written []UploadedFile) *serverutil.Response {
	err := failed.Error
	if ok, sanitized := serverutil.SanitizeError(c, err); ok {
		failed = failed.WithStatusCode(http.StatusInternalServerError)
		err = sanitized
	}
	return failed.WithData(uploadFailedResponse{
		Error:  err.Error(),
		Landed: uploadedPaths(written).Paths,
	}).WithError(nil)
}
