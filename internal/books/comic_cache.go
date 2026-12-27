package books

// cspell:ignore archiveutil cbzutil comicinfo

import (
	"container/list"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/archiveutil"
	"github.com/autobutler-org/quark/pkg/util/cbzutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// DefaultComicCacheBytes is the default on-disk byte cap for extracted
	// sequential comic archives (.cbr, .cb7, .cbt).
	DefaultComicCacheBytes int64 = 512 << 20 // 512 MiB

	comicCacheVersion      = "v1"
	comicCacheManifestFile = "manifest.json"
	comicStagingPrefix     = ".staging-"
)

// ComicCache extracts sequential/solid comic archives (.cbr, .cb7, .cbt) once
// in archive order into a bounded on-disk LRU cache and serves page requests
// directly from disk (#4910).
//
// Each cache entry is keyed by the comic's drive serial, canonical path, size,
// modification time, and content hash so replacing a file never serves stale
// pages.
// Concurrent requests for the same uncached comic coalesce via per-key
// singleflight so the archive is decompressed only once. Total cached bytes on
// disk never exceed maxBytes; least recently read comics are evicted first.
type ComicCache struct {
	dir      string
	maxBytes int64
	limits   cbzutil.Limits

	mu          sync.Mutex
	initialized bool
	lru         *list.List // front = MRU, back = LRU; elements hold *cachedComicEntry
	entries     map[string]*list.Element
	totalBytes  int64
	inflight    map[string]*comicExtractCall
	extracts    atomic.Int64
}

type cachedComicEntry struct {
	key      string
	dir      string
	bytes    int64
	comic    *cbzutil.Comic
	lastUsed time.Time
}

type cachedComicManifest struct {
	Comic      cbzutil.Comic `json:"comic"`
	TotalBytes int64         `json:"totalBytes"`
}

type comicExtractCall struct {
	done   chan struct{}
	comic  *cbzutil.Comic
	cached bool
	err    error
}

// NewDefaultComicCache constructs a [ComicCache] in the state
// directory with [DefaultComicCacheBytes].
func NewDefaultComicCache() *ComicCache {
	return NewComicCache(filepath.Join(storageutil.GetStateDir(), storageutil.CacheDirName, "comics"), DefaultComicCacheBytes)
}

// NewComicCache constructs a [ComicCache] rooted at dir capped at maxBytes.
// A non-positive maxBytes falls back to [DefaultComicCacheBytes].
func NewComicCache(dir string, maxBytes int64) *ComicCache {
	if maxBytes <= 0 {
		maxBytes = DefaultComicCacheBytes
	}
	return &ComicCache{
		dir:      dir,
		maxBytes: maxBytes,
		lru:      list.New(),
		entries:  make(map[string]*list.Element),
		inflight: make(map[string]*comicExtractCall),
	}
}

// TotalBytes returns the total number of bytes currently held by committed
// entries in the cache.
func (c *ComicCache) TotalBytes() int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := c.ensureInitializedLocked(); err != nil {
		return 0
	}
	return c.totalBytes
}

// Extractions returns the number of full archive extraction passes performed by
// this cache instance.
func (c *ComicCache) Extractions() int64 {
	return c.extracts.Load()
}

// CachedKeys returns the cache keys currently resident in MRU-to-LRU order.
func (c *ComicCache) CachedKeys() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := c.ensureInitializedLocked(); err != nil {
		return nil
	}
	keys := make([]string, 0, c.lru.Len())
	for e := c.lru.Front(); e != nil; e = e.Next() {
		keys = append(keys, e.Value.(*cachedComicEntry).key)
	}
	return keys
}

// OpenManifest returns the comic's manifest, populating the bounded page cache
// on a miss in a single sequential pass through the archive.
func (c *ComicCache) OpenManifest(ctx context.Context, fsys vfs.VFS, serial, relPath string, info vfs.FileInfo) (*cbzutil.Comic, error) {
	comic, _, err := c.ensureComic(ctx, fsys, serial, relPath, info)
	if err != nil {
		return nil, err
	}
	return comic, nil
}

