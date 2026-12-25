package hostfs

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"hash/fnv"
	"io"
	"path/filepath"
	"slices"
	"strings"
	"sync"
)

// replaceStripes is how many locks the paths share.
const replaceStripes = 64

// replaceLocks makes a check of a file's content and the rename over it one
// step to everything else in this process that replaces, moves or removes the
// file. They belong to the host path rather than to a namespace, because a
// device's namespace is registered anew each time it is attached.
var replaceLocks [replaceStripes]sync.Mutex

// LockPaths holds the locks of absPaths until the returned release runs. It
// is held for a rename or a remove, never while content streams in from a
// caller.
func LockPaths(absPaths ...string) (release func()) {
	stripes := make([]int, 0, len(absPaths))
	for _, p := range absPaths {
		h := fnv.New32a()
		_, _ = h.Write([]byte(filepath.Clean(p)))
		stripes = append(stripes, int(h.Sum32()%replaceStripes))
	}
	slices.Sort(stripes)
	stripes = slices.Compact(stripes)
	for _, i := range stripes {
		replaceLocks[i].Lock()
	}
	return func() {
		for _, i := range stripes {
			replaceLocks[i].Unlock()
		}
	}
}

// replace runs rename, which puts a finished file at absPath, once the file
// there matches ifMatch, with absPath locked across both.
func replace(absPath, ifMatch string, rename func() error) error {
	defer LockPaths(absPath)()
	if err := checkMatch(absPath, ifMatch); err != nil {
		return err
	}
	return rename()
}

// checkMatch is ErrPreconditionFailed unless absPath is a file whose content
// hashes to ifMatch, a SHA-256 in hex. An empty ifMatch asks for nothing.
func checkMatch(absPath, ifMatch string) error {
	if ifMatch == "" {
		return nil
	}
	f, err := Open(absPath)
	if errors.Is(err, ErrNotFound) || errors.Is(err, ErrIsDirectory) {
		return ErrPreconditionFailed
	}
	if err != nil {
		return err
	}
	defer func() { _ = f.Close() }()
	digest := sha256.New()
	if _, err := io.Copy(digest, f); err != nil {
		return err
	}
	if !strings.EqualFold(hex.EncodeToString(digest.Sum(nil)), ifMatch) {
		return ErrPreconditionFailed
	}
	return nil
}
