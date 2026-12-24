package vfstest

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/internal/hostfs"
)

// memEntry holds the data and metadata for a MemVFS entry.
type memEntry struct {
	data []byte
	info vfs.FileInfo
}

// bytesFile is the [vfs.File] MemVFS hands out over content held in memory.
type bytesFile struct {
	*bytes.Reader
}

func (bytesFile) Close() error { return nil }

func readBounded(r io.Reader) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(r, vfs.MaxInMemoryWriteBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > vfs.MaxInMemoryWriteBytes {
		return nil, vfs.ErrTooLarge
	}
	return data, nil
}

func hashBytes(data []byte) string {
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:])
}

// List returns entries in the given directory.
func (m *MemVFS) List(ctx context.Context, path string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	dir := hostfs.CleanPath(path)

	if dir != "" && !m.dirs[dir] {
		return nil, vfs.ErrNotFound
	}

	recursive := filter != nil && filter.Recursive
	seen := make(map[string]bool)
	var results []vfs.FileInfo

	prefix := dir
	if prefix != "" {
		prefix += "/"
	}

	for p, entry := range m.files {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}

		if !strings.HasPrefix(p, prefix) {
			continue
		}

		rel := strings.TrimPrefix(p, prefix)
		if rel == "" {
			continue
		}

		if !recursive && strings.Contains(rel, "/") {
			continue
		}

		if filter != nil && filter.AfterPath != "" && p <= filter.AfterPath {
			continue
		}

		if filter != nil && filter.MimePrefix != "" {
			if !strings.HasPrefix(entry.info.MimeType, filter.MimePrefix) {
				continue
			}
		}

		if seen[p] {
			continue
		}
		seen[p] = true
		results = append(results, entry.info)

		if filter != nil && filter.MaxResults > 0 && len(results) >= filter.MaxResults {
			return results, nil
		}
	}

	for d := range m.dirs {
		if d == "" {
			continue
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}

		if !strings.HasPrefix(d, prefix) {
			continue
		}

		rel := strings.TrimPrefix(d, prefix)
		if rel == "" {
			continue
		}

		if !recursive && strings.Contains(rel, "/") {
			continue
		}

		if filter != nil && filter.AfterPath != "" && d <= filter.AfterPath {
			continue
		}

		if seen[d] {
			continue
		}
		seen[d] = true

		parts := strings.Split(d, "/")
		name := parts[len(parts)-1]
		info := vfs.FileInfo{
			Name:      name,
			Path:      d,
			IsDir:     true,
			ModTime:   time.Time{},
			Namespace: m.namespaceID,
		}
		results = append(results, info)

		if filter != nil && filter.MaxResults > 0 && len(results) >= filter.MaxResults {
			return results, nil
		}
	}

	return results, nil
}

// Stat returns file metadata for the given path.
func (m *MemVFS) Stat(ctx context.Context, path string) (vfs.FileInfo, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	p := hostfs.CleanPath(path)

	if entry, ok := m.files[p]; ok {
		return entry.info, nil
	}
	if m.dirs[p] {
		parts := strings.Split(p, "/")
		name := parts[len(parts)-1]
		if p == "" {
			name = ""
		}
		return vfs.FileInfo{
			Name:      name,
			Path:      p,
			IsDir:     true,
			Namespace: m.namespaceID,
		}, nil
	}
	return vfs.FileInfo{}, vfs.ErrNotFound
}

// Open opens the file at the given path for reading.
func (m *MemVFS) Open(ctx context.Context, path string) (vfs.File, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	p := hostfs.CleanPath(path)
	entry, ok := m.files[p]
	if !ok {
		if m.dirs[p] {
			return nil, vfs.ErrIsDirectory
		}
		return nil, vfs.ErrNotFound
	}
	return bytesFile{bytes.NewReader(entry.data)}, nil
}

