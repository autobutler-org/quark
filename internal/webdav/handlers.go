package webdav

// cspell:ignore xwebdav multistatus propstat displayname resourcetype

import (
	"context"
	"encoding/xml"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	xwebdav "golang.org/x/net/webdav"
)

const (
	// internalDriveFreeMarginBytes keeps headroom on the internal drive so
	// PostgreSQL and WAL cannot wedge when a large WebDAV PUT fills disk.
	internalDriveFreeMarginBytes uint64 = 64 << 20
	// maxCopyEntries and maxCopyDepth bound recursive directory COPY.
	maxCopyEntries = 10_000
	maxCopyDepth   = 64
)

type targetKind int

const (
	targetNotFound targetKind = iota
	targetRoot
	targetDrivesRoot
	targetDrive
)

type mountTarget struct {
	kind   targetKind
	prefix string // e.g. "/dav/files" or "/dav/drives/<serial>"
	serial string // "" for internal drive, "<serial>" for USB drive
	rel    string // canonical relative path within the drive
	rawRel string // raw unnormalized relative path (for NFC validation on writes)
}

// parseDAVPath resolves a request path under /dav/ into a root collection,
// drives collection, or a drive-scoped target.
func parseDAVPath(urlPath string) mountTarget {
	if urlPath == "/dav" || urlPath == "/dav/" {
		return mountTarget{kind: targetRoot}
	}
	if !strings.HasPrefix(urlPath, "/dav/") {
		return mountTarget{kind: targetNotFound}
	}
	rest := strings.TrimPrefix(urlPath, "/dav/")
	// Reject explicit dot-segments in the request path.
	for _, seg := range strings.Split(rest, "/") {
		if seg == ".." {
			return mountTarget{kind: targetNotFound}
		}
	}
	switch {
	case rest == "files" || rest == "files/":
		return mountTarget{kind: targetDrive, prefix: "/dav/files", serial: "", rel: "", rawRel: ""}
	case strings.HasPrefix(rest, "files/"):
		rawRel := strings.TrimPrefix(rest, "files/")
		return mountTarget{
			kind:   targetDrive,
			prefix: "/dav/files",
			serial: "",
			rel:    accessutil.Canonical(rawRel),
			rawRel: strings.TrimSuffix(rawRel, "/"),
		}
	case rest == "drives" || rest == "drives/":
		return mountTarget{kind: targetDrivesRoot}
	case strings.HasPrefix(rest, "drives/"):
		after := strings.TrimPrefix(rest, "drives/")
		serial, rawRel, _ := strings.Cut(after, "/")
		if serial == "" || serial == "." || serial == ".." {
			return mountTarget{kind: targetNotFound}
		}
		return mountTarget{
			kind:   targetDrive,
			prefix: "/dav/drives/" + serial,
			serial: serial,
			rel:    accessutil.Canonical(rawRel),
			rawRel: strings.TrimSuffix(rawRel, "/"),
		}
	default:
		return mountTarget{kind: targetNotFound}
	}
}

func (h *handler) dispatch(c *gin.Context) {
	auth := getRequestAuth(c)
	if auth == nil {
		c.Status(http.StatusUnauthorized)
		return
	}

	target := parseDAVPath(c.Request.URL.Path)
	switch target.kind {
	case targetRoot:
		h.handleMountRoot(c, false)
		return
	case targetDrivesRoot:
		h.handleMountRoot(c, true)
		return
	case targetNotFound:
		c.Status(http.StatusNotFound)
		return
	}

	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, target.serial)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusServiceUnavailable)
		return
	}

	switch c.Request.Method {
	case http.MethodGet, http.MethodHead:
		h.handleGetHead(c, auth, target, fsys)
	case http.MethodPut:
		h.handlePut(c, auth, target, fsys)
	case "MKCOL":
		h.handleMkcol(c, auth, target, fsys)
	case http.MethodDelete:
		h.handleDelete(c, auth, target, fsys)
	case "MOVE":
		h.handleMove(c, auth, target, fsys)
	case "COPY":
		h.handleCopy(c, auth, target, fsys)
	case http.MethodOptions, "PROPFIND", "PROPPATCH", "LOCK", "UNLOCK":
		h.handleLibraryMethod(c, auth, target, fsys)
	default:
		c.Status(http.StatusMethodNotAllowed)
	}
}

