// Package books finds the PDF and EPUB books in the files namespaces and
// reads what each one is called.
//
// [FindBooks] walks a namespace, or asks the file index, for every book.
// [ReadMetadata] reads one book's title, authors, series, language, page
// count and where its cover is, from a Calibre metadata.opf beside it, the
// book's own metadata, or its file name, in that order. [ReadCover] reads
// the cover it found.
//
// The book library (book_library, #4884) is what ReadMetadata found for every
// book, kept current by the server's ingestion pipeline: [IndexBook] for an
// upload, [MovePath], [DeletePath] and [DropDevice] for the rest, and a
// [DeviceScan] for the startup walk, which skips unchanged books and reads
// changed ones on a small bounded pool. [ListLibrary] pages through it for one
// caller with a cursor, joined with the caller's own reading_state (#4847),
// leaving out every book the caller cannot read; [ListAuthors] and
// [ListSeries] group what the caller can read.
//
// It serves /api/v1/books: GET /books lists the library, sorted, searched and
// filtered, and GET /books/authors and GET /books/series list its authors and
// series. A drive whose first backfill has not finished ([Backfilled]) is
// listed from its files instead.
//
// The reader routes open one EPUB in place for someone allowed to read it
// (#4839): GET /books/manifest answers its [ManifestJSON], GET /books/chapter
// streams one chapter of its spine as the document block stream, and GET
// /books/part one picture its manifest lists. [OpenEPUB] opens the book, and
// a book the reader cannot show is a [*Refusal] whose code says why.
//
// Books are untrusted input: each is read in place through the [vfs.File]
// its namespace opens, every read is bounded, and a book this package cannot
// read falls through to its file name.
package books

import (
	"context"
	"fmt"
	"io/fs"

	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// FindBooksParams names the namespace or file index to search for books.
type FindBooksParams struct {
	// FS is the files namespace to walk when Index is nil.
	FS vfs.VFS
	// Index answers from file_index when non-nil instead of walking FS.
	Index *indexutil.FileIndex
	// Serial identifies the device when querying Index (empty for the internal drive).
	Serial string
}

// FindBooksResult is every book found, in walk order.
type FindBooksResult struct {
	// Books are the PDF and EPUB files; each Path is relative to the
	// namespace root.
	Books []vfs.FileInfo
}

// FindBooks walks the whole namespace through vfs.Walk and returns its PDF and
// EPUB files. The walk streams and is best-effort: an unreadable folder is
// skipped, and the trash, backups and other internal names are never visited. A
// namespace whose root is missing is an error.
func FindBooks(ctx context.Context, params FindBooksParams) (FindBooksResult, error) {
	return findBooks(ctx, params)
}

func findBooks(ctx context.Context, params FindBooksParams) (FindBooksResult, error) {
	result := FindBooksResult{Books: make([]vfs.FileInfo, 0)}
	if params.Index != nil {
		params.Index.SearchEach("", map[string]bool{params.Serial: true}, func(f indexutil.IndexedFile) bool {
			if ctx.Err() != nil {
				return false
			}
			if isBook(f.Name) && !outsideLibrary(f.RelPath) {
				result.Books = append(result.Books, vfs.FileInfo{
					Name:         f.Name,
					Path:         f.RelPath,
					Size:         f.Size,
					ModTime:      f.ModTime,
					DeviceSerial: f.DeviceSerial,
					MimeType:     vfs.MimeTypeForName(f.Name),
				})
			}
			return true
		})
		if err := ctx.Err(); err != nil {
			return FindBooksResult{}, fmt.Errorf("finding books: %w", err)
		}
		return result, nil
	}
	err := vfs.Walk(ctx, params.FS, "", func(fi vfs.FileInfo) error {
		if fi.IsDir {
			if outsideLibrary(fi.Path) {
				return fs.SkipDir
			}
			return nil
		}
		if !outsideLibrary(fi.Path) && isBook(fi.Name) {
			result.Books = append(result.Books, fi)
		}
		return nil
	})
	if err != nil {
		return FindBooksResult{}, fmt.Errorf("finding books: %w", err)
	}
	return result, nil
}

// outsideLibrary reports whether p is, or is inside, a folder whose books the
// library leaves out: the trash, a drive's backups, and the files a computer
// backed up to a home (#5586).
func outsideLibrary(p string) bool {
	return storageutil.IsTrashPath(p) || storageutil.IsBackupPath(p) || storageutil.IsComputerBackupPath(p)
}

// isBook reports whether name is a PDF, an EPUB, an FB2 book, a Kindle book
// (.mobi, .azw3, .azw), a comic archive (CBZ, CBR, CB7, or CBT), or an M4B
// audiobook.
func isBook(name string) bool {
	return storageutil.IsBookFileType(storageutil.DetermineFileTypeFromPath(name)) || audiobookutil.IsM4B(name)
}
