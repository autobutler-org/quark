package files

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"maps"
	"path"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// MaxKnownFileHashes is the most hashes one [FindKnownFiles] call may ask
	// about.
	MaxKnownFileHashes = 1000

	// maxKnownFilesBodyBytes caps a POST /files/known-hashes body: 1,000
	// 64-character hashes and their JSON framing fit in about 68 KiB.
	maxKnownFilesBodyBytes int64 = 128 << 10

	// hashPageSize is how many files to hash [HashFiles] holds at a time.
	hashPageSize = 500

	// hashSettleTime is how long a file must go unchanged before [HashFiles]
	// reads it, so one still being written is not read over and over.
	hashSettleTime = 30 * time.Second
)

// errInvalidKnownHashes refuses a [FindKnownFiles] request that asks about too
// many hashes, or about something that is not a SHA-256 in lowercase hex.
var errInvalidKnownHashes = &InvalidRequestError{
	Err: fmt.Errorf("hashes must be at most %d SHA-256 hashes of 64 lowercase hex characters", MaxKnownFileHashes),
}

// KnownFile says where the Quark holds a file with a given content hash.
type KnownFile struct {
	// Hash is the SHA-256 asked about, in lowercase hex.
	Hash string `json:"hash"`
	// Serial is the device the file is on, "" for the internal drive.
	Serial string `json:"serial"`
	// Path is where the file is on the device.
	Path string `json:"path"`
	// InHome reports whether the file is really inside the account's own home,
	// not reached through a link out of it. Folder backup skips a file only on
	// such a match: anyone else's folder could lose it.
	InHome bool `json:"inHome"`
}

// FindKnownFilesParams names the hashes to look up and who asks.
type FindKnownFilesParams struct {
	// Ctx bounds the database and file system reads.
	Ctx context.Context
	// Queries reads the stored hashes.
	Queries db.Querier
	// Registry finds each file, to check it is still there and unchanged.
	Registry vfs.Registry
	// Hashes are at most [MaxKnownFileHashes] SHA-256 hashes, each 64
	// lowercase hex characters.
	Hashes []string
	// Access decides which files count.
	Access accessutil.Access
	// InHome reports whether a file is in the account's own home. Nil says no
	// file is.
	InHome func(serial, relPath string) bool
}

// FindKnownFiles reports which of the given content hashes belong to a file
// the caller can read, of any type, and where one such file is (#5577). It
// lists each known hash once, in the order first asked, with a file in the
// caller's home when there is one.
//
// It reads the hashes of documents in file_hashes and of photos and videos in
// photo_hashes. A file counts only while its size and modified time are still
// what they were when it was hashed, so one replaced or edited since does not.
// A hash left out means "not known yet": the file may be on a drive that is
// unplugged, waiting to be hashed, in the trash, or out of the caller's reach,
// and the answer does not say which.
func FindKnownFiles(params FindKnownFilesParams) ([]KnownFile, error) {
	if len(params.Hashes) > MaxKnownFileHashes || slices.ContainsFunc(params.Hashes, func(h string) bool { return !isSHA256Hex(h) }) {
		return nil, errInvalidKnownHashes
	}
	known := []KnownFile{}
	if len(params.Hashes) == 0 {
		return known, nil
	}

	type candidate struct {
		serial, relPath string
		unchanged       func(vfs.FileInfo) bool
	}
	byHash := map[string][]candidate{}
	hashes := db.MarshalStringList(params.Hashes)
	files, err := params.Queries.ListFilesByContentHashes(params.Ctx, hashes)
	if err != nil {
		return nil, fmt.Errorf("look up file hashes: %w", err)
	}
	for _, row := range files {
		byHash[row.ContentHash] = append(byHash[row.ContentHash], candidate{row.DeviceSerial, row.RelPath, func(info vfs.FileInfo) bool {
			return info.Size == row.FileSize && info.ModTime.UnixNano() == row.ModTime
		}})
	}
	media, err := params.Queries.ListPhotosByContentHashes(params.Ctx, hashes)
	if err != nil {
		return nil, fmt.Errorf("look up photo hashes: %w", err)
	}
	for _, row := range media {
		// A row found by its pre-edit hash alone is under the hash its file has
		// now, which nobody asked about: the file no longer holds those bytes.
		// One with no size or time cannot be checked, and is hashed again by
		// HashFiles.
		if !row.FileSize.Valid || !row.FileMtime.Valid {
			continue
		}
		byHash[row.ContentHash.String] = append(byHash[row.ContentHash.String], candidate{row.DeviceSerial, row.RelPath, func(info vfs.FileInfo) bool {
			return info.Size == row.FileSize.Int64 && info.ModTime.Unix() == row.FileMtime.Time.Unix()
		}})
	}

	for _, hash := range params.Hashes {
		var found *KnownFile
		for _, c := range byHash[hash] {
			if storageutil.IsTrashPath(c.relPath) || storageutil.IsBackupPath(c.relPath) ||
				!params.Access.Check(c.serial, c.relPath, accessutil.Read).Readable {
				continue
			}
			inHome := params.InHome != nil && params.InHome(c.serial, c.relPath)
			if found != nil && !inHome {
				continue
			}
			fsys, err := vfs.FilesFS(params.Registry, c.serial)
			if err != nil {
				continue
			}
			info, err := fsys.Stat(params.Ctx, c.relPath)
			if err != nil || info.IsDir || !c.unchanged(info) {
				continue
			}
			found = &KnownFile{Hash: hash, Serial: c.serial, Path: c.relPath, InHome: inHome}
			if inHome {
				break
			}
		}
		if err := params.Ctx.Err(); err != nil {
			return nil, err
		}
		if found != nil {
			known = append(known, *found)
		}
		// Asked twice, answered once.
		delete(byHash, hash)
	}
	return known, nil
}