// OpenPage opens a single page image of the comic, serving directly from the
// bounded on-disk LRU cache when cached and populating the cache once on miss.
func (c *ComicCache) OpenPage(ctx context.Context, fsys vfs.VFS, serial, relPath string, info vfs.FileInfo, index int) (cbzutil.PageResult, error) {
	if index < 0 {
		return cbzutil.PageResult{}, fmt.Errorf("%w: %d", cbzutil.ErrNoPage, index)
	}
	key := comicCacheKey(serial, relPath, info)
	if res, ok, err := c.openCachedPage(key, index); ok || err != nil {
		return res, err
	}

	comic, cached, err := c.ensureComic(ctx, fsys, serial, relPath, info)
	if err != nil {
		return cbzutil.PageResult{}, err
	}
	if index >= len(comic.Pages) {
		return cbzutil.PageResult{}, fmt.Errorf("%w: %d", cbzutil.ErrNoPage, index)
	}
	if cached {
		if res, ok, err := c.openCachedPage(key, index); ok || err != nil {
			return res, err
		}
	}
	return streamArchiveComicPage(ctx, fsys, relPath, comic.Pages[index])
}

func (c *ComicCache) openCachedPage(key string, index int) (cbzutil.PageResult, bool, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := c.ensureInitializedLocked(); err != nil {
		return cbzutil.PageResult{}, false, err
	}
	elem, ok := c.entries[key]
	if !ok {
		return cbzutil.PageResult{}, false, nil
	}
	entry := elem.Value.(*cachedComicEntry)
	c.touchLocked(elem)
	if index < 0 || index >= len(entry.comic.Pages) {
		return cbzutil.PageResult{}, true, fmt.Errorf("%w: %d", cbzutil.ErrNoPage, index)
	}
	page := entry.comic.Pages[index]
	f, err := os.Open(filepath.Join(entry.dir, comicPageFileName(index)))
	if err != nil {
		// Cache file vanished externally; drop the stale entry so the caller re-extracts.
		c.removeEntryLocked(elem)
		return cbzutil.PageResult{}, false, nil
	}
	return cbzutil.PageResult{Page: page, Reader: f}, true, nil
}

func (c *ComicCache) ensureComic(ctx context.Context, fsys vfs.VFS, serial, relPath string, info vfs.FileInfo) (*cbzutil.Comic, bool, error) {
	key := comicCacheKey(serial, relPath, info)
	for {
		c.mu.Lock()
		if err := c.ensureInitializedLocked(); err != nil {
			c.mu.Unlock()
			return nil, false, err
		}
		if elem, ok := c.entries[key]; ok {
			c.touchLocked(elem)
			comic := elem.Value.(*cachedComicEntry).comic
			c.mu.Unlock()
			return comic, true, nil
		}
		if call, ok := c.inflight[key]; ok {
			c.mu.Unlock()
			select {
			case <-call.done:
			case <-ctx.Done():
				return nil, false, ctx.Err()
			}
			if call.err == nil {
				if call.cached {
					continue
				}
				return call.comic, false, nil
			}
			// If the leader was cancelled by its own caller while our context
			// is still active, retry and extract ourselves.
			if errors.Is(call.err, context.Canceled) && ctx.Err() == nil {
				continue
			}
			return nil, false, call.err
		}

		call := &comicExtractCall{done: make(chan struct{})}
		c.inflight[key] = call
		c.mu.Unlock()

		comic, cached, err := c.extractAndCommit(ctx, fsys, relPath, key)

		c.mu.Lock()
		call.comic = comic
		call.cached = cached
		call.err = err
		delete(c.inflight, key)
		close(call.done)
		c.mu.Unlock()

		return comic, cached, err
	}
}

