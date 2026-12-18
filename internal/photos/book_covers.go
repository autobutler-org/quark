package photos

// cspell:ignore epubutil

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"path"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// IsPDF reports whether a file is a PDF. The device renders no PDF, so a
// PDF's cover is one a client rendered from its first page (#4888), unless
// a Calibre sidecar gives it one.
func IsPDF(name string) bool {
	return storageutil.DetermineFileTypeFromPath(name) == storageutil.FileTypePDF
}

// IsBook reports whether a file is a book whose thumbnail is its cover: a PDF,
// an EPUB, a FictionBook (FB2), a Kindle book (.mobi, .azw3, .azw), a CBZ comic,
// or a single-file audiobook (.m4b or an audio file directly in an Audiobooks/Books root).
func IsBook(name string) bool {
	ft := storageutil.DetermineFileTypeFromPath(name)
	return ft == storageutil.FileTypePDF || ft == storageutil.FileTypeEpub || ft == storageutil.FileTypeFB2 || ft == storageutil.FileTypeMobi || ft == storageutil.FileTypeCBZ ||
		audiobookutil.IsM4B(name) || audiobookutil.IsSingleFileAudiobook(name)
}

// PrepareBookCoverParams names a book's cover thumbnail.
type PrepareBookCoverParams struct {
	Ctx     context.Context
	Queries db.Querier
	// FS is the namespace of the device the book is on, where a sidecar
	// cover is looked up.
	FS vfs.VFS
	// Serial and RelPath name the book as the library keys it.
	Serial  string
	RelPath string
	// SrcModTime and SrcSize are the book file's, so a replaced book never
	// finds the cover of the one before it.
	SrcModTime time.Time
	SrcSize    int64
	Size       Size
}

// PrepareBookCoverResult is a book cover's cache entry and the cover it is
// made from.
type PrepareBookCoverResult struct {
	CachedPath    string
	CachedModTime time.Time
	Hit           bool
	Cover         books.Cover
	Width         uint
	Height        uint
}

// GenerateBookCoverParams renders a book's cover into its cache entry.
type GenerateBookCoverParams struct {
	Ctx context.Context
	// FS is the namespace of the device the book is on.
	FS vfs.VFS
	// RelPath is the book's path in FS.
	RelPath string
	// Cover is from [PrepareBookCoverResult].
	Cover      books.Cover
	Width      uint
	Height     uint
	CachedPath string
}

// PrepareBookCover resolves a book's cover thumbnail to its cache entry, from
// where the library index found the cover (#4888): a part inside the EPUB or
// Calibre's cover.jpg beside the book. The entry is keyed by the book's
// version and, for a sidecar, the sidecar's, so a replaced file or cover gets
// a new entry and one that exists is a hit. A book the index has no row for,
// or whose row names no cover, is [ErrNoCover], as is a sidecar no longer
// there.
func PrepareBookCover(params PrepareBookCoverParams) (PrepareBookCoverResult, error) {
	row, err := params.Queries.GetBookCover(params.Ctx, db.GetBookCoverParams{
		DeviceSerial: params.Serial, RelPath: params.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) || (err == nil && (row.CoverKind == "" || row.CoverPath == "")) {
		return PrepareBookCoverResult{}, ErrNoCover
	}
	if err != nil {
		return PrepareBookCoverResult{}, fmt.Errorf("get book cover: %w", err)
	}
	cover := books.Cover{Kind: books.CoverKind(row.CoverKind), Path: row.CoverPath}

	var coverModTime int64
	var coverSize int64
	if cover.Kind == books.CoverSidecar || cover.Kind == books.CoverAudio {
		info, err := params.FS.Stat(params.Ctx, cover.Path)
		if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
			return PrepareBookCoverResult{}, ErrNoCover
		}
		if err != nil {
			return PrepareBookCoverResult{}, fmt.Errorf("stat %s: %w", cover.Path, err)
		}
		coverModTime, coverSize = info.ModTime.UnixNano(), info.Size
	}

	dir, err := CacheDir()
	if err != nil {
		return PrepareBookCoverResult{}, err
	}
	key := sha256.Sum256(fmt.Appendf(nil, "%s:book-cover:%s/%s:%s:%s:s%s:m%d:b%d:cm%d:cb%d",
		cacheVersion, params.Serial, params.RelPath, cover.Kind, cover.Path, params.Size,
		params.SrcModTime.UnixNano(), params.SrcSize, coverModTime, coverSize))
	width, height := Dimensions(params.Size)
	result := PrepareBookCoverResult{
		CachedPath: filepath.Join(dir, fmt.Sprintf("%x", key)),
		Cover:      cover,
		Width:      width,
		Height:     height,
	}
	result.CachedModTime, result.Hit = statCached(result.CachedPath)
	return result, nil
}

// GenerateBookCover renders a book's cover from the image [PrepareBookCover]
// found, read through [books.ReadCover]: at most [books.MaxCoverBytes] of it,
// a larger one refused by size before anything is decoded, and decoded by
// [DecodeImage], which refuses one whose header claims too many pixels. The
// cache holds a JPEG re-encoded from the pixels, never the book's own bytes,
// so nothing a book carries but its picture is ever served.
//
// A cover no longer where the index found it is [ErrNoCover]; one over the
// size bound is [ErrImageTooLarge]; one that will not read or decode (an SVG,
// a damaged part) is [ErrUnsupportedSource].
func GenerateBookCover(params GenerateBookCoverParams) (GenerateResult, error) {
	data, err := books.ReadCover(params.Ctx, params.FS, params.RelPath, params.Cover)
	switch {
	case errors.Is(err, books.ErrNoCover), errors.Is(err, vfs.ErrNotFound):
		return GenerateResult{}, ErrNoCover
	case errors.Is(err, books.ErrCoverTooLarge):
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrImageTooLarge, err)
	case params.Ctx.Err() != nil:
		return GenerateResult{}, params.Ctx.Err()
	case err != nil:
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}
	// The extension only picks the orientation reader; the decoder goes by
	// the bytes.
	ext := strings.ToLower(path.Ext(params.Cover.Path))
	if storageutil.DetermineFileTypeFromPath("cover"+ext) != storageutil.FileTypeImage {
		ext = ".jpg"
	}
	result, err := GenerateThumbnailFromReader(bytes.NewReader(data), ext, params.Width, params.Height)
	if err != nil {
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}
	_, quality := cacheEncoding("", params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, false, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}
