package webdav

import (
	"context"
	"errors"
	"fmt"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/text/unicode/norm"
)

var (
	errInvalidName   = errors.New("invalid path segment")
	errForbiddenName = errors.New("reserved internal path")
)

// isInternalPath reports whether any segment of p is a Quark internal
// bookkeeping entry (such as .trash, .quark-versions, or .vfs-write-*).
func isInternalPath(p string) bool {
	rel := accessutil.Canonical(p)
	if rel == "" {
		return false
	}
	for _, seg := range strings.Split(rel, "/") {
		if storageutil.IsInternalName(seg) {
			return true
		}
	}
	return false
}

// isProtectedRoot reports whether rel on serial is a root that must never be
// deleted or moved over WebDAV: the drive root, users, groups, an account home
// root (users/<name>), or a group root (groups/<name>) (JN-FB-037).
func isProtectedRoot(serial, rel string) bool {
	rel = accessutil.Canonical(rel)
	if rel == "" {
		return true
	}
	if serial != "" {
		return false
	}
	return rel == authutil.UsersDirName ||
		rel == authutil.GroupsDirName ||
		accessutil.IsHomeRoot(serial, rel) ||
		accessutil.IsGroupRoot(serial, rel)
}

// validateNewPath checks every segment of a path being created or written over
// WebDAV, rejecting NUL, control characters, dot-segments, overlong names, and
// Quark internal bookkeeping names, and returns the Unicode NFC canonical path.
func validateNewPath(raw string) (string, error) {
	trimmed := strings.Trim(raw, "/")
	if trimmed == "" {
		return "", errInvalidName
	}
	parts := strings.Split(trimmed, "/")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part == "" || part == "." || part == ".." {
			return "", errInvalidName
		}
		if !utf8.ValidString(part) {
			return "", errInvalidName
		}
		for _, r := range part {
			if r < 0x20 || r == 0x7f || r == '\\' {
				return "", errInvalidName
			}
		}
		nfc := norm.NFC.String(part)
		if len(nfc) > storageutil.MaxFileNameBytes {
			return "", errInvalidName
		}
		if storageutil.IsInternalName(nfc) {
			return "", errForbiddenName
		}
		out = append(out, nfc)
	}
	return strings.Join(out, "/"), nil
}

// parentDir returns the canonical parent directory of rel, or "" for top-level
// entries.
func parentDir(rel string) string {
	rel = accessutil.Canonical(rel)
	if rel == "" {
		return ""
	}
	dir := path.Dir(rel)
	if dir == "." || dir == "/" {
		return ""
	}
	return dir
}

// resolveReadPath stats rel on fsys, falling back to Unicode NFC spelling when
// the exact path is not found so macOS NFD lookups find NFC files on disk.
func resolveReadPath(ctx context.Context, fsys vfs.VFS, raw string) (string, vfs.FileInfo, error) {
	rel := accessutil.Canonical(raw)
	if isInternalPath(rel) {
		return "", vfs.FileInfo{}, vfs.ErrNotFound
	}
	info, err := fsys.Stat(ctx, rel)
	if err == nil {
		return rel, info, nil
	}
	if !errors.Is(err, vfs.ErrNotFound) {
		return "", vfs.FileInfo{}, err
	}
	nfc := norm.NFC.String(rel)
	if nfc == rel || isInternalPath(nfc) {
		return "", vfs.FileInfo{}, vfs.ErrNotFound
	}
	info, err = fsys.Stat(ctx, nfc)
	if err != nil {
		return "", vfs.FileInfo{}, err
	}
	return nfc, info, nil
}

// hasCaseCollision reports whether parent contains a different entry whose
// Unicode-NFC case-folded name matches name. ignoreName allows same-entry
// case-only renames in the same directory.
func hasCaseCollision(ctx context.Context, fsys vfs.VFS, parent, name, ignoreName string) (bool, error) {
	entries, err := fsys.List(ctx, parent, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return false, nil
		}
		return false, err
	}
	folded := storageutil.FoldName(name)
	for _, entry := range entries {
		entryName := strings.TrimSuffix(entry.Name, "/")
		if storageutil.IsInternalName(entryName) {
			continue
		}
		if entryName == name || (ignoreName != "" && entryName == ignoreName) {
			continue
		}
		if storageutil.FoldName(entryName) == folded {
			return true, nil
		}
	}
	return false, nil
}

// statExact is Stat for a caller that is about to give rel its name. A drive
// that ignores case answers for projects when it holds Projects, so an entry
// the folder lists only under another case is [vfs.ErrNotFound] here, as it is
// on a drive that tells the two apart (#5817).
func statExact(ctx context.Context, fsys vfs.VFS, rel string) (vfs.FileInfo, error) {
	info, err := fsys.Stat(ctx, rel)
	if err != nil {
		return vfs.FileInfo{}, err
	}
	entries, err := fsys.List(ctx, parentDir(rel), &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return vfs.FileInfo{}, err
	}
	name := path.Base(rel)
	folded := storageutil.FoldName(name)
	otherCase := false
	for _, entry := range entries {
		entryName := strings.TrimSuffix(entry.Name, "/")
		if entryName == name {
			return info, nil
		}
		otherCase = otherCase || storageutil.FoldName(entryName) == folded
	}
	if otherCase {
		return vfs.FileInfo{}, vfs.ErrNotFound
	}
	return info, nil
}

// etagForInfo returns a strong HTTP/WebDAV ETag for info.
func etagForInfo(info vfs.FileInfo) string {
	if info.ContentHash != "" {
		return fmt.Sprintf("%q", info.ContentHash)
	}
	return fmt.Sprintf(`"%x-%x"`, info.ModTime.UnixNano(), info.Size)
}

// etagHeaderMatches evaluates an If-Match or If-None-Match header value against
// currentETag. When allowWeak is true (If-None-Match), weak comparison is used;
// when false (If-Match), strong comparison is used per RFC 9110 §8.8.3.2.
func etagHeaderMatches(header, currentETag string, allowWeak bool) bool {
	header = strings.TrimSpace(header)
	if header == "" {
		return false
	}
	if header == "*" {
		return currentETag != ""
	}
	if currentETag == "" {
		return false
	}
	curTag, curWeak := parseETag(currentETag)
	if !allowWeak && curWeak {
		return false
	}
	for _, part := range strings.Split(header, ",") {
		candidate := strings.TrimSpace(part)
		if candidate == "*" {
			return true
		}
		tag, weak := parseETag(candidate)
		if tag == "" {
			continue
		}
		if !allowWeak && weak {
			continue
		}
		if tag == curTag {
			return true
		}
	}
	return false
}

func parseETag(raw string) (opaque string, weak bool) {
	s := strings.TrimSpace(raw)
	if strings.HasPrefix(s, "W/") {
		weak = true
		s = strings.TrimPrefix(s, "W/")
	}
	if len(s) < 2 || s[0] != '"' || s[len(s)-1] != '"' {
		return "", false
	}
	return s[1 : len(s)-1], weak
}
