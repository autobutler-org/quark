// Package archiveutil opens, identifies, and safely walks archives (zip, rar,
// 7z, tar, compressed tar, and bare compressed streams) through [vfs.VFS] and
// [github.com/mholt/archiver/v4].
//
// It is the shared #2990 archive layer used by both the Files domain (listing,
// streaming, and extracting archives) and the Books domain (reading .cbr, .cb7,
// and .cbt comic archives). Every walk enforces entry count, entry byte size,
// total decompressed byte size, path depth, Zip Slip path safety, and
// encrypted/password-locked archive detection.
package archiveutil

// cspell:ignore archiveutil bodgit rardecode sevenzip

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"path"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/mholt/archiver/v4"
	"github.com/nwaples/rardecode/v2"
)

// Limits bounds what Quark reads out of an archive. Everything an archive says
// about itself is the uploader's to choose, so no header is trusted: a declared
// size only turns an honest archive away early, and the bytes actually
// decompressed are counted as they stream. A zero field takes its value from
// [DefaultLimits].
type Limits struct {
	// MaxEntries is the most entries a walk reads before it refuses the
	// archive, so a central directory of millions of names cannot pin the
	// CPU or a listing's memory.
	MaxEntries int
	// MaxEntryBytes is the most bytes one entry may declare or decompress
	// to, whether it is read, served or extracted.
	MaxEntryBytes int64
	// MaxTotalBytes is the most bytes the entries of one archive may declare
	// between them, and the most an extraction writes. A zip bomb declares
	// petabytes (42.zip, or the overlapping-entry kind), so listing it is
	// refused before anything is decompressed.
	MaxTotalBytes int64
	// MaxDepth is the most path segments an entry name may have.
	MaxDepth int
}

// DefaultLimits are the limits every archive operation applies unless its
// caller specifies tighter ones.
func DefaultLimits() Limits {
	return Limits{
		MaxEntries:    100_000,
		MaxEntryBytes: 10 << 30,  // 10 GiB
		MaxTotalBytes: 256 << 30, // 256 GiB
		MaxDepth:      128,
	}
}

// WithDefaults fills every zero or negative field from [DefaultLimits].
func (l Limits) WithDefaults() Limits {
	d := DefaultLimits()
	if l.MaxEntries <= 0 {
		l.MaxEntries = d.MaxEntries
	}
	if l.MaxEntryBytes <= 0 {
		l.MaxEntryBytes = d.MaxEntryBytes
	}
	if l.MaxTotalBytes <= 0 {
		l.MaxTotalBytes = d.MaxTotalBytes
	}
	if l.MaxDepth <= 0 {
		l.MaxDepth = d.MaxDepth
	}
	return l
}

// Limit names the field of [Limits] an archive tripped.
type Limit string

// The limits a [LimitError] can name.
const (
	LimitEntries    Limit = "entries"
	LimitEntryBytes Limit = "entry size"
	LimitTotalBytes Limit = "total size"
	LimitDepth      Limit = "depth"
)

// UnsupportedError wraps an archive-level refusal (unsupported format,
// unreadable bytes, tripped limit, unsafe entry path, or password-locked
// archive).
type UnsupportedError struct {
	Err error
}

func (e *UnsupportedError) Error() string { return e.Err.Error() }
func (e *UnsupportedError) Unwrap() error { return e.Err }

// LimitError reports an archive refused for tripping one of its [Limits]. It
// arrives inside an [UnsupportedError].
type LimitError struct {
	// Limit is the limit tripped.
	Limit Limit
	// Max is that limit's value.
	Max int64
	// Entry is the entry that tripped it, empty when the archive as a whole
	// did.
	Entry string
}

func (e *LimitError) Error() string {
	switch e.Limit {
	case LimitEntries:
		return fmt.Sprintf("archive exceeds maximum of %d entries", e.Max)
	case LimitEntryBytes:
		return fmt.Sprintf("archive entry %q exceeds maximum allowed size of %d bytes", e.Entry, e.Max)
	case LimitTotalBytes:
		return fmt.Sprintf("archive exceeds maximum total size of %d bytes when decompressed", e.Max)
	default:
		return fmt.Sprintf("archive entry %q exceeds maximum folder depth of %d", e.Entry, e.Max)
	}
}