// handleMountRoot serves OPTIONS and PROPFIND on /dav/ and /dav/drives/ so
// clients pointing at /dav/ can discover /dav/files/ and attached USB drives.
func (h *handler) handleMountRoot(c *gin.Context, drivesOnly bool) {
	switch c.Request.Method {
	case http.MethodOptions:
		c.Header("Allow", "OPTIONS, PROPFIND")
		c.Header("DAV", "1, 2")
		c.Header("MS-Author-Via", "DAV")
		c.Status(http.StatusOK)
		return
	case "PROPFIND":
		depth := strings.TrimSpace(c.GetHeader("Depth"))
		type propResp struct {
			href string
			name string
		}
		var items []propResp
		if drivesOnly {
			items = append(items, propResp{href: "/dav/drives/", name: "drives"})
		} else {
			items = append(items, propResp{href: "/dav/", name: "dav"})
		}
		if depth == "1" {
			if !drivesOnly {
				items = append(items, propResp{href: "/dav/files/", name: "files"})
			}
			namespaces := vfs.FilesNamespaces(h.deps.VFSRegistry)
			var serials []string
			for serial := range namespaces {
				if serial != "" {
					serials = append(serials, serial)
				}
			}
			slices.Sort(serials)
			if !drivesOnly && len(serials) > 0 {
				items = append(items, propResp{href: "/dav/drives/", name: "drives"})
			}
			if drivesOnly {
				for _, serial := range serials {
					href := (&url.URL{Path: "/dav/drives/" + serial + "/"}).EscapedPath()
					items = append(items, propResp{href: href, name: serial})
				}
			}
		}
		var b strings.Builder
		b.WriteString(`<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">`)
		for _, item := range items {
			b.WriteString(`<D:response><D:href>`)
			_ = xml.EscapeText(&b, []byte(item.href))
			b.WriteString(`</D:href><D:propstat><D:prop><D:displayname>`)
			_ = xml.EscapeText(&b, []byte(item.name))
			b.WriteString(`</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>`)
		}
		b.WriteString(`</D:multistatus>`)
		c.Data(xwebdav.StatusMulti, "application/xml; charset=utf-8", []byte(b.String()))
		return
	default:
		c.Status(http.StatusMethodNotAllowed)
	}
}