// Write writes the content of r to the given path.
func (m *MemVFS) Write(ctx context.Context, path string, r io.Reader, opts vfs.WriteOptions) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	p := hostfs.CleanPath(path)

	if opts.IfNoneMatch == "*" {
		if _, ok := m.files[p]; ok {
			return vfs.ErrConflict
		}
	} else if opts.IfMatch != "" {
		if entry, ok := m.files[p]; !ok || !strings.EqualFold(hashBytes(entry.data), opts.IfMatch) {
			return vfs.ErrPreconditionFailed
		}
	}

	data, err := readBounded(r)
	if err != nil {
		return err
	}

	parts := strings.Split(p, "/")
	for i := 1; i < len(parts); i++ {
		parentPath := strings.Join(parts[:i], "/")
		m.dirs[parentPath] = true
	}

	mimeType := opts.ContentType
	if mimeType == "" {
		mimeType = vfs.MimeTypeForName(p)
	}

	name := parts[len(parts)-1]
	info := vfs.FileInfo{
		Name:        name,
		Path:        p,
		Size:        int64(len(data)),
		IsDir:       false,
		MimeType:    mimeType,
		ModTime:     time.Now(),
		ContentHash: hashBytes(data),
		Namespace:   m.namespaceID,
	}

	m.files[p] = memEntry{data: data, info: info}
	return nil
}

// Delete removes the file or directory at the given path. The root is
// vfs.ErrPermissionDenied.
func (m *MemVFS) Delete(ctx context.Context, path string, opts vfs.DeleteOptions) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	p := hostfs.CleanPath(path)
	if p == "" {
		return vfs.ErrPermissionDenied
	}

	if _, ok := m.files[p]; ok {
		delete(m.files, p)
		return nil
	}

	if !m.dirs[p] {
		return vfs.ErrNotFound
	}

	prefix := p + "/"

	if opts.Recursive {
		for fp := range m.files {
			if strings.HasPrefix(fp, prefix) {
				delete(m.files, fp)
			}
		}
		for dp := range m.dirs {
			if strings.HasPrefix(dp, prefix) {
				delete(m.dirs, dp)
			}
		}
		delete(m.dirs, p)
		return nil
	}

	for fp := range m.files {
		if strings.HasPrefix(fp, prefix) {
			return vfs.ErrNotEmpty
		}
	}
	for dp := range m.dirs {
		if strings.HasPrefix(dp, prefix) {
			return vfs.ErrNotEmpty
		}
	}

	delete(m.dirs, p)
	return nil
}

// MkdirAll creates the directory at the given path, including all parents.
func (m *MemVFS) MkdirAll(ctx context.Context, path string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	p := hostfs.CleanPath(path)
	parts := strings.Split(p, "/")
	for i := 1; i <= len(parts); i++ {
		dirPath := strings.Join(parts[:i], "/")
		m.dirs[dirPath] = true
	}
	return nil
}

// Move relocates src to dst within the MemVFS.
func (m *MemVFS) Move(_ context.Context, src, dst string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	s := hostfs.CleanPath(src)
	d := hostfs.CleanPath(dst)

	if entry, ok := m.files[s]; ok {
		entry.info.Path = d
		entry.info.Name = filepath.Base(d)
		m.files[d] = entry
		delete(m.files, s)
		return nil
	}

	if !m.dirs[s] {
		return vfs.ErrNotFound
	}

	prefix := s + "/"
	for fp, entry := range m.files {
		if strings.HasPrefix(fp, prefix) {
			rel := strings.TrimPrefix(fp, prefix)
			newPath := d + "/" + rel
			entry.info.Path = newPath
			entry.info.Name = filepath.Base(newPath)
			m.files[newPath] = entry
			delete(m.files, fp)
		}
	}
	for dp := range m.dirs {
		if strings.HasPrefix(dp, prefix) {
			rel := strings.TrimPrefix(dp, prefix)
			m.dirs[d+"/"+rel] = true
			delete(m.dirs, dp)
		}
	}
	delete(m.dirs, s)
	m.dirs[d] = true
	return nil
}

// Copy copies the file at src to dst through Write.
func (m *MemVFS) Copy(ctx context.Context, src, dst string, opts vfs.CopyOptions) error {
	return vfs.CopyBetween(ctx, m, src, m, dst, opts)
}

// Watch is not supported by MemVFS and always returns vfs.ErrWatchNotSupported.
func (m *MemVFS) Watch(ctx context.Context, path string) (<-chan vfs.WatchEvent, error) {
	return nil, vfs.ErrWatchNotSupported
}
