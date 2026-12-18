package videoperf

import (
	"context"
	"errors"
	"io"
	"path"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// CountingVFS wraps a vfs.VFS and records total bytes read per namespace path
// across all Open handles. It delegates optional host-backed VFS capabilities
// (HostPather, FileMover, TimeSetter) so real Quark video, thumbnail, and trim
// handlers run unchanged through it.
type CountingVFS struct {
	base vfs.VFS

	mu     sync.Mutex
	counts map[string]*atomic.Int64
	delays map[string]time.Duration
}

// NewCountingVFS returns a CountingVFS wrapping base.
func NewCountingVFS(base vfs.VFS) *CountingVFS {
	return &CountingVFS{
		base:   base,
		counts: make(map[string]*atomic.Int64),
		delays: make(map[string]time.Duration),
	}
}

func normalizeVFSPath(p string) string {
	return strings.TrimPrefix(path.Clean("/"+p), "/")
}

func (c *CountingVFS) counterFor(p string) *atomic.Int64 {
	key := normalizeVFSPath(p)
	c.mu.Lock()
	defer c.mu.Unlock()
	ctr, ok := c.counts[key]
	if !ok {
		ctr = &atomic.Int64{}
		c.counts[key] = ctr
	}
	return ctr
}

// SetReadDelay injects a per-Read/ReadAt pause for p so cancellation tests can
// deterministically observe an in-flight job before sending DELETE /jobs/{id}.
// Pass 0 to clear.
func (c *CountingVFS) SetReadDelay(p string, d time.Duration) {
	key := normalizeVFSPath(p)
	c.mu.Lock()
	defer c.mu.Unlock()
	if d <= 0 {
		delete(c.delays, key)
		return
	}
	c.delays[key] = d
}

func (c *CountingVFS) delayFor(p string) time.Duration {
	key := normalizeVFSPath(p)
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.delays[key]
}

// BytesRead returns total bytes read from p since creation or the last reset.
func (c *CountingVFS) BytesRead(p string) int64 {
	key := normalizeVFSPath(p)
	c.mu.Lock()
	ctr := c.counts[key]
	c.mu.Unlock()
	if ctr == nil {
		return 0
	}
	return ctr.Load()
}

// ResetPath zeroes the byte counter for p.
func (c *CountingVFS) ResetPath(p string) {
	key := normalizeVFSPath(p)
	c.mu.Lock()
	ctr := c.counts[key]
	c.mu.Unlock()
	if ctr != nil {
		ctr.Store(0)
	}
}

// ResetAll zeroes all recorded byte counters.
func (c *CountingVFS) ResetAll() {
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, ctr := range c.counts {
		ctr.Store(0)
	}
}

// List delegates to the underlying VFS.
func (c *CountingVFS) List(ctx context.Context, p string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	return c.base.List(ctx, p, filter)
}

// Stat delegates to the underlying VFS.
func (c *CountingVFS) Stat(ctx context.Context, p string) (vfs.FileInfo, error) {
	return c.base.Stat(ctx, p)
}

// Open opens p in the underlying VFS and wraps the handle to count bytes read.
func (c *CountingVFS) Open(ctx context.Context, p string) (vfs.File, error) {
	f, err := c.base.Open(ctx, p)
	if err != nil {
		return nil, err
	}
	return &countingFile{
		File:  f,
		count: c.counterFor(p),
		delay: c.delayFor(p),
	}, nil
}

// Write delegates to the underlying VFS.
func (c *CountingVFS) Write(ctx context.Context, p string, r io.Reader, opts vfs.WriteOptions) error {
	return c.base.Write(ctx, p, r, opts)
}

// Delete delegates to the underlying VFS.
func (c *CountingVFS) Delete(ctx context.Context, p string, opts vfs.DeleteOptions) error {
	return c.base.Delete(ctx, p, opts)
}

// MkdirAll delegates to the underlying VFS.
func (c *CountingVFS) MkdirAll(ctx context.Context, p string) error {
	return c.base.MkdirAll(ctx, p)
}

// Move delegates to the underlying VFS.
func (c *CountingVFS) Move(ctx context.Context, src, dst string) error {
	return c.base.Move(ctx, src, dst)
}

// Copy delegates to the underlying VFS.
func (c *CountingVFS) Copy(ctx context.Context, src, dst string, opts vfs.CopyOptions) error {
	return c.base.Copy(ctx, src, dst, opts)
}

// Watch delegates to the underlying VFS.
func (c *CountingVFS) Watch(ctx context.Context, p string) (<-chan vfs.WatchEvent, error) {
	return c.base.Watch(ctx, p)
}

// HostPath implements vfs.HostPather by delegating to the wrapped VFS.
func (c *CountingVFS) HostPath(ctx context.Context, p string) (string, error) {
	hp, ok := c.base.(vfs.HostPather)
	if !ok {
		return "", vfs.ErrNotFound
	}
	return hp.HostPath(ctx, p)
}

// MoveFileIn implements vfs.FileMover by delegating to the wrapped VFS.
func (c *CountingVFS) MoveFileIn(ctx context.Context, srcAbs, dst string, opts vfs.WriteOptions) error {
	fm, ok := c.base.(vfs.FileMover)
	if !ok {
		return errors.New("counting vfs: underlying VFS does not support MoveFileIn")
	}
	return fm.MoveFileIn(ctx, srcAbs, dst, opts)
}

// StagingDir implements vfs.FileMover by delegating to the wrapped VFS.
func (c *CountingVFS) StagingDir(ctx context.Context, name string) (string, error) {
	fm, ok := c.base.(vfs.FileMover)
	if !ok {
		return "", errors.New("counting vfs: underlying VFS does not support StagingDir")
	}
	return fm.StagingDir(ctx, name)
}

// SetModTime implements vfs.TimeSetter by delegating to the wrapped VFS.
func (c *CountingVFS) SetModTime(ctx context.Context, p string, modTime time.Time) error {
	ts, ok := c.base.(vfs.TimeSetter)
	if !ok {
		return errors.New("counting vfs: underlying VFS does not support SetModTime")
	}
	return ts.SetModTime(ctx, p, modTime)
}

type countingFile struct {
	vfs.File
	count *atomic.Int64
	delay time.Duration
}

func (f *countingFile) Read(p []byte) (int, error) {
	if f.delay > 0 {
		time.Sleep(f.delay)
	}
	n, err := f.File.Read(p)
	if n > 0 {
		f.count.Add(int64(n))
	}
	return n, err
}

func (f *countingFile) ReadAt(p []byte, off int64) (int, error) {
	if f.delay > 0 {
		time.Sleep(f.delay)
	}
	n, err := f.File.ReadAt(p, off)
	if n > 0 {
		f.count.Add(int64(n))
	}
	return n, err
}