// handleLibraryMethod delegates OPTIONS, PROPFIND, PROPPATCH, LOCK, and UNLOCK
// to golang.org/x/net/webdav after applying Quark's access and visibility
// pre-guards.
func (h *handler) handleLibraryMethod(c *gin.Context, auth *requestAuth, target mountTarget, fsys vfs.VFS) {
	ctx := c.Request.Context()
	allowCreate := false

	switch c.Request.Method {
	case "LOCK":
		if isInternalPath(target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
		// Reject locking a path the caller cannot write before webdav.Handler
		// allocates a lock token in LockSystem.Create.
		if target.rel == "" {
			if !auth.access.Check(target.serial, "", accessutil.Write).Allowed {
				c.Status(http.StatusForbidden)
				return
			}
		} else {
			check := auth.access.Check(target.serial, target.rel, accessutil.Write)
			if !check.Readable {
				c.Status(http.StatusNotFound)
				return
			}
			if !check.Allowed {
				c.Status(http.StatusForbidden)
				return
			}
			if !auth.visibility.Servable(target.serial, target.rel) {
				c.Status(http.StatusNotFound)
				return
			}
			// Pre-validate lock-null creation so missing parents or case
			// collisions answer RFC 4918 409 Conflict instead of 500 from xwebdav.
			if c.GetHeader("If") == "" {
				existingRel, _, statErr := resolveReadPath(ctx, fsys, target.rel)
				if statErr == nil {
					_, statErr = statExact(ctx, fsys, existingRel)
				}
				if errors.Is(statErr, vfs.ErrNotFound) {
					targetRel, err := validateNewPath(target.rawRel)
					if err != nil {
						if errors.Is(err, errForbiddenName) {
							c.Status(http.StatusForbidden)
							return
						}
						c.Status(http.StatusBadRequest)
						return
					}
					if isProtectedRoot(target.serial, targetRel) {
						c.Status(http.StatusForbidden)
						return
					}
					parent := parentDir(targetRel)
					if parent != "" {
						pInfo, err := fsys.Stat(ctx, parent)
						if err != nil {
							if errors.Is(err, vfs.ErrNotFound) {
								c.Status(http.StatusConflict)
								return
							}
							c.Status(http.StatusInternalServerError)
							return
						}
						if !pInfo.IsDir {
							c.Status(http.StatusConflict)
							return
						}
					}
					collide, err := hasCaseCollision(ctx, fsys, parent, path.Base(targetRel), "")
					if err != nil {
						c.Status(http.StatusInternalServerError)
						return
					}
					if collide {
						c.Status(http.StatusConflict)
						return
					}
				}
			}
		}
		allowCreate = true
	case "UNLOCK":
		if isInternalPath(target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
		if target.rel == "" {
			if !auth.access.Check(target.serial, "", accessutil.Write).Allowed {
				c.Status(http.StatusForbidden)
				return
			}
		} else {
			check := auth.access.Check(target.serial, target.rel, accessutil.Write)
			if !check.Readable {
				c.Status(http.StatusNotFound)
				return
			}
			if !check.Allowed {
				c.Status(http.StatusForbidden)
				return
			}
			if !auth.visibility.Servable(target.serial, target.rel) {
				c.Status(http.StatusNotFound)
				return
			}
		}
	case "PROPPATCH":
		if isInternalPath(target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
		check := auth.access.Check(target.serial, target.rel, accessutil.Write)
		if !check.Readable {
			c.Status(http.StatusNotFound)
			return
		}
		if !check.Allowed {
			c.Status(http.StatusForbidden)
			return
		}
		if !auth.visibility.Servable(target.serial, target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
	case "PROPFIND":
		if isInternalPath(target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
		if target.rel != "" && !auth.access.Visible(target.serial, target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
		if !auth.visibility.Servable(target.serial, target.rel) {
			c.Status(http.StatusNotFound)
			return
		}
	}

	dfs := &davFS{
		deps:         h.deps,
		fsys:         fsys,
		serial:       target.serial,
		prefix:       target.prefix,
		viewerUserID: auth.userID,
		locks:        h.locks(),
		access:       auth.access,
		visibility:   auth.visibility,
		allowCreate:  allowCreate,
	}
	wh := &xwebdav.Handler{
		Prefix:     target.prefix,
		FileSystem: dfs,
		LockSystem: h.locks().ForPathRequest(auth.userID, target.serial, target.prefix, target.rel),
	}

	// Ensure request context is preserved when delegating.
	wh.ServeHTTP(c.Writer, c.Request.WithContext(ctx))
}

// handleGetHead streams file content directly via vfs.File and http.ServeContent
// with constant memory, full Range/If-Range/If-None-Match/If-Modified-Since
// support, and strong ETags.
func (h *handler) handleGetHead(c *gin.Context, auth *requestAuth, target mountTarget, fsys vfs.VFS) {
	ctx := c.Request.Context()
	rel, info, err := resolveReadPath(ctx, fsys, target.rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	if info.IsDir {
		if rel != "" && !auth.access.Visible(target.serial, rel) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusMethodNotAllowed)
		return
	}
	if !auth.access.Check(target.serial, rel, accessutil.Read).Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !auth.visibility.Servable(target.serial, rel) {
		c.Status(http.StatusNotFound)
		return
	}

	vf, err := fsys.Open(ctx, rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	defer vf.Close()

	c.Header("ETag", etagForInfo(info))
	c.Header("Cache-Control", "no-cache")
	if ct := vfs.MimeTypeForName(info.Name); ct != "" {
		c.Header("Content-Type", ct)
	}
	http.ServeContent(c.Writer, c.Request, info.Name, info.ModTime, vf)
}

// handlePut streams r.Body directly into vfs.VFS.Write (atomic temp + fsync +
// rename) with upfront FreeSpace checks, conditional ETags, and eventbus
// publishing.
func (h *handler) handlePut(c *gin.Context, auth *requestAuth, target mountTarget, fsys vfs.VFS) {
	// RFC 9110 §9.3.4: refuse partial PUT rather than silently overwriting from byte 0.
	if c.GetHeader("Content-Range") != "" {
		c.Status(http.StatusBadRequest)
		return
	}

	targetRel, err := validateNewPath(target.rawRel)
	if err != nil {
		if errors.Is(err, errForbiddenName) {
			c.Status(http.StatusForbidden)
			return
		}
		c.Status(http.StatusBadRequest)
		return
	}
	if isProtectedRoot(target.serial, targetRel) {
		c.Status(http.StatusForbidden)
		return
	}

	check := auth.access.Check(target.serial, targetRel, accessutil.Write)
	if !check.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !check.Allowed {
		c.Status(http.StatusForbidden)
		return
	}
	if !auth.visibility.Servable(target.serial, targetRel) {
		c.Status(http.StatusNotFound)
		return
	}

	release, status, err := h.confirmLocks(c.Request, auth.userID, target.serial, targetRel, "", "")
	if err != nil {
		c.Status(status)
		return
	}
	defer release()

	ctx := c.Request.Context()
	parent := parentDir(targetRel)
	if parent != "" {
		pInfo, err := fsys.Stat(ctx, parent)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				c.Status(http.StatusConflict)
				return
			}
			c.Status(http.StatusInternalServerError)
			return
		}
		if !pInfo.IsDir {
			c.Status(http.StatusConflict)
			return
		}
	}

	existingInfo, statErr := fsys.Stat(ctx, targetRel)
	existed := statErr == nil
	if statErr != nil && !errors.Is(statErr, vfs.ErrNotFound) {
		c.Status(http.StatusInternalServerError)
		return
	}
	if existed && existingInfo.IsDir {
		c.Status(http.StatusMethodNotAllowed)
		return
	}

	collide, err := hasCaseCollision(ctx, fsys, parent, path.Base(targetRel), "")
	if err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	if collide {
		c.Status(http.StatusConflict)
		return
	}

	// Conditional PUT headers: If-Match and If-None-Match.
	currentETag := ""
	if existed {
		currentETag = etagForInfo(existingInfo)
	}
	if ifMatch := c.GetHeader("If-Match"); ifMatch != "" {
		if !existed || !etagHeaderMatches(ifMatch, currentETag, false) {
			c.Status(http.StatusPreconditionFailed)
			return
		}
	}
	ifNoneMatch := strings.TrimSpace(c.GetHeader("If-None-Match"))
	if ifNoneMatch != "" {
		if existed && etagHeaderMatches(ifNoneMatch, currentETag, true) {
			c.Status(http.StatusPreconditionFailed)
			return
		}
	}

	// Upfront free-space check (Content-Length or Finder's X-Expected-Entity-Length)
	// plus a zero-buffering streaming quota guard for chunked uploads. Checked
	// before reading r.Body so Expect: 100-continue rejects with 507 upfront.
	expectedSize := expectedPutSize(c.Request)
	var body io.Reader = c.Request.Body
	if availBytes, hasAvail := availableSpaceForWrite(ctx, fsys, target.serial); hasAvail {
		if expectedSize > 0 && uint64(expectedSize) > availBytes {
			c.Status(xwebdav.StatusInsufficientStorage)
			return
		}
		if expectedSize == 0 && availBytes == 0 {
			c.Status(xwebdav.StatusInsufficientStorage)
			return
		}
		body = &quotaGuardReader{r: c.Request.Body, remaining: availBytes}
	}

	// Skip auto-snapshotting 0-byte placeholders (e.g. Finder LOCK -> PUT).
	if existed && existingInfo.Size > 0 {
		if hook := h.beforeOverwrite(ctx, target.serial, auth.userID); hook != nil {
			defer hook(targetRel)()
		}
	}

	writeOpts := vfs.WriteOptions{
		ContentType:  c.GetHeader("Content-Type"),
		ExpectedSize: expectedSize,
	}
	if ifNoneMatch == "*" {
		writeOpts.IfNoneMatch = "*"
	}

	if err := fsys.Write(ctx, targetRel, body, writeOpts); err != nil {
		switch {
		case errors.Is(err, vfs.ErrConflict):
			c.Status(http.StatusPreconditionFailed)
		case errors.Is(err, errQuotaExceeded), storageutil.IsNoSpace(err):
			c.Status(xwebdav.StatusInsufficientStorage)
		case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
			c.Status(http.StatusRequestTimeout)
		default:
			c.Status(http.StatusInternalServerError)
		}
		return
	}

	if !existed {
		accessutil.RecordOwner(ctx, h.deps.Database, auth.access, target.serial, targetRel)
	}
	if h.deps.EventBus != nil && !storageutil.IsOSMetadataName(path.Base(targetRel)) {
		h.deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         parent,
			DeviceSerial: target.serial,
		})
	}

	if updated, err := fsys.Stat(ctx, targetRel); err == nil {
		c.Header("ETag", etagForInfo(updated))
	}
	if existed {
		c.Status(http.StatusNoContent)
		return
	}
	c.Status(http.StatusCreated)
}

func expectedPutSize(r *http.Request) int64 {
	if r.ContentLength > 0 {
		return r.ContentLength
	}
	if raw := strings.TrimSpace(r.Header.Get("X-Expected-Entity-Length")); raw != "" {
		if n, err := strconv.ParseInt(raw, 10, 64); err == nil && n > 0 {
			return n
		}
	}
	return 0
}

// handleMkcol creates a new folder with strict RFC 4918 §9.3.1 semantics:
// 415 on non-empty body, 409 on missing parent or case collision, 405 if the
// target already exists, 201 on success with EventNewFolder published.
func (h *handler) handleMkcol(c *gin.Context, auth *requestAuth, target mountTarget, fsys vfs.VFS) {
	if c.Request.ContentLength > 0 {
		c.Status(http.StatusUnsupportedMediaType)
		return
	}
	targetRel, err := validateNewPath(target.rawRel)
	if err != nil {
		if errors.Is(err, errForbiddenName) {
			c.Status(http.StatusForbidden)
			return
		}
		c.Status(http.StatusBadRequest)
		return
	}
	if isProtectedRoot(target.serial, targetRel) {
		c.Status(http.StatusForbidden)
		return
	}

	check := auth.access.Check(target.serial, targetRel, accessutil.Write)
	if !check.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !check.Allowed {
		c.Status(http.StatusForbidden)
		return
	}

	release, status, err := h.confirmLocks(c.Request, auth.userID, target.serial, targetRel, "", "")
	if err != nil {
		c.Status(status)
		return
	}
	defer release()

	ctx := c.Request.Context()
	parent := parentDir(targetRel)
	if parent != "" {
		pInfo, err := fsys.Stat(ctx, parent)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				c.Status(http.StatusConflict)
				return
			}
			c.Status(http.StatusInternalServerError)
			return
		}
		if !pInfo.IsDir {
			c.Status(http.StatusConflict)
			return
		}
	}

	if _, err := statExact(ctx, fsys, targetRel); err == nil {
		c.Status(http.StatusMethodNotAllowed)
		return
	} else if !errors.Is(err, vfs.ErrNotFound) {
		c.Status(http.StatusInternalServerError)
		return
	}

	collide, err := hasCaseCollision(ctx, fsys, parent, path.Base(targetRel), "")
	if err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	if collide {
		c.Status(http.StatusConflict)
		return
	}

	if err := fsys.MkdirAll(ctx, targetRel); err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	accessutil.RecordOwner(ctx, h.deps.Database, auth.access, target.serial, targetRel)
	if h.deps.EventBus != nil {
		h.deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventNewFolder,
			Path:         targetRel,
			DeviceSerial: target.serial,
		})
	}
	c.Status(http.StatusCreated)
}