func (c *ComicCache) extractAndCommit(ctx context.Context, fsys vfs.VFS, relPath, key string) (*cbzutil.Comic, bool, error) {
	c.extracts.Add(1)

	stagingDir := filepath.Join(c.dir, comicStagingPrefix+key+"-"+rand.Text())
	if err := os.MkdirAll(stagingDir, 0o755); err != nil {
		return nil, false, fmt.Errorf("create comic cache staging dir: %w", err)
	}
	committed := false
	defer func() {
		if !committed {
			_ = os.RemoveAll(stagingDir)
		}
	}()

	type stagedPage struct {
		page    cbzutil.Page
		rawFile string
	}

	var (
		staged         []stagedPage
		stagedBytes    int64
		overCap        bool
		comicInfoDepth = math.MaxInt
		comicMeta      cbzutil.Metadata
		comicRTL       bool
	)

	walkErr := archiveutil.WalkCapped(ctx, fsys, relPath, comicArchiveLimits(), func(e archiveutil.Entry) error {
		if e.IsDir || e.IsLink || cbzutil.IsIgnoredEntry(e.Name) {
			return nil
		}
		base := path.Base(e.Name)
		depth := strings.Count(e.Name, "/") + 1
		if strings.EqualFold(base, "ComicInfo.xml") && depth < comicInfoDepth {
			rc, err := e.Open()
			if err != nil {
				return err
			}
			meta, rtl, parseErr := cbzutil.ParseComicInfo(rc, c.limits)
			_ = rc.Close()
			if parseErr != nil {
				if isFatalArchiveError(parseErr) || errors.Is(parseErr, cbzutil.ErrTooLarge) {
					return parseErr
				}
				return nil
			}
			comicMeta = meta
			comicRTL = rtl
			comicInfoDepth = depth
			return nil
		}

		mediaType, ok := cbzutil.ImageMediaType(e.Name)
		if !ok {
			return nil
		}

		rc, err := e.Open()
		if err != nil {
			return err
		}
		defer func() { _ = rc.Close() }()

		var written int64
		var rawFile string
		if !overCap {
			rawFile = fmt.Sprintf("raw%06d", len(staged))
			dstPath := filepath.Join(stagingDir, rawFile)
			dst, err := os.OpenFile(dstPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
			if err != nil {
				return fmt.Errorf("create staged comic page: %w", err)
			}
			written, err = io.Copy(dst, rc)
			closeErr := dst.Close()
			if err != nil {
				return err
			}
			if closeErr != nil {
				return fmt.Errorf("close staged comic page: %w", closeErr)
			}
			stagedBytes += written
			if stagedBytes > c.maxBytes {
				// Comic exceeds the entire cache budget; drop staged page files
				// so disk usage stays bounded and continue validating remaining
				// entries without caching.
				overCap = true
				for _, prev := range staged {
					if prev.rawFile != "" {
						_ = os.Remove(filepath.Join(stagingDir, prev.rawFile))
					}
				}
				_ = os.Remove(dstPath)
				rawFile = ""
			}
		} else {
			written, err = io.Copy(io.Discard, rc)
			if err != nil {
				return err
			}
		}

		staged = append(staged, stagedPage{
			page: cbzutil.Page{
				Part:      e.Name,
				Name:      base,
				MediaType: mediaType,
				Size:      written,
			},
			rawFile: rawFile,
		})
		return nil
	})
	if walkErr != nil {
		return nil, false, normalizeArchiveComicError(ctx, walkErr)
	}

	slices.SortFunc(staged, func(a, b stagedPage) int {
		return cbzutil.CompareNaturalPaths(a.page.Part, b.page.Part)
	})
	pages := make([]cbzutil.Page, len(staged))
	for i := range staged {
		staged[i].page.Index = i
		pages[i] = staged[i].page
	}
	comic := &cbzutil.Comic{
		Metadata:    comicMeta,
		Pages:       pages,
		RightToLeft: comicRTL,
	}

	if overCap {
		return comic, false, nil
	}

	for i, sp := range staged {
		if err := os.Rename(filepath.Join(stagingDir, sp.rawFile), filepath.Join(stagingDir, comicPageFileName(i))); err != nil {
			return nil, false, fmt.Errorf("rename staged comic page: %w", err)
		}
	}

	manifestBytes, err := json.Marshal(cachedComicManifest{
		Comic:      *comic,
		TotalBytes: stagedBytes,
	})
	if err != nil {
		return nil, false, fmt.Errorf("marshal comic manifest: %w", err)
	}
	totalBytes := stagedBytes + int64(len(manifestBytes))
	if totalBytes > c.maxBytes {
		return comic, false, nil
	}
	manifestBytes, err = json.Marshal(cachedComicManifest{
		Comic:      *comic,
		TotalBytes: totalBytes,
	})
	if err != nil {
		return nil, false, fmt.Errorf("marshal comic manifest: %w", err)
	}
	totalBytes = stagedBytes + int64(len(manifestBytes))
	if totalBytes > c.maxBytes {
		return comic, false, nil
	}
	if err := os.WriteFile(filepath.Join(stagingDir, comicCacheManifestFile), manifestBytes, 0o644); err != nil {
		return nil, false, fmt.Errorf("write comic manifest: %w", err)
	}

	finalDir := filepath.Join(c.dir, key)
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := c.ensureInitializedLocked(); err != nil {
		return nil, false, err
	}
	if existing, ok := c.entries[key]; ok {
		c.touchLocked(existing)
		return existing.Value.(*cachedComicEntry).comic, true, nil
	}
	c.evictForLocked(totalBytes)
	_ = os.RemoveAll(finalDir)
	if err := os.Rename(stagingDir, finalDir); err != nil {
		return nil, false, fmt.Errorf("commit comic cache entry: %w", err)
	}
	committed = true
	entry := &cachedComicEntry{
		key:      key,
		dir:      finalDir,
		bytes:    totalBytes,
		comic:    comic,
		lastUsed: time.Now(),
	}
	elem := c.lru.PushFront(entry)
	c.entries[key] = elem
	c.totalBytes += totalBytes
	return comic, true, nil
}

func (c *ComicCache) ensureInitializedLocked() error {
	if c.initialized {
		return nil
	}
	if err := os.MkdirAll(c.dir, 0o755); err != nil {
		return fmt.Errorf("create comic cache dir: %w", err)
	}
	dirEntries, err := os.ReadDir(c.dir)
	if err != nil {
		return fmt.Errorf("read comic cache dir: %w", err)
	}
	var loaded []*cachedComicEntry
	for _, de := range dirEntries {
		name := de.Name()
		full := filepath.Join(c.dir, name)
		if strings.HasPrefix(name, comicStagingPrefix) || !de.IsDir() {
			_ = os.RemoveAll(full)
			continue
		}
		entry, ok := loadCachedComicDir(name, full)
		if !ok {
			_ = os.RemoveAll(full)
			continue
		}
		loaded = append(loaded, entry)
	}
	// Oldest first so PushFront leaves the most recently used entry at the front.
	slices.SortFunc(loaded, func(a, b *cachedComicEntry) int {
		return a.lastUsed.Compare(b.lastUsed)
	})
	for _, entry := range loaded {
		elem := c.lru.PushFront(entry)
		c.entries[entry.key] = elem
		c.totalBytes += entry.bytes
	}
	c.evictForLocked(0)
	c.initialized = true
	return nil
}

func (c *ComicCache) touchLocked(elem *list.Element) {
	entry := elem.Value.(*cachedComicEntry)
	now := time.Now()
	if now.Sub(entry.lastUsed) > time.Second {
		_ = os.Chtimes(filepath.Join(entry.dir, comicCacheManifestFile), now, now)
	}
	entry.lastUsed = now
	c.lru.MoveToFront(elem)
}

func (c *ComicCache) evictForLocked(incoming int64) {
	for c.lru.Len() > 0 && c.totalBytes+incoming > c.maxBytes {
		victim := c.lru.Back()
		c.removeEntryLocked(victim)
	}
}

func (c *ComicCache) removeEntryLocked(elem *list.Element) {
	entry := elem.Value.(*cachedComicEntry)
	c.lru.Remove(elem)
	delete(c.entries, entry.key)
	c.totalBytes -= entry.bytes
	if c.totalBytes < 0 {
		c.totalBytes = 0
	}
	_ = os.RemoveAll(entry.dir)
}

func loadCachedComicDir(key, dir string) (*cachedComicEntry, bool) {
	manifestPath := filepath.Join(dir, comicCacheManifestFile)
	fi, err := os.Stat(manifestPath)
	if err != nil {
		return nil, false
	}
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return nil, false
	}
	var m cachedComicManifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, false
	}
	if m.Comic.Pages == nil {
		m.Comic.Pages = []cbzutil.Page{}
	}
	total := m.TotalBytes
	if total <= 0 {
		total = fi.Size()
		for i := range m.Comic.Pages {
			pfi, err := os.Stat(filepath.Join(dir, comicPageFileName(i)))
			if err != nil {
				return nil, false
			}
			total += pfi.Size()
		}
	}
	comic := m.Comic
	return &cachedComicEntry{
		key:      key,
		dir:      dir,
		bytes:    total,
		comic:    &comic,
		lastUsed: fi.ModTime(),
	}, true
}

