package music

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const (
	// maxLyricsLookupCacheEntries caps how many tracks' answers are kept;
	// past it the oldest go.
	maxLyricsLookupCacheEntries = 5000
	// maxLyricsLookupEntryBytes caps one entry read back: the lines of the
	// largest answer accepted, as JSON, fit several times over.
	maxLyricsLookupEntryBytes = 8 * MaxLyricsBytes
)

// lyricsLookupEntry is the answer remembered for one track.
type lyricsLookupEntry struct {
	// Query is the digest of what was sent, so a lookup with other details
	// is a new question.
	Query     string             `json:"query"`
	FetchedAt time.Time          `json:"fetchedAt"`
	Result    LyricsLookupResult `json:"result"`
}

// lyricsLookupCache keeps lookup answers in the data directory, one small
// JSON file per track, beside the library's other caches and outside the
// person's files: an answer only becomes a file of theirs when they save it.
type lyricsLookupCache struct {
	// dir is the cache directory, the default when empty.
	dir string
	mu  sync.Mutex
}

// path returns the entry file for a track, making the directory.
func (c *lyricsLookupCache) path(serial, relPath string) (string, error) {
	dir := c.dir
	if dir == "" {
		dir = filepath.Join(storageutil.GetStateDir(), storageutil.CacheDirName, "lyrics-lookup")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	sum := sha256.Sum256([]byte(serial + "\x00" + relPath))
	return filepath.Join(dir, hex.EncodeToString(sum[:])+".json"), nil
}

// get returns the entry for a track, false when there is none that reads.
func (c *lyricsLookupCache) get(serial, relPath string) (lyricsLookupEntry, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	name, err := c.path(serial, relPath)
	if err != nil {
		return lyricsLookupEntry{}, false
	}
	f, err := os.Open(name)
	if err != nil {
		return lyricsLookupEntry{}, false
	}
	defer func() { _ = f.Close() }()
	// Bounded: the Quark wrote this file from a capped answer.
	data, err := io.ReadAll(io.LimitReader(f, maxLyricsLookupEntryBytes+1))
	if err != nil || len(data) > maxLyricsLookupEntryBytes {
		return lyricsLookupEntry{}, false
	}
	var entry lyricsLookupEntry
	if json.Unmarshal(data, &entry) != nil {
		return lyricsLookupEntry{}, false
	}
	return entry, true
}

// put stores the entry for a track, replacing any before it, through a
// temporary file so a half-written entry is never read.
func (c *lyricsLookupCache) put(serial, relPath string, entry lyricsLookupEntry) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	name, err := c.path(serial, relPath)
	if err != nil {
		return err
	}
	data, err := json.Marshal(entry)
	if err != nil {
		return err
	}
	tmp := name + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, name); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	c.prune(filepath.Dir(name))
	return nil
}

// prune removes the oldest entries past maxLyricsLookupCacheEntries.
func (c *lyricsLookupCache) prune(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) <= maxLyricsLookupCacheEntries {
		return
	}
	type aged struct {
		name string
		at   time.Time
	}
	var files []aged
	for _, e := range entries {
		if info, err := e.Info(); err == nil && strings.HasSuffix(e.Name(), ".json") {
			files = append(files, aged{name: e.Name(), at: info.ModTime()})
		}
	}
	sort.Slice(files, func(i, j int) bool { return files[i].at.Before(files[j].at) })
	for i := 0; i < len(files)-maxLyricsLookupCacheEntries; i++ {
		_ = os.Remove(filepath.Join(dir, files[i].name))
	}
}
