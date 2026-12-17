// Package audiobookutil classifies single-file audiobooks and one-book-per-folder
// audiobook directories, and orders chapter files deterministically in natural
// filename order.
//
// Both the music library (which excludes audiobooks) and the books library
// (which indexes them alongside EPUBs and PDFs) call these helpers so the two
// libraries never disagree on whether a file or folder is an audiobook.
package audiobookutil

import (
	"cmp"
	"context"
	"errors"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MaxFolderEntries caps how many directory entries ClassifyFolder inspects.
// A directory holding more entries than this is treated as a general folder
// (such as a flat music or downloads dump) rather than one audiobook.
const MaxFolderEntries = 512

// FolderInfo describes a directory classified by [ClassifyFolder].
type FolderInfo struct {
	// IsAudiobook is true when the folder represents one multi-file (or
	// dedicated-folder) audiobook.
	IsAudiobook bool
	// Files are the folder's chapter audio files in deterministic natural
	// filename order. Populated only when IsAudiobook is true.
	Files []vfs.FileInfo
	// TotalSize is the sum of sizes of Files.
	TotalSize int64
	// LatestModTime is the newest modification time among Files.
	LatestModTime time.Time
}

// IsM4B reports whether p has the .m4b audiobook extension, ignoring case.
func IsM4B(p string) bool {
	return strings.EqualFold(path.Ext(p), ".m4b")
}

// IsAudioFile reports whether name has a recognized audio extension.
func IsAudioFile(name string) bool {
	return storageutil.AudioMIMETypeFromExtension(path.Ext(name)) != "application/octet-stream"
}

// IsIndexablePath reports whether relPath lies outside the trash, backup
// folders, and internal/hidden dot-prefixed entries.
func IsIndexablePath(relPath string) bool {
	relPath = accessutil.Canonical(relPath)
	if relPath == "" || storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) {
		return false
	}
	for part := range strings.SplitSeq(relPath, "/") {
		if storageutil.IsInternalName(part) {
			return false
		}
	}
	return true
}

// FolderOf returns relPath's canonical parent folder, or "" for the device root.
func FolderOf(relPath string) string {
	dir := path.Dir(accessutil.Canonical(relPath))
	if dir == "." || dir == "/" {
		return ""
	}
	return dir
}

// IsAudiobookGenre reports whether a tag genre identifies an audiobook or
// spoken-book recording, ignoring case and surrounding whitespace.
func IsAudiobookGenre(genre string) bool {
	switch normalizeLabel(genre) {
	case "audiobook", "audiobooks", "audio book", "audio books",
		"books & spoken", "book & spoken", "books and spoken",
		"spoken word", "spoken & audio", "spoken and audio":
		return true
	}
	return false
}

// IsAudiobookRootName reports whether a folder name is a conventional
// audiobooks library root (such as "Audiobooks" or "Audio Books").
func IsAudiobookRootName(name string) bool {
	switch normalizeLabel(name) {
	case "audiobook", "audiobooks", "audio book", "audio books":
		return true
	}
	return false
}

// IsBooksRootName reports whether a folder name is a conventional books
// library root (such as "Books" or "eBooks").
func IsBooksRootName(name string) bool {
	switch normalizeLabel(name) {
	case "books", "ebooks", "e books":
		return true
	}
	return false
}

// IsAudiobookRootDir reports whether dir itself is an audiobooks library root
// (e.g. "Audiobooks" or "users/alice/Audiobooks"). A library root is never
// treated as a single folder audiobook.
func IsAudiobookRootDir(dir string) bool {
	dir = accessutil.Canonical(dir)
	return dir != "" && IsAudiobookRootName(path.Base(dir))
}

// IsBooksRootDir reports whether dir itself is a books library root (e.g.
// "Books" or "users/alice/Books").
func IsBooksRootDir(dir string) bool {
	dir = accessutil.Canonical(dir)
	return dir != "" && IsBooksRootName(path.Base(dir))
}