func comicCacheKey(serial, relPath string, info vfs.FileInfo) string {
	h := sha256.Sum256(fmt.Appendf(nil, "%s:%s:%s:%d:%d:%s",
		comicCacheVersion, serial, accessutil.Canonical(relPath),
		info.Size, info.ModTime.UnixNano(), info.ContentHash))
	return fmt.Sprintf("%x", h)
}

func comicPageFileName(index int) string {
	return fmt.Sprintf("p%06d", index)
}

func comicArchiveLimits() archiveutil.Limits {
	return archiveutil.Limits{
		MaxEntries:    cbzutil.MaxEntries,
		MaxEntryBytes: cbzutil.MaxPageBytes,
		MaxTotalBytes: cbzutil.MaxArchiveTotalBytes,
		MaxDepth:      cbzutil.MaxPathDepth,
	}
}

func isFatalArchiveError(err error) bool {
	var encrypted *archiveutil.EncryptedError
	var limit *archiveutil.LimitError
	var unsafe *archiveutil.UnsafeEntryError
	return errors.As(err, &encrypted) || errors.As(err, &limit) || errors.As(err, &unsafe)
}

// normalizeArchiveComicError preserves context cancellation, missing-file,
// encryption, and limit errors while normalizing format/corruption decode
// errors from the archive layer to [cbzutil.ErrMalformed].
func normalizeArchiveComicError(ctx context.Context, err error) error {
	if err == nil {
		return nil
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) || errors.Is(err, vfs.ErrPermissionDenied) {
		return ErrNoBook
	}
	if isFatalArchiveError(err) || errors.Is(err, cbzutil.ErrTooLarge) || errors.Is(err, cbzutil.ErrMalformed) {
		return err
	}
	return fmt.Errorf("%w: %v", cbzutil.ErrMalformed, err)
}