// HashFilesParams points [HashFiles] at the devices to hash.
type HashFilesParams struct {
	// Ctx stops the pass, part way through a file if need be.
	Ctx context.Context
	// Queries reads what is not hashed yet and stores the hashes.
	Queries db.Querier
	// Registry holds one files namespace per device.
	Registry vfs.Registry
	// Index is corrected when a file changed without Quark being told.
	Index *indexutil.FileIndex
	// IOSemaphore, when set, is held while a file is read. Files are read one
	// at a time, so the pass takes at most one slot.
	IOSemaphore *iosemutil.Semaphore
	// PhotoIndex is the photo library's own pass. Photos and videos are left to
	// it, and hashed here only once it is idle and has not covered them.
	PhotoIndex *photos.IndexControl
	// Now is the clock, nil for time.Now.
	Now func() time.Time
}

// HashFilesResult counts what a pass did.
type HashFilesResult struct {
	// Hashed is how many files were read and stored.
	Hashed int
	// Failed is how many could not be read or stored. The next pass tries
	// them again.
	Failed int
	// Deferred is how many changed too recently, or while they were read.
	Deferred int
}

// HashFiles stores the SHA-256 of every indexed file whose hash is not known:
// one that was on the Quark before #5577, or that arrived or changed since by
// a way that did not hash it. What is left to do is read from the database, a
// page at a time, so a pass that is stopped picks up where it left off and a
// pass with nothing to do reads no file.
//
// It is meant to go unnoticed: one file at a time, resting as long as it reads.
func HashFiles(params HashFilesParams) (HashFilesResult, error) {
	var result HashFilesResult
	now := params.Now
	if now == nil {
		now = time.Now
	}
	present := vfs.FilesNamespaces(params.Registry)
	for _, serial := range slices.Sorted(maps.Keys(present)) {
		page := db.ListFilesWithoutHashParams{Serial: serial, Limit: hashPageSize}
		for {
			rows, err := params.Queries.ListFilesWithoutHash(params.Ctx, page)
			if err != nil {
				return result, fmt.Errorf("list files to hash: %w", err)
			}
			for _, row := range rows {
				relPath := path.Join(row.Dir, row.Name)
				if now().Sub(time.Unix(0, row.ModTime)).Abs() < hashSettleTime {
					result.Deferred++
					continue
				}
				if !photos.PhotoIndexComplete(params.PhotoIndex) && photos.InPhotoIndex(params.Ctx, present[serial], relPath) {
					// The end of the photo pass starts another of these.
					continue
				}
				err := hashIndexedFile(params, present[serial], serial, relPath, row)
				switch {
				case params.Ctx.Err() != nil:
					return result, params.Ctx.Err()
				case errors.Is(err, errFileChanged):
					result.Deferred++
				case errors.Is(err, vfs.ErrNotFound):
					// Gone since it was indexed.
				case err != nil:
					result.Failed++
					log.Printf("[file-hashes] %q (serial=%q): %v", relPath, serial, err)
				default:
					result.Hashed++
				}
			}
			if len(rows) < hashPageSize {
				break
			}
			last := rows[len(rows)-1]
			page.AfterDir, page.AfterName = last.Dir, last.Name
		}
	}
	return result, nil
}

// errFileChanged reports a file that is not what the index says, or that
// changed while it was read.
var errFileChanged = errors.New("file changed")

// hashIndexedFile reads one file and stores its hash with the size and
// modified time it had both before and after.
func hashIndexedFile(params HashFilesParams, fsys vfs.VFS, serial, relPath string, row db.ListFilesWithoutHashRow) error {
	if params.IOSemaphore != nil {
		// Wait as long as it takes: anything else comes first.
		for !params.IOSemaphore.AcquireDefault(params.Ctx) {
			if err := params.Ctx.Err(); err != nil {
				return err
			}
		}
		defer params.IOSemaphore.Release()
	}
	info, err := fsys.Stat(params.Ctx, relPath)
	if err != nil {
		return err
	}
	if info.Size != row.Size || info.ModTime.UnixNano() != row.ModTime {
		if !info.IsDir && params.Index != nil {
			params.Index.HandleAdd(serial, relPath, info.Size, info.ModTime.UnixNano())
		}
		return errFileChanged
	}
	f, err := fsys.Open(params.Ctx, relPath)
	if err != nil {
		return err
	}
	defer f.Close()
	digest := sha256.New()
	n, err := io.Copy(digest, &restingReader{ctx: params.Ctx, r: f})
	if err != nil {
		return err
	}
	after, err := fsys.Stat(params.Ctx, relPath)
	if err != nil {
		return err
	}
	if n != info.Size || after.Size != info.Size || !after.ModTime.Equal(info.ModTime) {
		return errFileChanged
	}
	return params.Queries.UpsertFileHash(params.Ctx, db.UpsertFileHashParams{
		DeviceSerial: serial, RelPath: relPath, ContentHash: hex.EncodeToString(digest.Sum(nil)),
		FileSize: n, ModTime: info.ModTime.UnixNano(),
	})
}

// restingReader reads r at half speed or less: once its reads have taken
// restAfter it stays idle for as long, leaving the disk to everything else. It
// stops when ctx is done.
type restingReader struct {
	ctx  context.Context
	r    io.Reader
	busy time.Duration
}

// restAfter is how long a [restingReader] reads between rests.
const restAfter = 20 * time.Millisecond

func (r *restingReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	if r.busy >= restAfter {
		select {
		case <-r.ctx.Done():
			return 0, r.ctx.Err()
		case <-time.After(r.busy):
		}
		r.busy = 0
	}
	start := time.Now()
	n, err := r.r.Read(p)
	r.busy += time.Since(start)
	return n, err
}
