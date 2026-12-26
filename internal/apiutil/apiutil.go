// Package apiutil holds the version-0 HTTP API: one handler package per URL segment under
// /api/v1, each mounted in internal/server/routes.go, plus shared request helpers for
// caller identity, path access, photo visibility, and query parsing.
package apiutil

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"path"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// Shared HTTP error sentinels used across /api/v1 handler packages.
var (
	// ErrFileNotFound is answered when a file is absent or unreadable by the caller.
	ErrFileNotFound = errors.New("file not found")
	// ErrPhotoNotFound is answered when a photo is absent, unreadable, or behind a locked private collection.
	ErrPhotoNotFound = errors.New("photo not found")
	// ErrVideoNotFound is answered when a video is absent or unreadable by the caller.
	ErrVideoNotFound = errors.New("video not found")
	// ErrReadOnly is answered when the caller may read a path but lacks permission to modify it.
	ErrReadOnly = errors.New("you do not have permission to change this")
	// ErrNotAuthenticated is answered when a route requires a signed-in account and none is present.
	ErrNotAuthenticated = errors.New("not authenticated")
	// ErrDatabaseUnavailable is answered when a handler's database dependency is nil.
	ErrDatabaseUnavailable = errors.New("database unavailable")
	// ErrBodyTooLarge is answered when a JSON body is over its limit.
	ErrBodyTooLarge = errors.New("request body is too large")
)

// BindBoundedJSON decodes a JSON request body of at most maxBytes into dst. It
// returns a 413 response for a longer body and a 400 for one that does not fit
// dst, and nil on success.
func BindBoundedJSON(c *gin.Context, maxBytes int64, dst any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBytes)
	if err := c.ShouldBindJSON(dst); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(ErrBodyTooLarge)
		}
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	return nil
}

// RequireDatabase returns a 500 response when database is nil.
func RequireDatabase(database *db.DatabaseSqlc) *serverutil.Response {
	if database == nil {
		return serverutil.InternalServerError(ErrDatabaseUnavailable)
	}
	return nil
}

// Principal extracts the authenticated caller's Principal from c, returning 401
// when no user is authenticated.
func Principal(c *gin.Context) (accessutil.Principal, *serverutil.Response) {
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	if principal.UserID == 0 {
		return accessutil.Principal{}, serverutil.Unauthorized(ErrNotAuthenticated)
	}
	return principal, nil
}

// CallerID extracts the authenticated caller's user ID from c (checking "userID"
// and falling back to the authenticated principal), returning 401 when unset.
func CallerID(c *gin.Context) (int64, *serverutil.Response) {
	if id := OptionalCallerID(c); id != 0 {
		return id, nil
	}
	return 0, serverutil.Unauthorized(ErrNotAuthenticated)
}

// OptionalCallerID returns the caller's user ID from "userID" or "principal",
// or 0 when the request has no authenticated account.
func OptionalCallerID(c *gin.Context) int64 {
	if userID, ok := ctxutil.Get[int64](c, "userID"); ok && userID != 0 {
		return userID
	}
	if principal, ok := ctxutil.Get[accessutil.Principal](c, "principal"); ok && principal.UserID != 0 {
		return principal.UserID
	}
	return 0
}

// RequireApp verifies that the signed-in caller holds at least one grant in
// apps, answering 403 with [authutil.ErrAppNotGranted] when none matches
// (#4115). Requests without an authenticated caller (such as pre-setup or
// isolated system tests) are allowed through. Failed database lookups fail
// closed with 503.
func RequireApp(c *gin.Context, database *db.DatabaseSqlc, apps ...string) *serverutil.Response {
	userID := OptionalCallerID(c)
	if userID == 0 {
		return nil
	}
	if database == nil || database.Queries == nil {
		return serverutil.ServiceUnavailable(errors.New("service unavailable"))
	}
	ok, err := authutil.HasAnyApp(c.Request.Context(), database.Queries, userID, apps...)
	if err != nil {
		slog.Warn("app grant lookup failed", "error", err)
		return serverutil.ServiceUnavailable(errors.New("service unavailable"))
	}
	if !ok {
		return serverutil.Forbidden(authutil.ErrAppNotGranted)
	}
	return nil
}

