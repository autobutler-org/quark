package gdrive

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path"
	"sync"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	checkpointStatusDone   = "done"
	checkpointStatusFailed = "failed"
)

// CheckpointEntry is one append-only JSONL record stored in
// .quark-gdrive-checkpoint.jsonl inside the import destination folder.
// A file is marked "done" only after atomic rename (and md5Checksum match for
// binary blobs).
type CheckpointEntry struct {
	FileID   string `json:"fileId"`
	Revision string `json:"revision,omitempty"`
	MD5      string `json:"md5,omitempty"`
	RelPath  string `json:"relPath"`
	Status   string `json:"status"`
	Bytes    int64  `json:"bytes,omitempty"`
	Exported bool   `json:"exported,omitempty"`
	Error    string `json:"error,omitempty"`
}

// Checkpoint manages the append-only JSONL resume log inside the import folder.
type Checkpoint struct {
	fsys    vfs.VFS
	relPath string

	mu      sync.Mutex
	entries map[string]CheckpointEntry
}

// OpenCheckpoint loads any existing checkpoint entries from
// <destFolder>/.quark-gdrive-checkpoint.jsonl, tolerating a missing file or a
// truncated trailing line left behind by a power cut.
func OpenCheckpoint(ctx context.Context, fsys vfs.VFS, destFolder string) (*Checkpoint, error) {
	cp := &Checkpoint{
		fsys:    fsys,
		relPath: path.Join(destFolder, storageutil.GDriveCheckpointFileName),
		entries: map[string]CheckpointEntry{},
	}
	f, err := fsys.Open(ctx, cp.relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return cp, nil
	}
	if err != nil {
		return nil, fmt.Errorf("open checkpoint: %w", err)
	}
	defer f.Close()

	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for scanner.Scan() {
		line := bytes.TrimSpace(scanner.Bytes())
		if len(line) == 0 {
			continue
		}
		var entry CheckpointEntry
		if err := json.Unmarshal(line, &entry); err != nil {
			// Ignore a partial/corrupt trailing line written right before a crash.
			continue
		}
		if entry.FileID != "" {
			cp.entries[entry.FileID] = entry
		}
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read checkpoint: %w", err)
	}
	return cp, nil
}

// IsDone reports whether fileID was already completed and recorded for the same
// revision or MD5.
func (c *Checkpoint) IsDone(file DriveFile) (CheckpointEntry, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	entry, ok := c.entries[file.ID]
	if !ok || entry.Status != checkpointStatusDone {
		return CheckpointEntry{}, false
	}
	if file.MD5Checksum != "" && entry.MD5 != "" && entry.MD5 != file.MD5Checksum {
		return CheckpointEntry{}, false
	}
	if file.HeadRevisionID != "" && entry.Revision != "" && entry.Revision != file.HeadRevisionID {
		return CheckpointEntry{}, false
	}
	return entry, true
}

// Append writes one JSONL line durably to the checkpoint file.
func (c *Checkpoint) Append(ctx context.Context, entry CheckpointEntry) error {
	line, err := json.Marshal(entry)
	if err != nil {
		return fmt.Errorf("encode checkpoint entry: %w", err)
	}
	line = append(line, '\n')

	c.mu.Lock()
	defer c.mu.Unlock()

	if appender, ok := c.fsys.(vfs.Appender); ok {
		if err := appender.Append(ctx, c.relPath, line); err != nil {
			return fmt.Errorf("append checkpoint: %w", err)
		}
	} else {
		var existing []byte
		if f, err := c.fsys.Open(ctx, c.relPath); err == nil {
			existing, _ = io.ReadAll(io.LimitReader(f, 32*1024*1024))
			_ = f.Close()
		}
		buf := append(existing, line...)
		if err := c.fsys.Write(ctx, c.relPath, bytes.NewReader(buf), vfs.WriteOptions{}); err != nil {
			return fmt.Errorf("write checkpoint: %w", err)
		}
	}
	c.entries[entry.FileID] = entry
	return nil
}

// Snapshot returns a copy of all recorded entries keyed by Drive file ID.
func (c *Checkpoint) Snapshot() map[string]CheckpointEntry {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := make(map[string]CheckpointEntry, len(c.entries))
	for k, v := range c.entries {
		out[k] = v
	}
	return out
}