// UnsafeEntryError reports an archive refused because an entry's name climbs
// out of it ("../x", "a/../../x", "..\x"): written out, it would land outside
// the folder the archive extracts into (Zip Slip). It arrives inside an
// [UnsupportedError].
type UnsafeEntryError struct {
	// Entry is the name as the archive gives it.
	Entry string
}

func (e *UnsafeEntryError) Error() string {
	return fmt.Sprintf("archive entry %q points outside the archive, so the archive was not opened", e.Entry)
}

// EncryptedError reports an archive, or an entry in one, that needs a
// password. Quark asks for none, so it cannot be read. It arrives inside an
// [UnsupportedError].
type EncryptedError struct {
	// Name is the encrypted entry, or the archive when its headers are
	// encrypted too.
	Name string
}

func (e *EncryptedError) Error() string {
	return fmt.Sprintf("%s is password-protected; Quark cannot open encrypted archives", e.Name)
}

// Entry describes one entry yielded while walking an [Archive].
type Entry struct {
	// Name is the entry's cleaned path, slash-separated, with no leading or
	// trailing slash.
	Name string
	// IsDir reports whether the entry is a directory.
	IsDir bool
	// IsLink reports whether the entry is a symlink or hard link.
	IsLink bool
	// Size is the decompressed length, negative when the archive does not say.
	Size int64
	// CompressedSize is the stored length, zero when the format does not say.
	CompressedSize int64
	// ModTime is the entry's modification time.
	ModTime time.Time
	// Open opens the entry's decompressed stream, wrapped with encryption
	// detection. For sequential formats (RAR, tar), Open must be called and
	// read during the visit callback if the entry's bytes are needed.
	Open func() (io.ReadCloser, error)
}

// Archive is an opened archive ready to be walked. Call Close when done.
type Archive struct {
	file      vfs.File
	path      string
	limits    Limits
	unwritten int64

	zip          *zip.Reader
	extractor    archiver.Extractor
	decompressor archiver.Decompressor
	input        io.Reader
}

// Open opens the archive at p in fsys and identifies its format. A name Quark
// does not read as an archive, or content no format matches, is an
// [*UnsupportedError].
func Open(ctx context.Context, fsys vfs.VFS, p string, limits Limits) (*Archive, error) {
	if !storageutil.IsSupportedArchive(p) {
		return nil, &UnsupportedError{Err: fmt.Errorf("%s is not an archive: supported formats are %s",
			path.Base(p), strings.Join(storageutil.SupportedArchiveExts(), ", "))}
	}
	f, err := fsys.Open(ctx, p)
	if err != nil {
		return nil, err
	}
	limits = limits.WithDefaults()
	a := &Archive{file: f, path: p, limits: limits, unwritten: limits.MaxTotalBytes}
	if err := a.identify(ctx); err != nil {
		_ = f.Close()
		return nil, err
	}
	return a, nil
}

// Close closes the underlying archive file.
func (a *Archive) Close() error { return a.file.Close() }

// Limits returns the effective limits enforced by this archive.
func (a *Archive) Limits() Limits { return a.limits }

// IsDecompressor reports whether the archive is a bare compressed stream
// (such as .gz, .bz2, .xz, or .zst holding a single file rather than an archive).
func (a *Archive) IsDecompressor() bool { return a.decompressor != nil }

// CapReader wraps r so reading past MaxEntryBytes (or past the archive's
// remaining MaxTotalBytes budget when countTotal is true) fails with
// [*LimitError] wrapped in [*UnsupportedError].
func (a *Archive) CapReader(r io.Reader, name string, countTotal bool) io.Reader {
	var total *int64
	if countTotal {
		total = &a.unwritten
	}
	return &capReader{
		r:      r,
		left:   a.limits.MaxEntryBytes,
		total:  total,
		name:   name,
		limits: a.limits,
	}
}

// EntryTooLarge returns an [*UnsupportedError] wrapping a [*LimitError] for an
// entry exceeding [Limits.MaxEntryBytes].
func (a *Archive) EntryTooLarge(name string) error {
	return entryTooLarge(name, a.limits)
}