// LoadAccess resolves the caller's filesystem access grants for this request.
func LoadAccess(c *gin.Context, database *db.DatabaseSqlc, storage *storageutil.StorageService) (accessutil.Access, *serverutil.Response) {
	access, err := accessutil.LoadRequest(c, database, storage)
	if err != nil {
		return accessutil.Access{}, serverutil.InternalServerError(err)
	}
	return access, nil
}

// LoadView resolves the caller's archive and private photo visibility for this request.
func LoadView(c *gin.Context, database *db.DatabaseSqlc, unlocks *visibilityutil.UnlockStore) (visibilityutil.View, *serverutil.Response) {
	view, err := visibilityutil.LoadRequest(c, database, unlocks)
	if err != nil {
		return visibilityutil.View{}, serverutil.InternalServerError(err)
	}
	return view, nil
}

// LoadAccessAndView loads both the caller's path access and photo visibility view.
func LoadAccessAndView(c *gin.Context, database *db.DatabaseSqlc, storage *storageutil.StorageService, unlocks *visibilityutil.UnlockStore) (accessutil.Access, visibilityutil.View, *serverutil.Response) {
	access, resp := LoadAccess(c, database, storage)
	if resp != nil {
		return accessutil.Access{}, visibilityutil.View{}, resp
	}
	view, resp := LoadView(c, database, unlocks)
	if resp != nil {
		return accessutil.Access{}, visibilityutil.View{}, resp
	}
	return access, view, nil
}

// CheckAccess verifies that access permits level on (serial, path). An unreadable
// path returns 404 with notFound; a readable path without sufficient permission
// returns 403 with ErrReadOnly.
func CheckAccess(access accessutil.Access, serial, p string, level accessutil.Level, notFound error) *serverutil.Response {
	check := access.Check(serial, p, level)
	if !check.Readable {
		return serverutil.NotFound(notFound)
	}
	if !check.Allowed {
		return serverutil.Forbidden(ErrReadOnly)
	}
	return nil
}

// ParseLimit parses the optional ?limit= query parameter as an int64, returning
// 0 when absent or non-numeric.
func ParseLimit(c *gin.Context) int64 {
	limit, _ := strconv.ParseInt(c.Query("limit"), 10, 64)
	return limit
}

// DisplaySessionKey is the gin context key requireAuth sets to true when the
// request came in on a view-only display session (#3435).
const DisplaySessionKey = "displaySession"

// ErrDisplayOnly is answered when a display session asks for anything but the
// photos it shows. It may also list its own calendar events (#4719), which is
// a route rather than a file.
var ErrDisplayOnly = errors.New("this screen can only show photos and play music")

// IsDisplaySession reports whether the request came in on a view-only display
// session, the one a phone hands to a photo frame (#3435).
func IsDisplaySession(c *gin.Context) bool {
	display, _ := ctxutil.Get[bool](c, DisplaySessionKey)
	return display
}

// RefuseForDisplay answers 403 when a display session asks for a file that is
// neither a photo nor a track (#5463), and returns nil otherwise. A route that
// lets a display session in with serverutil.WithDisplayAccess and serves a
// file by its path checks that path here, so a screen on the wall cannot fetch
// the account's documents. Whether the account can read the file is still the
// route's own check.
func RefuseForDisplay(c *gin.Context, filePath string) *serverutil.Response {
	if !IsDisplaySession(c) {
		return nil
	}
	ext := strings.ToLower(path.Ext(filePath))
	// SVG is left out: it is a document that can carry script, not a photo.
	// So is the trash, which no album shows.
	photo := ext != ".svg" && storageutil.ImageMIMETypeFromExtension(ext) != "application/octet-stream"
	audio := storageutil.AudioMIMETypeFromExtension(ext) != "application/octet-stream"
	if (photo || audio) && !storageutil.IsTrashPath(strings.TrimPrefix(filePath, "/")) {
		return nil
	}
	return serverutil.Forbidden(ErrDisplayOnly)
}

// FilePart returns the stream of the multipart field "file", read straight
// off the request body rather than parsed into memory or a temporary file.
func FilePart(c *gin.Context) (io.ReadCloser, error) {
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return nil, fmt.Errorf("expected a multipart upload: %w", err)
	}
	for {
		part, err := reader.NextPart()
		if err == io.EOF {
			return nil, errors.New(`no "file" field in the upload`)
		}
		if err != nil {
			return nil, fmt.Errorf("read upload: %w", err)
		}
		if part.FormName() == "file" {
			return part, nil
		}
		part.Close()
	}
}
