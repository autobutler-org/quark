package vfs

import "github.com/autobutler-org/quark/pkg/util/storageutil"

// walkedFile is one entry produced by hostWalkDir: the entry itself plus
// its path relative to the directory the walk started from.
type walkedFile struct {
	Info *storageutil.DeviceFileInfo
	// RelPath is slash-separated and relative to the walk root, e.g.
	// "sub/deep.qdoc". hostListDir's single-level listing only ever needs
	// a base name, which is why callers that walk need this instead.
	RelPath string
}

// resolvedTrashRef is a TrashRef checked against the disk.
type resolvedTrashRef struct {
	// itemPath is the trashed item on disk.
	itemPath string
	// target is what the reference names: itemPath, or a path inside it.
	target string
	// rel is the reference's path, cleaned and slash-separated; empty for
	// the item itself.
	rel string
}