// streamArchiveComicPage streams one page directly out of a sequential archive
// without buffering the archive or page in memory. Used only when a single
// comic's uncompressed size exceeds the cache byte cap.
func streamArchiveComicPage(ctx context.Context, fsys vfs.VFS, relPath string, page cbzutil.Page) (cbzutil.PageResult, error) {
	pr, pw := io.Pipe()
	walkCtx, cancel := context.WithCancel(ctx)
	firstReady := make(chan error, 1)

	go func() {
		found := false
		sentReady := false
		signalReady := func(err error) {
			if !sentReady {
				sentReady = true
				firstReady <- err
			}
		}

		err := archiveutil.WalkCapped(walkCtx, fsys, relPath, comicArchiveLimits(), func(e archiveutil.Entry) error {
			if e.IsDir || e.IsLink || e.Name != page.Part {
				return nil
			}
			rc, err := e.Open()
			if err != nil {
				return err
			}
			defer func() { _ = rc.Close() }()
			found = true

			var first [1]byte
			n, readErr := rc.Read(first[:])
			if readErr != nil && !errors.Is(readErr, io.EOF) {
				return readErr
			}
			signalReady(nil)
			if n > 0 {
				if _, wErr := pw.Write(first[:n]); wErr != nil {
					return wErr
				}
			}
			if !errors.Is(readErr, io.EOF) {
				if _, copyErr := io.Copy(pw, rc); copyErr != nil {
					return copyErr
				}
			}
			return fs.SkipAll
		})
		if err != nil {
			norm := normalizeArchiveComicError(walkCtx, err)
			signalReady(norm)
			_ = pw.CloseWithError(norm)
			return
		}
		if !found {
			notFound := fmt.Errorf("%w: %d", cbzutil.ErrNoPage, page.Index)
			signalReady(notFound)
			_ = pw.CloseWithError(notFound)
			return
		}
		signalReady(nil)
		_ = pw.Close()
	}()

	if err := <-firstReady; err != nil {
		cancel()
		_ = pr.Close()
		return cbzutil.PageResult{}, err
	}
	return cbzutil.PageResult{
		Page: page,
		Reader: &cancelPipeReader{
			ReadCloser: pr,
			cancel:     cancel,
		},
	}, nil
}

type cancelPipeReader struct {
	io.ReadCloser
	cancel context.CancelFunc
}

func (r *cancelPipeReader) Close() error {
	r.cancel()
	return r.ReadCloser.Close()
}
