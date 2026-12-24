package webdav

// cspell:ignore xwebdav Propstat ETager ContentTyper lockdiscovery activelock locktype lockscope locktoken lockroot creationdate

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	xwebdav "golang.org/x/net/webdav"
)

var (
	davLockDiscoveryProp      = xml.Name{Space: "DAV:", Local: "lockdiscovery"}
	davCreationDateProp       = xml.Name{Space: "DAV:", Local: "creationdate"}
	davQuotaAvailableProp     = xml.Name{Space: "DAV:", Local: "quota-available-bytes"}
	davQuotaUsedProp          = xml.Name{Space: "DAV:", Local: "quota-used-bytes"}
	win32LastModifiedTimeProp = xml.Name{Space: "urn:schemas-microsoft-com:", Local: "Win32LastModifiedTime"}
	win32CreationTimeProp     = xml.Name{Space: "urn:schemas-microsoft-com:", Local: "Win32CreationTime"}
	win32LastAccessTimeProp   = xml.Name{Space: "urn:schemas-microsoft-com:", Local: "Win32LastAccessTime"}
	win32FileAttributesProp   = xml.Name{Space: "urn:schemas-microsoft-com:", Local: "Win32FileAttributes"}
)

// davFS adapts a single drive's vfs.VFS namespace to golang.org/x/net/webdav's
// FileSystem interface for OPTIONS, PROPFIND, PROPPATCH, LOCK, and UNLOCK.
// All accessutil, visibilityutil, and internal-name filters apply on every call.
type davFS struct {
	deps         Deps
	fsys         vfs.VFS
	serial       string
	prefix       string
	viewerUserID int64
	locks        *LockManager
	access       accessutil.Access
	visibility   visibilityutil.View
	allowCreate  bool

	quotaLoaded bool
	quota       driveQuota
}

func (d *davFS) driveQuota(ctx context.Context) driveQuota {
	if !d.quotaLoaded {
		d.quota = computeDriveQuota(ctx, d.fsys, d.deps.Storage, d.serial)
		d.quotaLoaded = true
	}
	return d.quota
}

func (d *davFS) Mkdir(context.Context, string, fs.FileMode) error {
	return fs.ErrPermission
}

func (d *davFS) RemoveAll(context.Context, string) error {
	return fs.ErrPermission
}

func (d *davFS) Rename(context.Context, string, string) error {
	return fs.ErrPermission
}

func (d *davFS) Stat(ctx context.Context, name string) (fs.FileInfo, error) {
	rel, info, err := d.statVisible(ctx, name)
	if err != nil {
		return nil, err
	}
	return davFileInfo{info: info, rel: rel}, nil
}

func (d *davFS) OpenFile(ctx context.Context, name string, flag int, _ fs.FileMode) (xwebdav.File, error) {
	rel, info, err := d.statVisible(ctx, name)
	if err == nil {
		return &davFile{
			ctx:  ctx,
			dav:  d,
			rel:  rel,
			info: info,
		}, nil
	}
	if !errors.Is(err, fs.ErrNotExist) || !d.allowCreate || flag == 0 {
		return nil, err
	}
	return d.createLockNullFile(ctx, name)
}

// statVisible checks internal names, accessutil visibility, and locked private
// photo visibility before returning a resource's metadata.
func (d *davFS) statVisible(ctx context.Context, name string) (string, vfs.FileInfo, error) {
	rel, info, err := resolveReadPath(ctx, d.fsys, name)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return "", vfs.FileInfo{}, fs.ErrNotExist
		}
		if errors.Is(err, vfs.ErrPermissionDenied) {
			return "", vfs.FileInfo{}, fs.ErrPermission
		}
		return "", vfs.FileInfo{}, err
	}
	if info.IsDir {
		if rel != "" && !d.access.Visible(d.serial, rel) {
			return "", vfs.FileInfo{}, fs.ErrNotExist
		}
		return rel, info, nil
	}
	if !d.access.Check(d.serial, rel, accessutil.Read).Readable {
		return "", vfs.FileInfo{}, fs.ErrNotExist
	}
	if !d.visibility.Servable(d.serial, rel) {
		return "", vfs.FileInfo{}, fs.ErrNotExist
	}
	return rel, info, nil
}