// handleDelete moves files and folders to Quark's trash via vfs.Trasher (never
// permanently deleting) and publishes EventDelete + EventTrashChanged.
func (h *handler) handleDelete(c *gin.Context, auth *requestAuth, target mountTarget, fsys vfs.VFS) {
	ctx := c.Request.Context()
	rel, _, err := resolveReadPath(ctx, fsys, target.rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	if isProtectedRoot(target.serial, rel) {
		c.Status(http.StatusForbidden)
		return
	}
	check := auth.access.Check(target.serial, rel, accessutil.Write)
	if !check.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !check.Allowed {
		c.Status(http.StatusForbidden)
		return
	}
	if !auth.visibility.Servable(target.serial, rel) {
		c.Status(http.StatusNotFound)
		return
	}

	release, status, err := h.confirmLocks(c.Request, auth.userID, target.serial, rel, "", "")
	if err != nil {
		c.Status(status)
		return
	}
	defer release()

	// OS metadata sidecars still move to trash (nothing on /dav/ permanently
	// deletes), without churning eventbus indexes or SSE clients.
	if storageutil.IsOSMetadataName(path.Base(rel)) {
		if trasher, ok := fsys.(vfs.Trasher); ok {
			if _, err := trasher.Trash(ctx, []string{rel}, vfs.TrashOptions{TrashedBy: auth.userID}); err != nil {
				c.Status(http.StatusInternalServerError)
				return
			}
			release()
			h.locks().ReleaseSubtree(target.serial, rel)
			c.Status(http.StatusNoContent)
			return
		}
	}

	if err := files.DeleteFiles(files.DeleteFilesParams{
		Background: h.deps.Background,
		Registry:   h.deps.VFSRegistry,
		EventBus:   h.deps.EventBus,
		Database:   h.deps.Database,
		FilePaths:  []string{rel},
		Serial:     target.serial,
		TrashedBy:  auth.userID,
	}); err != nil {
		var nf *files.NotFoundError
		if errors.As(err, &nf) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	release()
	h.locks().ReleaseSubtree(target.serial, rel)
	c.Status(http.StatusNoContent)
}

// handleMove renames or moves files and folders within or across drives via
// files.MoveFile so access rows, photo/reading/playlist metadata, and EventMove
// stay synchronized.
func (h *handler) handleMove(c *gin.Context, auth *requestAuth, src mountTarget, srcFS vfs.VFS) {
	if depth := strings.TrimSpace(c.GetHeader("Depth")); depth != "" && !strings.EqualFold(depth, "infinity") {
		c.Status(http.StatusBadRequest)
		return
	}
	dst, status := parseDestination(c.Request)
	if status != 0 {
		c.Status(status)
		return
	}
	if isProtectedRoot(src.serial, src.rel) {
		c.Status(http.StatusForbidden)
		return
	}

	ctx := c.Request.Context()
	srcRel, srcInfo, err := resolveReadPath(ctx, srcFS, src.rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	srcCheck := auth.access.Check(src.serial, srcRel, accessutil.Write)
	if !srcCheck.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !srcCheck.Allowed {
		c.Status(http.StatusForbidden)
		return
	}
	if !auth.visibility.Servable(src.serial, srcRel) {
		c.Status(http.StatusNotFound)
		return
	}

	dstRel, err := validateNewPath(dst.rawRel)
	if err != nil {
		if errors.Is(err, errForbiddenName) {
			c.Status(http.StatusForbidden)
			return
		}
		c.Status(http.StatusBadRequest)
		return
	}
	if isProtectedRoot(dst.serial, dstRel) {
		c.Status(http.StatusForbidden)
		return
	}
	if src.serial == dst.serial && srcRel == dstRel {
		c.Status(http.StatusForbidden)
		return
	}
	if src.serial == dst.serial && srcInfo.IsDir && strings.HasPrefix(dstRel, srcRel+"/") {
		c.Status(http.StatusForbidden)
		return
	}

	dstFS, err := vfs.FilesFS(h.deps.VFSRegistry, dst.serial)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusServiceUnavailable)
		return
	}
	dstCheck := auth.access.Check(dst.serial, dstRel, accessutil.Write)
	if !dstCheck.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !dstCheck.Allowed {
		c.Status(http.StatusForbidden)
		return
	}
	if !auth.visibility.Servable(dst.serial, dstRel) {
		c.Status(http.StatusNotFound)
		return
	}

	release, lockStatus, err := h.confirmLocks(c.Request, auth.userID, src.serial, srcRel, dst.serial, dstRel)
	if err != nil {
		c.Status(lockStatus)
		return
	}
	defer release()

	dstParent := parentDir(dstRel)
	if dstParent != "" {
		pInfo, err := dstFS.Stat(ctx, dstParent)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				c.Status(http.StatusConflict)
				return
			}
			c.Status(http.StatusInternalServerError)
			return
		}
		if !pInfo.IsDir {
			c.Status(http.StatusConflict)
			return
		}
	}

	overwrite := !strings.EqualFold(strings.TrimSpace(c.GetHeader("Overwrite")), "F")
	dstInfo, dstStatErr := statExact(ctx, dstFS, dstRel)
	dstExisted := dstStatErr == nil
	if dstStatErr != nil && !errors.Is(dstStatErr, vfs.ErrNotFound) {
		c.Status(http.StatusInternalServerError)
		return
	}
	// Allow same-entry case-only rename in the same directory; reject case
	// collisions with any other sibling.
	ignoreName := ""
	if src.serial == dst.serial && parentDir(srcRel) == dstParent {
		ignoreName = path.Base(srcRel)
	}
	// A source found only under another case is the destination itself, and
	// must not be trashed as the entry it replaces.
	if dstExisted && ignoreName != "" && storageutil.FoldName(ignoreName) == storageutil.FoldName(path.Base(dstRel)) {
		if _, err := statExact(ctx, srcFS, srcRel); errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusForbidden)
			return
		} else if err != nil {
			c.Status(http.StatusInternalServerError)
			return
		}
	}
	if dstExisted && !overwrite {
		c.Status(http.StatusPreconditionFailed)
		return
	}

	collide, err := hasCaseCollision(ctx, dstFS, dstParent, path.Base(dstRel), ignoreName)
	if err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	if collide {
		c.Status(http.StatusConflict)
		return
	}

	// When overwriting an existing directory (or mismatched file/dir kind) with
	// Overwrite: T, move the replaced destination to trash first so nothing is
	// permanently lost and MoveFile succeeds cleanly.
	// Upfront free-space check before streaming COPY bytes.
	if availBytes, hasAvail := availableSpaceForWrite(ctx, dstFS, dst.serial); hasAvail {
		if (!srcInfo.IsDir && srcInfo.Size > 0 && uint64(srcInfo.Size) > availBytes) || availBytes == 0 {
			c.Status(xwebdav.StatusInsufficientStorage)
			return
		}
	}

	if dstExisted && (dstInfo.IsDir || srcInfo.IsDir) {
		if err := files.DeleteFiles(files.DeleteFilesParams{
			Background: h.deps.Background,
			Registry:   h.deps.VFSRegistry,
			EventBus:   h.deps.EventBus,
			Database:   h.deps.Database,
			FilePaths:  []string{dstRel},
			Serial:     dst.serial,
			TrashedBy:  auth.userID,
		}); err != nil {
			c.Status(http.StatusInternalServerError)
			return
		}
	}

	if err := files.MoveFile(files.MoveFileParams{
		Ctx:             ctx,
		Registry:        h.deps.VFSRegistry,
		EventBus:        h.deps.EventBus,
		Database:        h.deps.Database,
		OldFilePath:     srcRel,
		NewFilePath:     dstRel,
		OldDeviceSerial: src.serial,
		NewDeviceSerial: dst.serial,
		BeforeOverwrite: h.beforeOverwrite(ctx, dst.serial, auth.userID),
	}); err != nil {
		switch {
		case errors.Is(err, vfs.ErrNotFound):
			c.Status(http.StatusNotFound)
		case errors.Is(err, vfs.ErrConflict):
			c.Status(http.StatusConflict)
		case storageutil.IsNoSpace(err):
			c.Status(xwebdav.StatusInsufficientStorage)
		default:
			c.Status(http.StatusInternalServerError)
		}
		return
	}

	release()
	h.locks().ReleaseSubtree(src.serial, srcRel)
	if dstExisted {
		h.locks().ReleaseSubtree(dst.serial, dstRel)
	}
	if dstExisted {
		c.Status(http.StatusNoContent)
		return
	}
	c.Status(http.StatusCreated)
}

