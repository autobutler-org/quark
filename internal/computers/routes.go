package computers

import (
	"errors"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the /api/v1/computer-backups router.
type Deps struct {
	Database    *db.DatabaseSqlc
	VFSRegistry vfs.Registry
	// Now is the Quark's clock; nil is time.Now. Tests set a fixed one.
	Now func() time.Time
}

type router struct {
	deps Deps
}

// NewRouter returns the computer backup status router.
func NewRouter(deps Deps) serverutil.Router {
	if deps.Now == nil {
		deps.Now = time.Now
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /computer-backups": {
		Summary:     "List the account's computers and their folder backups",
		Description: "Each computer the signed-in account backs up folders from, as it last reported, the first to report first. state is the first of these that applies: off (turned off, or no folder added), driveOffline (its storage device is not attached), folderMissing (a folder was missing or unreadable, so it was not checked), failed, stalled (no finished run for 7 days), offline (no report for 24 hours), filesLeft (files still to send, or no run finished yet), upToDate. Files skipped or deleted on the Quark do not change the state and are counted beside it. Only the account's own computers are listed, for an admin too.",
		Tags:        []string{"computer-backups"},
		Response:    listResponse{},
		Errors:      []int{401, 500},
	},
	"PUT /computer-backups/{id}": {
		Summary:     "Report how a computer's folder backup is doing",
		Description: "Replaces what the computer said before; the first report adds it to the account's list. The id is one the app makes up and keeps on the computer: 8 to 64 letters, digits, hyphens or underscores. Send counts only, never the name of a file or folder. filesBackedUp, filesLeft, filesFailed and filesDeletedOnQuark do not overlap and leave out skipped files. skipped counts by reason, at most 32 reasons of 1 to 40 letters: toolFolders, links, emptyFiles, tooLarge, unreadable, cloudOnly, changesTooOften, overLimit, or one a newer app adds. A lastFinishedAt later than the Quark's clock is stored as now. An account may have 50 computers; another answers 409. The body is at most 16 KiB.",
		Tags:        []string{"computer-backups"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The computer's own id"},
		},
		Request:         reportRequest{},
		RequestRequired: true,
		RequestDesc:     "The computer's name, settings and counts",
		ResponseStatus:  http.StatusNoContent,
		ResponseDesc:    "No Content",
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"DELETE /computer-backups/{id}": {
		Summary:     "Remove a computer from the account's list",
		Description: "Drops one of the signed-in account's computers and its status. The files it backed up stay on the Quark. A computer that reports again is listed again.",
		Tags:        []string{"computer-backups"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The computer's own id"},
		},
		ResponseStatus: http.StatusNoContent,
		ResponseDesc:   "No Content",
		Errors:         []int{401, 404, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/computer-backups", r.list),
		serverutil.ApiRoute("PUT", "/computer-backups/:id", r.report),
		serverutil.ApiRoute("DELETE", "/computer-backups/:id", r.remove),
	}, routeOps)
}

type listResponse struct {
	Computers []Computer `json:"computers"`
}

// reportRequest is a report as a computer sends it. The counts are pointers
// so one left out is refused rather than read as zero, which could make a
// backup look up to date.
type reportRequest struct {
	// Name is what the person calls the computer, at most 120 characters.
	Name string `json:"name" binding:"required"`
	// BackupEnabled is whether folder backup is turned on.
	BackupEnabled *bool `json:"backupEnabled" binding:"required"`
	// TargetSerial is the storage device it backs up to, empty for built-in
	// storage.
	TargetSerial string `json:"targetSerial"`
	// FilesBackedUp is how many files are on the Quark as they are now.
	FilesBackedUp *int64 `json:"filesBackedUp" binding:"required"`
	// FilesLeft is how many are still to be sent.
	FilesLeft *int64 `json:"filesLeft" binding:"required"`
	// FilesFailed is how many could not be sent.
	FilesFailed *int64 `json:"filesFailed" binding:"required"`
	// FilesDeletedOnQuark is how many were backed up and then deleted there.
	FilesDeletedOnQuark *int64 `json:"filesDeletedOnQuark" binding:"required"`
	// Skipped is how many files or folders were left out, by reason.
	Skipped map[string]int64 `json:"skipped,omitempty"`
	// Folders is how many folders the person added.
	Folders *int64 `json:"folders" binding:"required"`
	// FoldersMissing is how many of them were not there.
	FoldersMissing *int64 `json:"foldersMissing" binding:"required"`
	// FoldersUnreadable is how many of them could not be read.
	FoldersUnreadable *int64 `json:"foldersUnreadable" binding:"required"`
	// LastFinishedAt is when a whole run last finished; absent until one has.
	LastFinishedAt *time.Time `json:"lastFinishedAt,omitempty"`
}

func (r *router) list(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	computers, err := List(c.Request.Context(), r.deps.Database.Queries, r.deps.VFSRegistry, principal.UserID, r.deps.Now())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(listResponse{Computers: computers})
}

func (r *router) report(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req reportRequest
	if resp := apiutil.BindBoundedJSON(c, MaxReportBytes, &req); resp != nil {
		return resp
	}
	err := Save(c.Request.Context(), r.deps.Database.Queries, principal.UserID, c.Param("id"), Report{
		Name:                req.Name,
		BackupEnabled:       *req.BackupEnabled,
		TargetSerial:        req.TargetSerial,
		FilesBackedUp:       *req.FilesBackedUp,
		FilesLeft:           *req.FilesLeft,
		FilesFailed:         *req.FilesFailed,
		FilesDeletedOnQuark: *req.FilesDeletedOnQuark,
		Skipped:             req.Skipped,
		Folders:             *req.Folders,
		FoldersMissing:      *req.FoldersMissing,
		FoldersUnreadable:   *req.FoldersUnreadable,
		LastFinishedAt:      req.LastFinishedAt,
	}, r.deps.Now())
	switch {
	case errors.Is(err, ErrInvalidReport):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrTooManyComputers):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusNoContent)
}

func (r *router) remove(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	err := Remove(c.Request.Context(), r.deps.Database.Queries, principal.UserID, c.Param("id"))
	if errors.Is(err, ErrNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusNoContent)
}