// createLockNullFile creates a zero-byte file for RFC 4918 LOCK on a missing
// path, enforcing the same access, naming, ownership, and event rules as PUT.
func (d *davFS) createLockNullFile(ctx context.Context, name string) (xwebdav.File, error) {
	targetRel, err := validateNewPath(name)
	if err != nil {
		return nil, fs.ErrPermission
	}
	if isProtectedRoot(d.serial, targetRel) {
		return nil, fs.ErrPermission
	}
	check := d.access.Check(d.serial, targetRel, accessutil.Write)
	if !check.Readable {
		return nil, fs.ErrNotExist
	}
	if !check.Allowed {
		return nil, fs.ErrPermission
	}
	parent := parentDir(targetRel)
	if parent != "" {
		pInfo, err := d.fsys.Stat(ctx, parent)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				return nil, fs.ErrNotExist
			}
			return nil, err
		}
		if !pInfo.IsDir {
			return nil, fs.ErrPermission
		}
	}
	collide, err := hasCaseCollision(ctx, d.fsys, parent, path.Base(targetRel), "")
	if err != nil {
		return nil, err
	}
	if collide {
		return nil, fs.ErrExist
	}
	if err := d.fsys.Write(ctx, targetRel, bytes.NewReader(nil), vfs.WriteOptions{IfNoneMatch: "*"}); err != nil {
		if errors.Is(err, vfs.ErrConflict) {
			return nil, fs.ErrExist
		}
		return nil, err
	}
	accessutil.RecordOwner(ctx, d.deps.Database, d.access, d.serial, targetRel)
	if d.deps.EventBus != nil && !storageutil.IsOSMetadataName(path.Base(targetRel)) {
		d.deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         parent,
			DeviceSerial: d.serial,
		})
	}
	info, err := d.fsys.Stat(ctx, targetRel)
	if err != nil {
		return nil, err
	}
	return &davFile{
		ctx:  ctx,
		dav:  d,
		rel:  targetRel,
		info: info,
	}, nil
}

// davFile implements xwebdav.File and xwebdav.DeadPropsHolder without eagerly
// opening an underlying file handle during PROPFIND directory walks.
type davFile struct {
	ctx    context.Context
	dav    *davFS
	rel    string
	info   vfs.FileInfo
	opened vfs.File

	dirEntries []fs.FileInfo
	dirOffset  int
	dirLoaded  bool
}

func (f *davFile) ensureOpen() error {
	if f.opened != nil {
		return nil
	}
	if f.info.IsDir {
		return fs.ErrInvalid
	}
	vf, err := f.dav.fsys.Open(f.ctx, f.rel)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return fs.ErrNotExist
		}
		return err
	}
	f.opened = vf
	return nil
}

func (f *davFile) Read(p []byte) (int, error) {
	if err := f.ensureOpen(); err != nil {
		return 0, err
	}
	return f.opened.Read(p)
}

func (f *davFile) Seek(offset int64, whence int) (int64, error) {
	if err := f.ensureOpen(); err != nil {
		return 0, err
	}
	return f.opened.Seek(offset, whence)
}

func (f *davFile) Write([]byte) (int, error) {
	return 0, fs.ErrPermission
}

func (f *davFile) Close() error {
	if f.opened != nil {
		err := f.opened.Close()
		f.opened = nil
		return err
	}
	return nil
}

func (f *davFile) Stat() (fs.FileInfo, error) {
	return davFileInfo{info: f.info, rel: f.rel}, nil
}

func (f *davFile) Readdir(count int) ([]fs.FileInfo, error) {
	if !f.info.IsDir {
		return nil, fs.ErrInvalid
	}
	if !f.dirLoaded {
		entries, err := f.dav.fsys.List(f.ctx, f.rel, &vfs.ListFilter{SkipFolderSizes: true})
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				return nil, fs.ErrNotExist
			}
			return nil, err
		}
		visible := accessutil.VisibleChildren(accessutil.VisibleChildrenParams[vfs.FileInfo]{
			Access:   f.dav.access,
			Children: entries,
			Locate:   func(fi vfs.FileInfo) (string, string) { return f.dav.serial, fi.Path },
		}).Children

		out := make([]fs.FileInfo, 0, len(visible))
		for _, entry := range visible {
			entryName := strings.TrimSuffix(entry.Name, "/")
			if storageutil.IsInternalName(entryName) || isInternalPath(entry.Path) {
				continue
			}
			if !entry.IsDir && !f.dav.visibility.Servable(f.dav.serial, entry.Path) {
				continue
			}
			out = append(out, davFileInfo{info: entry, rel: accessutil.Canonical(entry.Path)})
		}
		f.dirEntries = out
		f.dirLoaded = true
	}
	if count <= 0 {
		rem := f.dirEntries[f.dirOffset:]
		f.dirOffset = len(f.dirEntries)
		return rem, nil
	}
	if f.dirOffset >= len(f.dirEntries) {
		return nil, io.EOF
	}
	end := min(f.dirOffset+count, len(f.dirEntries))
	batch := f.dirEntries[f.dirOffset:end]
	f.dirOffset = end
	return batch, nil
}

