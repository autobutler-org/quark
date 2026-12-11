// Package vfstest provides test-only VFS implementations backed by a local
// directory ([LocalVFS]) or in-memory maps ([MemVFS]). Production code uses
// [vfs.StorageServiceVFS] instead.
package vfstest

import (
	"os"
	"path/filepath"
	"sync"
)

// LocalVFS is a VFS backed by a directory on the host filesystem, for tests.
type LocalVFS struct {
	root        string
	namespaceID string
}

// NewLocalVFS creates a LocalVFS rooted at the given directory.
// The root directory is created if it does not exist.
func NewLocalVFS(root string, namespaceID string) (*LocalVFS, error) {
	abs, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(abs, 0o755); err != nil {
		return nil, err
	}
	return &LocalVFS{root: abs, namespaceID: namespaceID}, nil
}

// MemVFS is an in-memory VFS implementation for testing.
type MemVFS struct {
	mu          sync.RWMutex
	files       map[string]memEntry // path -> entry (files only)
	dirs        map[string]bool     // path -> true (directories)
	namespaceID string
}

// NewMemVFS creates a new MemVFS with the given namespace ID.
func NewMemVFS(namespaceID string) *MemVFS {
	m := &MemVFS{
		files:       make(map[string]memEntry),
		dirs:        make(map[string]bool),
		namespaceID: namespaceID,
	}
	// Root directory always exists.
	m.dirs[""] = true
	return m
}