// InAudiobookLibraryDir reports whether dir is a descendant folder inside an
// audiobooks or books library root (e.g. "Audiobooks/Dune",
// "Audiobooks/Author/Dune", or "Books/Dune"), rather than the library root
// itself.
func InAudiobookLibraryDir(dir string) bool {
	dir = accessutil.Canonical(dir)
	if !IsIndexablePath(dir) {
		return false
	}
	parts := strings.Split(dir, "/")
	if len(parts) < 2 {
		return false
	}
	for _, ancestor := range parts[:len(parts)-1] {
		if IsAudiobookRootName(ancestor) || IsBooksRootName(ancestor) {
			return true
		}
	}
	return false
}

// IsSingleFileAudiobook reports whether relPath is a standalone single-file
// audiobook: any .m4b file anywhere, or any audio file placed directly inside
// an Audiobooks or Books library root folder.
func IsSingleFileAudiobook(relPath string) bool {
	relPath = accessutil.Canonical(relPath)
	if !IsIndexablePath(relPath) || !IsAudioFile(relPath) {
		return false
	}
	if IsM4B(relPath) {
		return true
	}
	dir := FolderOf(relPath)
	return IsAudiobookRootDir(dir) || IsBooksRootDir(dir)
}

// HasChapterFilename reports whether an audio filename uses explicit chapter
// naming (such as "Chapter 01.mp3", "01 - Chapter 1.mp3", "Ch 02.mp3",
// "Ch.03.mp3", "Ch04.mp3", "Prologue.mp3", or "Epilogue.mp3"), without
// matching ordinary song words like "Changes" or "Champagne".
func HasChapterFilename(name string) bool {
	stem := strings.ToLower(strings.TrimSuffix(path.Base(name), path.Ext(name)))
	tokens := splitWordTokens(stem)
	for i, tok := range tokens {
		switch tok {
		case "chapter", "chapters", "prologue", "epilogue":
			return true
		case "ch":
			if i+1 < len(tokens) && isAllDigits(tokens[i+1]) {
				return true
			}
		default:
			if strings.HasPrefix(tok, "ch") && len(tok) > 2 && isAllDigits(tok[2:]) {
				return true
			}
		}
	}
	return false
}

// ClassifyFolder inspects dir in fsys and reports whether it is a
// one-book-per-folder audiobook.
//
// A directory is classified as an audiobook folder when it is not the device
// root or a library root ("Audiobooks"/"Books"), contains at least one direct
// non-.m4b audio file (within [MaxFolderEntries] total entries), and matches
// any of:
//  1. It sits under an Audiobooks or Books library folder ([InAudiobookLibraryDir]).
//  2. It holds at least two audio files and at least half have chapter-style
//     filenames ([HasChapterFilename]).
//  3. readGenre is non-nil and every sampled audio file (first, middle, last)
//     carries an audiobook genre tag ([IsAudiobookGenre]).
//
// Directories whose only audio files are .m4b are not classified as folder
// audiobooks because each .m4b is already indexed as its own single-file
// audiobook.
func ClassifyFolder(
	ctx context.Context,
	fsys vfs.VFS,
	dir string,
	readGenre func(ctx context.Context, fi vfs.FileInfo) string,
) (FolderInfo, error) {
	dir = accessutil.Canonical(dir)
	if fsys == nil || dir == "" || !IsIndexablePath(dir) || IsAudiobookRootDir(dir) || IsBooksRootDir(dir) {
		return FolderInfo{}, nil
	}
	entries, err := fsys.List(ctx, dir, &vfs.ListFilter{
		MaxResults:      MaxFolderEntries + 1,
		SkipFolderSizes: true,
	})
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return FolderInfo{}, nil
	}
	if err != nil {
		return FolderInfo{}, err
	}
	if len(entries) > MaxFolderEntries {
		return FolderInfo{}, nil
	}

	audioFiles := make([]vfs.FileInfo, 0, len(entries))
	chapterNamed := 0
	for _, e := range entries {
		if e.IsDir || storageutil.IsInternalName(e.Name) || !IsAudioFile(e.Name) || IsM4B(e.Name) {
			continue
		}
		if e.Path == "" {
			e.Path = path.Join(dir, e.Name)
		} else {
			e.Path = accessutil.Canonical(e.Path)
		}
		audioFiles = append(audioFiles, e)
		if HasChapterFilename(e.Name) {
			chapterNamed++
		}
	}
	if len(audioFiles) == 0 {
		return FolderInfo{}, nil
	}

	slices.SortFunc(audioFiles, func(a, b vfs.FileInfo) int {
		return NaturalCompare(a.Name, b.Name)
	})

	isAudiobook := InAudiobookLibraryDir(dir) ||
		(len(audioFiles) >= 2 && chapterNamed*2 >= len(audioFiles))
	if !isAudiobook && readGenre != nil {
		isAudiobook = allSampledAudiobookGenre(ctx, audioFiles, readGenre)
	}
	if !isAudiobook {
		return FolderInfo{}, nil
	}

	var totalSize int64
	var latest time.Time
	for _, f := range audioFiles {
		totalSize += f.Size
		if f.ModTime.After(latest) {
			latest = f.ModTime
		}
	}
	return FolderInfo{
		IsAudiobook:   true,
		Files:         audioFiles,
		TotalSize:     totalSize,
		LatestModTime: latest,
	}, nil
}