// handleCopy streams files and bounded directory trees via vfs.VFS.Copy /
// vfs.CopyBetween, enforcing accessutil, visibilityutil, max depth, and max
// entry caps.
func (h *handler) handleCopy(c *gin.Context, auth *requestAuth, src mountTarget, srcFS vfs.VFS) {
	depthStr := strings.TrimSpace(c.GetHeader("Depth"))
	depthZero := false
	switch {
	case depthStr == "" || strings.EqualFold(depthStr, "infinity"):
		depthZero = false
	case depthStr == "0":
		depthZero = true
	default:
		c.Status(http.StatusBadRequest)
		return
	}

	dst, status := parseDestination(c.Request)
	if status != 0 {
		c.Status(status)
		return
	}

	ctx := c.Request.Context()
	srcRel, srcInfo, err := resolveReadPath(ctx, srcFS, src.rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusInternalServerError)
		return
	}
	if !auth.access.Check(src.serial, srcRel, accessutil.Read).Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !srcInfo.IsDir && !auth.visibility.Servable(src.serial, srcRel) {
		c.Status(http.StatusNotFound)
		return
	}

	dstRel, err := validateNewPath(dst.rawRel)
	if err != nil {
		if errors.Is(err, errForbiddenName) {
			c.Status(http.StatusForbidden)
			return
		}
		c.Status(http.StatusBadRequest)
		return
	}
	if isProtectedRoot(dst.serial, dstRel) {
		c.Status(http.StatusForbidden)
		return
	}
	if src.serial == dst.serial && srcRel == dstRel {
		c.Status(http.StatusForbidden)
		return
	}
	if src.serial == dst.serial && srcInfo.IsDir && strings.HasPrefix(dstRel, srcRel+"/") {
		c.Status(http.StatusForbidden)
		return
	}

	dstFS, err := vfs.FilesFS(h.deps.VFSRegistry, dst.serial)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			c.Status(http.StatusNotFound)
			return
		}
		c.Status(http.StatusServiceUnavailable)
		return
	}
	dstCheck := auth.access.Check(dst.serial, dstRel, accessutil.Write)
	if !dstCheck.Readable {
		c.Status(http.StatusNotFound)
		return
	}
	if !dstCheck.Allowed {
		c.Status(http.StatusForbidden)
		return
	}
	if !auth.visibility.Servable(dst.serial, dstRel) {
		c.Status(http.StatusNotFound)
		return
	}

	// RFC 4918 §7.5.1: COPY only needs to confirm locks on the destination.
	release, lockStatus, err := h.confirmLocks(c.Request, auth.userID, "", "", dst.serial, dstRel)
	if err != nil {
		c.Status(lockStatus)
		return
	}
	defer release()

	dstParent := parentDir(dstRel)
	if dstParent != "" {
		pInfo, err := dstFS.Stat(ctx, dstParent)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				c.Status(http.StatusConflict)
				return
			}
			c.Status(http.StatusInternalServerError)
			return
		}
		if !pInfo.IsDir {
			c.Status(http.StatusConflict)
			return
		}
	}

	overwrite := !strings.EqualFold(strings.TrimSpace(c.GetHeader("Overwrite")), "F")
	dstInfo, dstStatErr := dstFS.Stat(ctx, dstRel)
	dstExisted := dstStatErr == nil
	if dstStatErr != nil && !errors.Is(dstStatErr, vfs.ErrNotFound) {
		c.Status(http.StatusInternalServerError)
		return
	}
	if dstExisted && !overwrite {
		c.Status(http.StatusPreconditionFailed)
		return
	}

	collide, err := hasCaseCollision(ctx, dstFS, dstParent, path.Base(dstRel), "")
	if err != nil {
		c.Status(http.StatusInternalServerError)
		return
	}
	if collide {
		c.Status(http.StatusConflict)
		return
	}

	// Upfront free-space check before streaming COPY bytes.
	if availBytes, hasAvail := availableSpaceForWrite(ctx, dstFS, dst.serial); hasAvail {
		if (!srcInfo.IsDir && srcInfo.Size > 0 && uint64(srcInfo.Size) > availBytes) || availBytes == 0 {
			c.Status(xwebdav.StatusInsufficientStorage)
			return
		}
	}

	if dstExisted && (dstInfo.IsDir || srcInfo.IsDir) {
		if err := files.DeleteFiles(files.DeleteFilesParams{
			Background: h.deps.Background,
			Registry:   h.deps.VFSRegistry,
			EventBus:   h.deps.EventBus,
			Database:   h.deps.Database,
			FilePaths:  []string{dstRel},
			Serial:     dst.serial,
			TrashedBy:  auth.userID,
		}); err != nil {
			c.Status(http.StatusInternalServerError)
			return
		}
	}

	var copied int
	if err := h.copyTree(ctx, auth, src.serial, srcFS, srcRel, srcInfo, dst.serial, dstFS, dstRel, depthZero, 0, &copied); err != nil {
		switch {
		case errors.Is(err, errCopyLimitExceeded):
			c.Status(http.StatusForbidden)
		case storageutil.IsNoSpace(err):
			c.Status(xwebdav.StatusInsufficientStorage)
		case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
			c.Status(http.StatusRequestTimeout)
		default:
			c.Status(http.StatusInternalServerError)
		}
		return
	}

	// The source is as it was, so whoever holds a lock on it keeps it.
	release()
	if dstExisted {
		h.locks().ReleaseSubtree(dst.serial, dstRel)
		c.Status(http.StatusNoContent)
		return
	}
	c.Status(http.StatusCreated)
}