func (a *Archive) identify(ctx context.Context) error {
	if storageutil.IsZipArchive(a.path) {
		size, err := a.file.Seek(0, io.SeekEnd)
		if err != nil {
			return fmt.Errorf("failed to size archive: %w", err)
		}
		// ErrInsecurePath (under GODEBUG=zipinsecurepath=0) comes with a
		// usable reader; Walk refuses the escaping name itself, with the
		// error that names it.
		a.zip, err = zip.NewReader(a.file, size)
		if err != nil && !errors.Is(err, zip.ErrInsecurePath) {
			return &UnsupportedError{Err: fmt.Errorf("%s is not a readable zip archive: %w", path.Base(a.path), err)}
		}
		return nil
	}

	format, input, err := archiver.Identify(ctx, path.Base(a.path), a.file)
	if errors.Is(err, archiver.NoMatch) {
		return &UnsupportedError{Err: fmt.Errorf("%s is not a readable archive", path.Base(a.path))}
	}
	if err != nil {
		return fmt.Errorf("failed to identify archive format: %w", err)
	}
	a.input = input
	if ex, ok := format.(archiver.Extractor); ok {
		a.extractor = ex
		return nil
	}
	if d, ok := format.(archiver.Decompressor); ok {
		a.decompressor = d
		return nil
	}
	return &UnsupportedError{Err: fmt.Errorf("archive format %T cannot be read", format)}
}

// Walk calls visit for every entry of the archive, in archive order, and
// refuses the archive once it passes a limit or an unsafe entry name.
// Returning [fs.SkipAll] from visit stops the walk cleanly without error.
func (a *Archive) Walk(ctx context.Context, visit func(Entry) error) error {
	count := 0
	var declared int64
	check := func(raw string, e Entry) (string, error) {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		count++
		if count > a.limits.MaxEntries {
			return "", limitError(LimitEntries, int64(a.limits.MaxEntries), "")
		}
		name, err := SafeEntryName(raw)
		if err != nil {
			return "", err
		}
		if strings.Count(name, "/")+1 > a.limits.MaxDepth {
			return "", limitError(LimitDepth, int64(a.limits.MaxDepth), name)
		}
		// Subtracting rather than adding keeps a declared size near
		// MaxInt64 from wrapping the sum round to something small.
		if e.Size > 0 {
			if e.Size > a.limits.MaxTotalBytes-declared {
				return "", limitError(LimitTotalBytes, a.limits.MaxTotalBytes, "")
			}
			declared += e.Size
		}
		return name, nil
	}
	visitNamed := func(name string, e Entry) error {
		if name == "" {
			return nil
		}
		e.Name = name
		return visit(e)
	}
	counted := func(raw string, e Entry) error {
		name, err := check(raw, e)
		if err != nil {
			return err
		}
		return visitNamed(name, e)
	}

	switch {
	case a.zip != nil:
		names := make([]string, len(a.zip.File))
		for i, f := range a.zip.File {
			name, err := check(f.Name, zipEntry(f))
			if err != nil {
				return err
			}
			names[i] = name
		}
		for i, f := range a.zip.File {
			if err := visitNamed(names[i], zipEntry(f)); err != nil {
				if errors.Is(err, fs.SkipAll) {
					return nil
				}
				return err
			}
		}
		return nil
	case a.decompressor != nil:
		err := counted(storageutil.ArchiveStem(a.path), Entry{
			Size: -1,
			Open: func() (io.ReadCloser, error) {
				rc, err := a.decompressor.OpenReader(a.input)
				return a.readable(path.Base(a.path), rc, err)
			},
		})
		if errors.Is(err, fs.SkipAll) {
			return nil
		}
		return err
	}

	err := a.extractor.Extract(ctx, a.input, func(_ context.Context, af archiver.FileInfo) error {
		return counted(af.NameInArchive, Entry{
			IsDir:   af.IsDir(),
			IsLink:  af.LinkTarget != "" || af.Mode()&fs.ModeSymlink != 0,
			Size:    af.Size(),
			ModTime: af.ModTime(),
			Open: func() (io.ReadCloser, error) {
				if hdr, ok := af.Header.(*rardecode.FileHeader); ok && hdr.Encrypted {
					return nil, &UnsupportedError{Err: &EncryptedError{Name: af.NameInArchive}}
				}
				rc, err := af.Open()
				return a.readable(af.NameInArchive, rc, err)
			},
		})
	})
	if errors.Is(err, fs.SkipAll) {
		return nil
	}
	var unsupported *UnsupportedError
	if errors.As(err, &unsupported) {
		return unsupported
	}
	if err != nil {
		if _, is7z := a.extractor.(archiver.SevenZip); is7z && sevenZipHeaderHasAES(a.file) {
			return &UnsupportedError{Err: &EncryptedError{Name: path.Base(a.path)}}
		}
	}
	return EncryptedOr(path.Base(a.path), err)
}