// DeadProps supplies live DAV properties that golang.org/x/net/webdav leaves
// unimplemented: RFC 4918 DAV:lockdiscovery (with per-user owner/token
// privacy), DAV:creationdate, and RFC 4331 DAV:quota-available-bytes /
// DAV:quota-used-bytes.
func (f *davFile) DeadProps() (map[xml.Name]xwebdav.Property, error) {
	props := make(map[xml.Name]xwebdav.Property, 4)

	// RFC 4918 DAV:lockdiscovery (always present so PROPFIND answers 200 OK).
	props[davLockDiscoveryProp] = xwebdav.Property{
		XMLName:  davLockDiscoveryProp,
		InnerXML: f.lockDiscoveryInnerXML(),
	}

	if !f.info.ModTime.IsZero() {
		props[davCreationDateProp] = xwebdav.Property{
			XMLName:  davCreationDateProp,
			InnerXML: []byte(f.info.ModTime.UTC().Format(time.RFC3339)),
		}
	}

	// RFC 4331 quota and free-space reporting, cached once per request on davFS.
	q := f.dav.driveQuota(f.ctx)
	if q.hasAvailable {
		props[davQuotaAvailableProp] = xwebdav.Property{
			XMLName:  davQuotaAvailableProp,
			InnerXML: []byte(strconv.FormatUint(q.availableBytes, 10)),
		}
	}
	if q.hasUsed {
		props[davQuotaUsedProp] = xwebdav.Property{
			XMLName:  davQuotaUsedProp,
			InnerXML: []byte(strconv.FormatUint(q.usedBytes, 10)),
		}
	}
	return props, nil
}

func (f *davFile) lockDiscoveryInnerXML() []byte {
	if f.dav.locks == nil {
		return nil
	}
	active := f.dav.locks.ActiveLocksFor(f.dav.viewerUserID, f.dav.serial, f.rel)
	if len(active) == 0 {
		return nil
	}
	var b strings.Builder
	for _, al := range active {
		depth := "infinity"
		if al.ZeroDepth {
			depth = "0"
		}
		isDirRoot := al.Root == "" || (al.Root == f.rel && f.info.IsDir)
		lockRootHref := davResourceHref(f.dav.prefix, al.Root, isDirRoot)

		b.WriteString(`<D:activelock xmlns:D="DAV:">`)
		b.WriteString(`<D:locktype><D:write/></D:locktype>`)
		b.WriteString(`<D:lockscope><D:exclusive/></D:lockscope>`)
		b.WriteString(`<D:depth>`)
		b.WriteString(depth)
		b.WriteString(`</D:depth>`)
		if al.OwnedByViewer && al.OwnerXML != "" {
			b.WriteString(`<D:owner>`)
			b.WriteString(al.OwnerXML)
			b.WriteString(`</D:owner>`)
		}
		b.WriteString(`<D:timeout>Second-`)
		b.WriteString(strconv.FormatInt(al.RemainingSeconds, 10))
		b.WriteString(`</D:timeout>`)
		if al.OwnedByViewer && al.Token != "" {
			b.WriteString(`<D:locktoken><D:href>`)
			_ = xml.EscapeText(&b, []byte(al.Token))
			b.WriteString(`</D:href></D:locktoken>`)
		}
		b.WriteString(`<D:lockroot><D:href>`)
		_ = xml.EscapeText(&b, []byte(lockRootHref))
		b.WriteString(`</D:href></D:lockroot>`)
		b.WriteString(`</D:activelock>`)
	}
	return []byte(b.String())
}