var errCopyLimitExceeded = errors.New("copy entry or depth limit exceeded")

func (h *handler) copyTree(
	ctx context.Context,
	auth *requestAuth,
	srcSerial string, srcFS vfs.VFS, srcRel string, srcInfo vfs.FileInfo,
	dstSerial string, dstFS vfs.VFS, dstRel string,
	depthZero bool,
	depth int,
	copied *int,
) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if depth > maxCopyDepth || *copied >= maxCopyEntries {
		return errCopyLimitExceeded
	}
	*copied++

	if !srcInfo.IsDir {
		if err := copySingleFile(ctx, srcSerial, srcFS, srcRel, dstSerial, dstFS, dstRel); err != nil {
			return err
		}
		accessutil.RecordOwner(ctx, h.deps.Database, auth.access, dstSerial, dstRel)
		if h.deps.EventBus != nil && !storageutil.IsOSMetadataName(path.Base(dstRel)) {
			h.deps.EventBus.Publish(eventbus.Event{
				Kind:         eventbus.EventUpload,
				Path:         parentDir(dstRel),
				DeviceSerial: dstSerial,
			})
		}
		return nil
	}

	if err := dstFS.MkdirAll(ctx, dstRel); err != nil {
		return err
	}
	accessutil.RecordOwner(ctx, h.deps.Database, auth.access, dstSerial, dstRel)
	if h.deps.EventBus != nil {
		h.deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventNewFolder,
			Path:         dstRel,
			DeviceSerial: dstSerial,
		})
	}
	if depthZero {
		return nil
	}

	entries, err := srcFS.List(ctx, srcRel, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return err
	}
	visible := accessutil.VisibleChildren(accessutil.VisibleChildrenParams[vfs.FileInfo]{
		Access:   auth.access,
		Children: entries,
		Locate:   func(fi vfs.FileInfo) (string, string) { return srcSerial, fi.Path },
	}).Children

	for _, entry := range visible {
		entryName := strings.TrimSuffix(entry.Name, "/")
		if storageutil.IsInternalName(entryName) || isInternalPath(entry.Path) {
			continue
		}
		if !entry.IsDir && !auth.visibility.Servable(srcSerial, entry.Path) {
			continue
		}
		childDst := path.Join(dstRel, entryName)
		if err := h.copyTree(ctx, auth, srcSerial, srcFS, accessutil.Canonical(entry.Path), entry, dstSerial, dstFS, childDst, false, depth+1, copied); err != nil {
			return err
		}
	}
	return nil
}