// sevenZipHeaderHasAES checks a 7z archive's bounded next-header block for the
// standard 7z AES-256-SHA256 coder ID (06 f1 07 01). bodgit/sevenzip always
// passes an empty password into aes7z when none is configured rather than
// returning "aes7z: no password set", which surfaces as a generic parse or
// checksum error on password-locked 7z archives (#4910).
func sevenZipHeaderHasAES(r io.ReaderAt) bool {
	if r == nil {
		return false
	}
	var start [32]byte
	if _, err := r.ReadAt(start[:], 0); err != nil {
		return false
	}
	if !bytes.Equal(start[:6], []byte{'7', 'z', 0xBC, 0xAF, 0x27, 0x1C}) {
		return false
	}
	nextOffset := binary.LittleEndian.Uint64(start[12:20])
	nextSize := binary.LittleEndian.Uint64(start[20:28])
	const maxInspectHeader = 1 << 20 // 1 MiB cap
	if nextSize == 0 || nextSize > maxInspectHeader || nextOffset > math.MaxInt64-32 {
		return false
	}
	hdr := make([]byte, nextSize)
	if _, err := r.ReadAt(hdr, 32+int64(nextOffset)); err != nil {
		return false
	}
	return bytes.Contains(hdr, []byte{0x06, 0xF1, 0x07, 0x01})
}

// WalkCapped opens the archive at p in fsys and walks its entries with every
// [Entry.Open] stream automatically capped at [Limits.MaxEntryBytes] and the
// archive-wide [Limits.MaxTotalBytes] budget.
func WalkCapped(ctx context.Context, fsys vfs.VFS, p string, limits Limits, visit func(Entry) error) error {
	a, err := Open(ctx, fsys, p, limits)
	if err != nil {
		return err
	}
	defer func() { _ = a.Close() }()

	return a.Walk(ctx, func(e Entry) error {
		rawOpen := e.Open
		e.Open = func() (io.ReadCloser, error) {
			if e.Size > a.limits.MaxEntryBytes {
				return nil, entryTooLarge(e.Name, a.limits)
			}
			rc, err := rawOpen()
			if err != nil {
				return nil, err
			}
			return struct {
				io.Reader
				io.Closer
			}{
				Reader: a.CapReader(rc, e.Name, true),
				Closer: rc,
			}, nil
		}
		return visit(e)
	})
}

func (a *Archive) readable(name string, rc io.ReadCloser, err error) (io.ReadCloser, error) {
	if err != nil {
		return nil, EncryptedOr(name, err)
	}
	return encryptionAwareReader{ReadCloser: rc, name: name}, nil
}

type encryptionAwareReader struct {
	io.ReadCloser
	name string
}

func (r encryptionAwareReader) Read(p []byte) (int, error) {
	n, err := r.ReadCloser.Read(p)
	if err != nil && !errors.Is(err, io.EOF) {
		err = EncryptedOr(r.name, err)
	}
	return n, err
}