// Patch handles Finder and Windows File Explorer Win32 timestamp/attribute
// PROPPATCH sets, protects RFC 4331 quota properties, and rejects unknown dead
// properties with 403 Forbidden.
func (f *davFile) Patch(patches []xwebdav.Proppatch) ([]xwebdav.Propstat, error) {
	okStat := xwebdav.Propstat{Status: http.StatusOK}
	protectedStat := xwebdav.Propstat{
		Status:   http.StatusForbidden,
		XMLError: `<D:cannot-modify-protected-property xmlns:D="DAV:"/>`,
	}
	forbidStat := xwebdav.Propstat{Status: http.StatusForbidden}
	badStat := xwebdav.Propstat{Status: http.StatusBadRequest}

	canWrite := f.dav.access.Check(f.dav.serial, f.rel, accessutil.Write).Allowed

	for _, patch := range patches {
		for _, prop := range patch.Props {
			if prop.XMLName == davQuotaAvailableProp || prop.XMLName == davQuotaUsedProp {
				protectedStat.Props = append(protectedStat.Props, xwebdav.Property{XMLName: prop.XMLName})
				continue
			}
			if patch.Remove {
				forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
				continue
			}
			switch prop.XMLName {
			case win32LastModifiedTimeProp:
				parsed, err := parseDAVTime(strings.TrimSpace(string(prop.InnerXML)))
				if err != nil {
					badStat.Props = append(badStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				if !canWrite {
					forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				if !f.info.IsDir {
					updated, err := files.SetModifiedTime(files.SetModifiedTimeParams{
						Ctx:        f.ctx,
						Registry:   f.dav.deps.VFSRegistry,
						EventBus:   f.dav.deps.EventBus,
						Serial:     f.dav.serial,
						FilePath:   f.rel,
						ModifiedAt: parsed,
					})
					if err != nil {
						forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
						continue
					}
					f.info.ModTime = updated.ModTime
				}
				okStat.Props = append(okStat.Props, xwebdav.Property{XMLName: prop.XMLName})
			case win32CreationTimeProp, win32LastAccessTimeProp:
				if _, err := parseDAVTime(strings.TrimSpace(string(prop.InnerXML))); err != nil {
					badStat.Props = append(badStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				if !canWrite {
					forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				okStat.Props = append(okStat.Props, xwebdav.Property{XMLName: prop.XMLName})
			case win32FileAttributesProp:
				if !isValidWin32FileAttributes(strings.TrimSpace(string(prop.InnerXML))) {
					badStat.Props = append(badStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				if !canWrite {
					forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
					continue
				}
				okStat.Props = append(okStat.Props, xwebdav.Property{XMLName: prop.XMLName})
			default:
				forbidStat.Props = append(forbidStat.Props, xwebdav.Property{XMLName: prop.XMLName})
			}
		}
	}

	var stats []xwebdav.Propstat
	for _, st := range []xwebdav.Propstat{okStat, badStat, protectedStat, forbidStat} {
		if len(st.Props) > 0 {
			stats = append(stats, st)
		}
	}
	if len(stats) == 0 {
		stats = append(stats, xwebdav.Propstat{Status: http.StatusOK})
	}
	return stats, nil
}

func isValidWin32FileAttributes(raw string) bool {
	if raw == "" || len(raw) > 8 {
		return false
	}
	_, err := strconv.ParseUint(raw, 16, 32)
	return err == nil
}

func parseDAVTime(raw string) (time.Time, error) {
	for _, layout := range []string{http.TimeFormat, time.RFC1123, time.RFC1123Z, time.RFC3339} {
		if t, err := time.Parse(layout, raw); err == nil {
			return t.UTC(), nil
		}
	}
	return time.Time{}, errors.New("unrecognized modification time")
}

// davFileInfo wraps vfs.FileInfo to implement fs.FileInfo, xwebdav.ETager, and
// xwebdav.ContentTyper so PROPFIND never opens files on disk to guess MIME
// types or compute ETags.
type davFileInfo struct {
	info vfs.FileInfo
	rel  string
}

func (fi davFileInfo) Name() string {
	if fi.rel == "" {
		return ""
	}
	if name := strings.TrimSuffix(fi.info.Name, "/"); name != "" {
		return name
	}
	return path.Base(fi.rel)
}

func (fi davFileInfo) Size() int64 {
	if fi.info.IsDir {
		return 0
	}
	return fi.info.Size
}

func (fi davFileInfo) Mode() fs.FileMode {
	if fi.info.IsDir {
		return fs.ModeDir | 0o755
	}
	return 0o644
}

func (fi davFileInfo) ModTime() time.Time {
	return fi.info.ModTime
}

func (fi davFileInfo) IsDir() bool {
	return fi.info.IsDir
}

func (fi davFileInfo) Sys() any {
	return nil
}

func (fi davFileInfo) ETag(context.Context) (string, error) {
	if fi.info.IsDir {
		return "", xwebdav.ErrNotImplemented
	}
	return etagForInfo(fi.info), nil
}

func (fi davFileInfo) ContentType(context.Context) (string, error) {
	if fi.info.IsDir {
		return "httpd/unix-directory", nil
	}
	if ct := vfs.MimeTypeForName(fi.Name()); ct != "" {
		return ct, nil
	}
	return "application/octet-stream", nil
}