func copySingleFile(ctx context.Context, srcSerial string, srcFS vfs.VFS, srcRel, dstSerial string, dstFS vfs.VFS, dstRel string) error {
	if srcSerial == dstSerial {
		return srcFS.Copy(ctx, srcRel, dstRel, vfs.CopyOptions{})
	}
	return vfs.CopyBetween(ctx, srcFS, srcRel, dstFS, dstRel, vfs.CopyOptions{})
}

func parseDestination(r *http.Request) (mountTarget, int) {
	hdr := strings.TrimSpace(r.Header.Get("Destination"))
	if hdr == "" {
		return mountTarget{}, http.StatusBadRequest
	}
	u, err := url.Parse(hdr)
	if err != nil {
		return mountTarget{}, http.StatusBadRequest
	}
	if u.Host != "" && !strings.EqualFold(u.Host, r.Host) {
		return mountTarget{}, http.StatusBadGateway
	}
	dst := parseDAVPath(u.Path)
	if dst.kind != targetDrive || dst.rawRel == "" {
		return mountTarget{}, http.StatusBadGateway
	}
	return dst, 0
}

func (h *handler) confirmLocks(r *http.Request, userID int64, srcSerial, srcRel, dstSerial, dstRel string) (func(), int, error) {
	return h.locks().ConfirmRequest(r, userID, srcSerial, srcRel, dstSerial, dstRel, func(hrefPath string) (string, string, bool) {
		t := parseDAVPath(hrefPath)
		if t.kind != targetDrive {
			return "", "", false
		}
		return t.serial, t.rel, true
	})
}

func (h *handler) beforeOverwrite(ctx context.Context, serial string, userID int64) files.BeforeOverwriteFunc {
	if serial != "" || h.deps.FileVersions == nil {
		return nil
	}
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		return nil
	}
	base := h.deps.FileVersions.BeforeSave(versions.BeforeSaveParams{
		Ctx:      ctx,
		FS:       fsys,
		AuthorID: userID,
		AllFiles: true,
	})
	return func(p string) func() {
		if storageutil.IsOSMetadataName(path.Base(p)) {
			return func() {}
		}
		return base(p)
	}
}

func (h *handler) locks() *LockManager {
	if h.deps.Locks != nil {
		return h.deps.Locks
	}
	return h.fallbackLocks
}