// EncryptedOr turns err into an [*UnsupportedError] wrapping an
// [*EncryptedError] naming name when err says a password is needed, and returns
// err unchanged otherwise. rardecode has sentinels for it; sevenzip has only
// its AES reader's message, with no exported error to match, which is why that
// one is matched by text.
func EncryptedOr(name string, err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, rardecode.ErrArchiveEncrypted) ||
		errors.Is(err, rardecode.ErrArchivedFileEncrypted) ||
		errors.Is(err, rardecode.ErrBadPassword) ||
		strings.Contains(err.Error(), "aes7z: no password set") {
		return &UnsupportedError{Err: &EncryptedError{Name: name}}
	}
	return err
}

func zipEntry(f *zip.File) Entry {
	return Entry{
		IsDir:          f.FileInfo().IsDir(),
		IsLink:         f.Mode()&fs.ModeSymlink != 0,
		Size:           int64(min(f.UncompressedSize64, math.MaxInt64)),
		CompressedSize: int64(min(f.CompressedSize64, math.MaxInt64)),
		ModTime:        f.Modified,
		Open: func() (io.ReadCloser, error) {
			// Bit 0 of the general purpose flags marks an entry encrypted,
			// ZipCrypto and AES alike; Go's reader would hand back the
			// ciphertext, or a checksum error after it.
			if f.Flags&0x1 != 0 {
				return nil, &UnsupportedError{Err: &EncryptedError{Name: f.Name}}
			}
			return OpenZipEntry(f)
		},
	}
}

// zipMethodNames names the compression methods a zip may declare beyond
// Store (0) and Deflate (8).
var zipMethodNames = map[uint16]string{
	1:  "Shrink",
	2:  "Reduce",
	6:  "Implode",
	9:  "Deflate64",
	12: "BZIP2",
	14: "LZMA",
	93: "Zstandard",
	95: "XZ",
	96: "JPEG",
	97: "WavPack",
	98: "PPMd",
}

// OpenZipEntry opens a zip entry, translating an unsupported compression method
// into an [*UnsupportedError] that names the method and the fix.
func OpenZipEntry(f *zip.File) (io.ReadCloser, error) {
	rc, err := f.Open()
	if err == nil {
		return rc, nil
	}
	if f.Method != zip.Store && f.Method != zip.Deflate {
		name, known := zipMethodNames[f.Method]
		if !known {
			name = fmt.Sprintf("method %d", f.Method)
		}
		return nil, &UnsupportedError{Err: fmt.Errorf(
			"archive entry %s uses %s compression, which is not supported; re-create the archive using standard Deflate compression",
			f.Name, name)}
	}
	return nil, fmt.Errorf("failed to open archive entry %s: %w", f.Name, err)
}

// SafeEntryName cleans an archive entry name and refuses the archive if the
// name climbs out of it or contains a NUL byte.
func SafeEntryName(raw string) (string, error) {
	if strings.ContainsRune(raw, 0) || climbsOut(raw) || climbsOut(strings.ReplaceAll(raw, `\`, "/")) {
		return "", &UnsupportedError{Err: &UnsafeEntryError{Entry: raw}}
	}
	return EntryName(raw), nil
}

// EntryName cleans an entry's name to a slash-separated path with no leading
// or trailing slash. A name that climbs out of the archive is "".
func EntryName(raw string) string {
	p := path.Clean(filepath.ToSlash(raw))
	if p == ".." || strings.HasPrefix(p, "../") {
		return ""
	}
	p = strings.TrimLeft(p, "/")
	if p == "." {
		return ""
	}
	return p
}

func climbsOut(parts ...string) bool {
	rel := filepath.Join(append([]string{"."}, parts...)...)
	return rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

type capReader struct {
	r      io.Reader
	left   int64
	total  *int64
	name   string
	limits Limits
}

func (c *capReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.left -= int64(n)
	if c.left < 0 {
		return 0, entryTooLarge(c.name, c.limits)
	}
	if c.total != nil {
		*c.total -= int64(n)
		if *c.total < 0 {
			return 0, limitError(LimitTotalBytes, c.limits.MaxTotalBytes, "")
		}
	}
	return n, err
}

func entryTooLarge(name string, limits Limits) error {
	return limitError(LimitEntryBytes, limits.MaxEntryBytes, name)
}

func limitError(limit Limit, maxValue int64, entry string) error {
	return &UnsupportedError{Err: &LimitError{Limit: limit, Max: maxValue, Entry: entry}}
}
