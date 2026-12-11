package v0_files

import (
	"net/http"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/zipselectionutil"
	"github.com/gin-gonic/gin"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	// The session endpoints sit at /files/upload-session, not the more obvious
	// /files/upload/session. POST /files//upload/*rootDir looks like it reserves
	// a different subtree, but gin runs the group prefix and the route path
	// through path.Join, which collapses that deliberate double slash — so the
	// route actually registered is /api/v0/files/upload/*rootDir, and any static
	// child under /files/upload/ panics at startup with a wildcard conflict.
	// Verified by TestUploadSessionRoutesRegisterWithoutConflict.
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/files/convert/document", r.convertDocument, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/convert/xlsx", r.convertXlsx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/download-token", r.createDownloadToken, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/download-selection-token", r.createSelectionDownloadToken, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/files", r.deleteFiles, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/download-archive-file", r.downloadArchiveFile, serverutil.WithQueryToken(), serverutil.WithDownloadToken()),
		serverutil.ApiRoute("GET", "/files/download", r.downloadFile, serverutil.WithQueryToken(), serverutil.WithDownloadToken()),
		serverutil.ApiRoute("POST", "/files/download-selection", r.downloadSelection, serverutil.WithQueryToken(), serverutil.WithDownloadToken()),
		serverutil.ApiRoute("GET", "/files/export/xlsx", r.exportXlsx, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/files/extract", r.extractFile, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/files/list-archive", r.listArchive, serverutil.WithQueryToken()),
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

// slidesRouter holds the PowerPoint export and import routes.
type slidesRouter struct {
	deps SlidesDeps
}

func (r *slidesRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/files/export/pptx", r.exportPptx, serverutil.WithQueryToken()),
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
	Paths []zipselectionutil.Path `json:"paths"`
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
}

type createUploadSessionResponse struct {
	SessionID string    `json:"sessionId"`
	Offset    int64     `json:"offset"`
	ExpiresAt time.Time `json:"expiresAt"`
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
}

// uploadFailedResponse answers a batch upload that stopped partway: the
// error, and the files-relative path of each file that landed before it
// (#3533). A client that retries resends only the files not listed, rather
// than landing the listed ones again as keepBoth copies.
type uploadFailedResponse struct {
	Error  string   `json:"error"`
	Landed []string `json:"landed"`
}