// allSampledAudiobookGenre checks up to three representative files (first,
// middle, last) so a mixed folder holding one audiobook file beside songs is
// never mistaken for an audiobook folder.
func allSampledAudiobookGenre(
	ctx context.Context,
	files []vfs.FileInfo,
	readGenre func(ctx context.Context, fi vfs.FileInfo) string,
) bool {
	if len(files) == 0 {
		return false
	}
	indices := []int{0}
	if len(files) > 2 {
		indices = append(indices, len(files)/2)
	}
	if len(files) > 1 {
		indices = append(indices, len(files)-1)
	}
	for _, idx := range indices {
		if ctx.Err() != nil {
			return false
		}
		if !IsAudiobookGenre(readGenre(ctx, files[idx])) {
			return false
		}
	}
	return true
}

// NaturalCompare compares a and b case-insensitively with embedded unsigned
// integer runs ordered numerically, so "Chapter 2.mp3" sorts before
// "Chapter 10.mp3". Equal natural keys fall back to exact lexical order so the
// comparator is a strict total order.
func NaturalCompare(a, b string) int {
	ia, ib := 0, 0
	for ia < len(a) && ib < len(b) {
		ca, cb := a[ia], b[ib]
		if isASCIIDigit(ca) && isASCIIDigit(cb) {
			ea := ia
			for ea < len(a) && isASCIIDigit(a[ea]) {
				ea++
			}
			eb := ib
			for eb < len(b) && isASCIIDigit(b[eb]) {
				eb++
			}
			if c := compareDigitRuns(a[ia:ea], b[ib:eb]); c != 0 {
				return c
			}
			ia, ib = ea, eb
			continue
		}
		la, lb := toLowerASCII(ca), toLowerASCII(cb)
		if la != lb {
			return cmp.Compare(la, lb)
		}
		ia++
		ib++
	}
	if c := cmp.Compare(len(a)-ia, len(b)-ib); c != 0 {
		return c
	}
	return cmp.Compare(a, b)
}

func compareDigitRuns(a, b string) int {
	na := strings.TrimLeft(a, "0")
	nb := strings.TrimLeft(b, "0")
	if c := cmp.Compare(len(na), len(nb)); c != 0 {
		return c
	}
	if c := cmp.Compare(na, nb); c != 0 {
		return c
	}
	// Tie-break equal numeric values by shorter zero-padding only when lengths differ.
	return cmp.Compare(len(a), len(b))
}

func isASCIIDigit(c byte) bool { return c >= '0' && c <= '9' }

func toLowerASCII(c byte) byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

func isAllDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := range len(s) {
		if !isASCIIDigit(s[i]) {
			return false
		}
	}
	return true
}

func splitWordTokens(s string) []string {
	var tokens []string
	start := -1
	for i := range len(s) {
		c := s[i]
		isWordChar := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if isWordChar {
			if start < 0 {
				start = i
			}
		} else if start >= 0 {
			tokens = append(tokens, s[start:i])
			start = -1
		}
	}
	if start >= 0 {
		tokens = append(tokens, s[start:])
	}
	return tokens
}

func normalizeLabel(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	s = strings.NewReplacer("_", " ", "-", " ").Replace(s)
	return strings.Join(strings.Fields(s), " ")
}
