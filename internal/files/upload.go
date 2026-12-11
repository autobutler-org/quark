package files

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"io/fs"
	"log"
	"log/slog"
	"mime/multipart"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	// DefaultSessionTTL is how long an idle session survives before the sweeper
	// takes its bytes back. A multi-gigabyte upload over a bad link can take
	// hours, and a browser tab that is closed and reopened the next morning
	// should still be able to resume, so the window is generous — the cost of
	// getting it wrong is a restarted upload, not lost data.
	DefaultSessionTTL = 24 * time.Hour

	// DefaultSweepInterval is how often StartSweeper looks for expired sessions.
	DefaultSweepInterval = time.Hour

	// MaxSessionsPerUser is how many sessions one account may hold open at
	// once (#2756). Each holds an open file and its staged bytes until it
	// commits, is deleted or expires. The app uploads 4 files at a time, so
	// this leaves room for several devices and abandoned sessions.
	MaxSessionsPerUser = 32

	// MaxSessions is how many sessions the process holds open at once,
	// across every account, which bounds the open files they cost.
	MaxSessions = 256
)

// contentRangeUnit is the only unit the chunk endpoint accepts. RFC 7233 allows
// others; nothing sends them.
const contentRangeUnit = "bytes "

var (
	// ErrSessionNotFound covers unknown, completed and expired sessions alike.
	// The client's only recourse is a new session from byte zero, and telling
	// the three apart would leak how long a stranger's upload has been running.
	ErrSessionNotFound error = serverutil.NewHttpError(http.StatusNotFound, "uploadutil: upload session not found")

	// ErrInvalidRange marks a chunk the server cannot place: a malformed
	// Content-Range, a total that contradicts the session, or a body whose
	// length disagrees with the range it claims to carry.
	ErrInvalidRange error = serverutil.NewHttpError(http.StatusBadRequest, "uploadutil: invalid content range")

	// ErrInvalidRequest marks a session that cannot be opened as described.
	ErrInvalidRequest error = serverutil.NewHttpError(http.StatusBadRequest, "uploadutil: invalid upload session request")

	// ErrChecksumMismatch is a fully staged upload whose bytes do not hash to
	// the SHA-256 its session was opened with. The session ends and nothing is
	// written; the endpoint answers 422.
	ErrChecksumMismatch error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "uploadutil: uploaded file did not match its checksum")

	// ErrTooManySessions refuses a session past MaxSessionsPerUser or
	// MaxSessions. The client finishes or cancels one first, or waits for an
	// abandoned one to expire.
	ErrTooManySessions error = serverutil.NewHttpError(http.StatusTooManyRequests, "uploadutil: too many upload sessions open")

	// ErrNoDestination means there is nowhere for the finished file to land, so
	// there is no point collecting bytes for it.
	ErrNoDestination error = serverutil.NewHttpError(http.StatusNotFound, "uploadutil: no writable upload destination")

	// ErrInvalidBody marks a multipart body that could not be read to its
	// end: cut off, or not multipart at all. The files before the break have
	// landed; the client has to resend the rest.
	ErrInvalidBody error = serverutil.NewHttpError(http.StatusBadRequest, "uploadutil: malformed multipart body")

	// ErrNoFiles marks a multipart body that saved nothing: no part named
	// "files", or every such part lacked a file name. A thumbnail or any
	// other part does not count. The text is the 400 POST /files/upload
	// returns.
	ErrNoFiles error = serverutil.NewHttpError(http.StatusBadRequest, "no files in upload; send each file as a multipart part named files")
)

// ContentRange is a parsed Content-Range request header: `bytes 0-262143/1000000`.
// End is inclusive, matching the header and Google's resumable upload protocol,
// so a chunk carries End-Start+1 bytes.
type ContentRange struct {
	Start int64
	End   int64
	Total int64
}

// Length is the number of bytes the chunk body must carry.
func (r ContentRange) Length() int64 {
	return r.End - r.Start + 1
}

// ParseContentRange reads the header a chunk PUT must carry. Every failure
// wraps ErrInvalidRange, which the HTTP layer turns into a 400: a client that
// cannot state which bytes it is sending has nothing the server can commit.
//
// The `bytes */SIZE` form RFC 7233 allows for asking what the server has is
// deliberately rejected — that question is GET on the session, which answers
// with the offset in the body rather than in a header.
func ParseContentRange(header string) (ContentRange, error) {
	trimmed := strings.TrimSpace(header)
	if trimmed == "" {
		return ContentRange{}, fmt.Errorf("%w: missing Content-Range header", ErrInvalidRange)
	}
	if !strings.HasPrefix(trimmed, contentRangeUnit) {
		return ContentRange{}, fmt.Errorf("%w: %q is not a byte range", ErrInvalidRange, header)
	}

	spec := strings.TrimSpace(strings.TrimPrefix(trimmed, contentRangeUnit))
	rangePart, totalPart, ok := strings.Cut(spec, "/")
	if !ok {
		return ContentRange{}, fmt.Errorf("%w: %q has no total size", ErrInvalidRange, header)
	}
	startPart, endPart, ok := strings.Cut(rangePart, "-")
	if !ok {
		return ContentRange{}, fmt.Errorf("%w: %q has no byte range", ErrInvalidRange, header)
	}

	start, err := strconv.ParseInt(startPart, 10, 64)
	if err != nil {
		return ContentRange{}, fmt.Errorf("%w: bad range start in %q", ErrInvalidRange, header)
	}
	end, err := strconv.ParseInt(endPart, 10, 64)
	if err != nil {
		return ContentRange{}, fmt.Errorf("%w: bad range end in %q", ErrInvalidRange, header)
	}
	total, err := strconv.ParseInt(totalPart, 10, 64)
	if err != nil {
		return ContentRange{}, fmt.Errorf("%w: bad total size in %q", ErrInvalidRange, header)
	}

	parsed := ContentRange{Start: start, End: end, Total: total}
	if start < 0 || end < start || total <= 0 || end >= total {
		return ContentRange{}, fmt.Errorf("%w: %q is not a satisfiable range", ErrInvalidRange, header)
	}
	return parsed, nil
}

// Destination is where an upload lands: the files namespace of the device it
// names, looked up in the registry, plus the bus that announces the arrival.
// The multipart endpoint and a chunked session both write through it, so every
// upload to every device has one writer, [vfs.VFS.Write] or
// [vfs.FileMover.MoveFileIn] (#2643).
type Destination struct {
	Registry vfs.Registry
	EventBus *eventbus.Bus
}

// UploadedFile is one file an upload wrote.
type UploadedFile struct {
	// Path is where the file landed, files-relative, after any file_(1) rename.
	Path string
	// Created is false when the upload replaced a file that was already there.
	Created bool
	// SourceName is the file name the client sent, before any rename. A
	// sidecar part names its file by it.
	SourceName string
}

// SidecarFunc receives a part of a multipart upload that is not a file, with
// the files written so far, while the part can still be read. A client
// sends a file's thumbnail and preview this way (#2379), right after the file.
type SidecarFunc func(part *multipart.Part, written []UploadedFile)

// WriteFileParams is one finished file on its way into the namespace.
type WriteFileParams struct {
	Ctx context.Context
	// Reader is positioned at the first byte of the file and read to EOF.
	Reader io.Reader
	// SourcePath, when set, is the host file Reader reads. A namespace that can
	// take the file by rename ([vfs.FileMover]) moves it instead of copying it,
	// and the file is gone afterwards; any other destination reads Reader.
	SourcePath string
	RootDir    string
	FileName   string
	Serial     string
	Overwrite  bool
	// KeepBoth lands a file whose name is taken under the first free
	// storageutil.NumberedName. With neither it nor Overwrite, a taken name is
	// vfs.ErrConflict (#2016).
	KeepBoth bool
	// BeforeOverwrite, when set, is called with the file's path just before
	// the write replaces it, while the old content is still there to snapshot.
	BeforeOverwrite func(path string)
}

// WriteFileResult reports where the file ended up, API-relative.
type WriteFileResult struct {
	Path string
	// Created is false when the write replaced a file that was already there.
	Created bool
}

// WriteMultipartParams is a whole multipart body on its way into the
// namespace: however many files the client attached, streamed part by part
// rather than buffered.
type WriteMultipartParams struct {
	Ctx context.Context
	// FS is the namespace the parts are written into.
	FS vfs.VFS
	// Reader is the request's multipart body, read to its last part.
	Reader *multipart.Reader
	// RootDir is the directory the files land in; it is created if missing.
	RootDir string
	// Overwrite lets a part replace a file that is already there.
	Overwrite bool
	// KeepBoth lands a part whose name is taken under a free numbered name.
	KeepBoth bool
	// Sidecar, when set, is handed every part that is not a file.
	Sidecar SidecarFunc
	// BeforeOverwrite, when set, is called with a file's path just before a
	// part replaces it, while the old content is still there to snapshot.
	BeforeOverwrite func(path string)
}

// WriteMultipartResult lists the files a multipart body wrote, in the order
// they arrived. When the write fails partway it still lists the files that
// landed before the failure.
type WriteMultipartResult struct {
	Written []UploadedFile
}

// Sidecars attaches the thumbnail and preview parts of a multipart upload to
// the files they belong to (#2379, #4470). A client sends each one right
// after its file, as a part named "thumbnail" or "preview" whose filename is
// the file's own. Pass its Attach as the writer's Sidecar.
type Sidecars struct {
	// Database stores a photo's hashes for duplicate detection. Nil skips
	// them.
	Database *db.DatabaseSqlc
	// FS is the namespace the files are written into, read back for a
	// photo's content hash. Nil stores only the perceptual hash.
	FS vfs.VFS
	// Serial is the device the upload goes to, empty for the internal one.
	Serial string
}

// OffsetMismatchError is the resync signal. The client asked to append at a
// byte the server is not sitting on, which is what happens when a response was
// lost in flight or a chunk failed halfway; the committed offset travels with
// the error so the HTTP layer can hand it back in one round trip instead of
// making the client ask.
type OffsetMismatchError struct {
	Start  int64
	Offset int64
}

func (e *OffsetMismatchError) Error() string {
	return fmt.Sprintf("chunk starts at %d but %d bytes are committed", e.Start, e.Offset)
}

func (e *OffsetMismatchError) HTTPStatus() int { return http.StatusConflict }

func (e *OffsetMismatchError) GetStatus() int { return http.StatusConflict }

// GetHeaders returns the X-Upload-Offset header so the client can resync
// without a second round trip.
func (e *OffsetMismatchError) GetHeaders() http.Header {
	return http.Header{"X-Upload-Offset": []string{strconv.FormatInt(e.Offset, 10)}}
}

// SessionStore holds the in-flight resumable uploads. Sessions live in memory
// only: a restart drops them, the client sees a 404 on its next chunk and
// starts the file over. Persisting them would mean reconciling the map with
// the staged files on disk on every boot, for a case that costs one restarted
// upload.
type SessionStore struct {
	// mu guards sessions. It is never held while a session's own lock is taken
	// — Sweep and Close collect first and clean up after releasing it — so a
	// long chunk write cannot block session lookups on unrelated uploads.
	mu       sync.Mutex
	sessions map[string]*session
	// finished holds each account's ended sessions, oldest first, at most
	// MaxFinishedSessionsPerUser of them. Guarded by mu.
	finished map[int64][]SessionSummary

	// stagingMu guards prepared: the staging dirs this store has cleared of
	// what an earlier process stranded. It is held across the clear, so no
	// session stages in a dir until the clear is done.
	stagingMu sync.Mutex
	prepared  map[string]bool

	// stagingDir is the internal drive's. A USB drive's sessions stage on the
	// drive itself, beside its files (#3970).
	stagingDir string
	ttl        time.Duration
	now        func() time.Time
}

// NewSessionStoreParams configures a store. Both fields have production
// defaults so tests can pin a temp dir and a short TTL without the rest of the
// codebase caring.
type NewSessionStoreParams struct {
	// StagingDir is where partial uploads to the internal drive are staged.
	// Empty means the data dir's tmp area. An upload to a USB drive stages on
	// that drive whatever this says.
	StagingDir string
	// TTL overrides DefaultSessionTTL. Zero means the default.
	TTL time.Duration
	// Now is the clock sessions expire by. Nil means time.Now.
	Now func() time.Time
}

// NewSessionStore builds an empty store. It starts no goroutine and touches no
// disk — every dependency graph in the process builds one of these, including
// the ones in tests that never upload anything. Call StartSweeper once, from
// server startup, to give it a heartbeat.
func NewSessionStore(params NewSessionStoreParams) *SessionStore {
	stagingDir := params.StagingDir
	if stagingDir == "" {
		stagingDir = filepath.Join(storageutil.GetDataDir(), "tmp", stagingDirName)
	}
	ttl := params.TTL
	if ttl <= 0 {
		ttl = DefaultSessionTTL
	}
	now := params.Now
	if now == nil {
		now = time.Now
	}
	return &SessionStore{
		sessions:   make(map[string]*session),
		finished:   make(map[int64][]SessionSummary),
		prepared:   make(map[string]bool),
		stagingDir: stagingDir,
		ttl:        ttl,
		now:        now,
	}
}

// CreateSessionParams opens a session for one file.
type CreateSessionParams struct {
	// Ctx bounds the check for a name already in use and the lookup of where
	// to stage. Nil means background.
	Ctx         context.Context
	Destination Destination
	RootDir     string
	FileName    string
	TotalSize   int64
	Serial      string
	Overwrite   bool
	// KeepBoth commits under a free numbered name if the name is taken.
	// Setting it with Overwrite is ErrInvalidRequest; setting neither makes a
	// taken name vfs.ErrConflict, at creation as well as at commit.
	KeepBoth bool
	// SHA256 is the hash the client computed for the whole file, as 64
	// lowercase hex characters. Empty skips the check; anything else that is
	// not that shape is ErrInvalidRequest. When set, the commit hashes the
	// staged bytes first and refuses with ErrChecksumMismatch if they differ.
	SHA256 string
	// UserID is who opened the session. Every later call on it has to come
	// from the same user; anyone else is told it does not exist (#1903).
	UserID int64
}

// CreateSessionResult is what the client needs to start sending.
type CreateSessionResult struct {
	SessionID string
	Offset    int64
	ExpiresAt time.Time
}

// WriteChunkParams is one chunk PUT.
type WriteChunkParams struct {
	Ctx         context.Context
	Destination Destination
	SessionID   string
	UserID      int64
	Range       ContentRange
	// Body carries exactly Range.Length() bytes. Anything else is a 400.
	Body io.Reader
	// BeforeOverwrite, when set, is called with the finished file's path just
	// before the commit replaces a file on the internal device, while the old
	// content is still there to snapshot. A session for a device addressed by
	// serial never calls it: version history lives on the internal device.
	BeforeOverwrite func(path string)
}

// WriteChunkResult is the committed offset after the chunk, and — once the last
// byte lands — where the finished file went.
type WriteChunkResult struct {
	SessionID string
	Offset    int64
	Complete  bool
	Path      string
	// Serial is the device the finished file went to.
	Serial string
	// Created is false when the finished file replaced one already there.
	Created bool
	// SHA256 is the verified hash of the finished file, set only when the
	// session was opened with one.
	SHA256 string
	// ProgressDue is true when this chunk is the first to land at least
	// ProgressInterval after the last one that was. The caller publishes a
	// progress hint then, so a fast upload does not flood the event stream.
	ProgressDue bool
}

// DescribeSessionParams asks what a session has committed.
type DescribeSessionParams struct {
	SessionID string
	UserID    int64
}

// DescribeSessionResult is everything a resuming client needs to pick up where
// it left off.
type DescribeSessionResult struct {
	SessionID string
	Offset    int64
	TotalSize int64
	FileName  string
	RootDir   string
	ExpiresAt time.Time
}

// DeleteSessionParams abandons a session.
type DeleteSessionParams struct {
	SessionID string
	UserID    int64
}

// DeleteSessionResult is empty; the call either found the session or did not.

// SweepResult reports what a sweep reclaimed.
type SweepResult struct {
	Expired int
}

// SessionState is where an upload session is, as ListSessions reports it.
type SessionState string

const (
	// SessionUploading is a session still taking chunks.
	SessionUploading SessionState = "uploading"
	// SessionCommitting is a session whose last byte has landed and whose file
	// is being flushed and moved into place, which on a slow disk can take
	// minutes.
	SessionCommitting SessionState = "committing"
	// SessionCompleted is a session whose file landed.
	SessionCompleted SessionState = "completed"
	// SessionFailed is a session whose file can never land: its name was taken,
	// or the destination refused it.
	SessionFailed SessionState = "failed"
	// SessionCanceled is a session its owner deleted.
	SessionCanceled SessionState = "canceled"
	// SessionExpired is a session that sat idle past its TTL.
	SessionExpired SessionState = "expired"
)

const (
	// ProgressInterval is the least time between two chunks that report
	// ProgressDue for one session.
	ProgressInterval = 2 * time.Second
	// MaxFinishedSessionsPerUser is how many ended sessions ListSessions keeps
	// for each account, newest first, so an upload that ends between two
	// polls still shows how it ended.
	MaxFinishedSessionsPerUser = 50
	// FinishedSessionMaxAge is how long an ended session stays listed.
	FinishedSessionMaxAge = 24 * time.Hour
)

// SessionSummary is one upload session as ListSessions reports it. It carries
// no file content and nothing the session's owner did not send.
type SessionSummary struct {
	SessionID string
	FileName  string
	RootDir   string
	// Serial is the device the file is going to. Empty is the internal drive.
	Serial    string
	TotalSize int64
	// Offset is how many bytes have been committed.
	Offset    int64
	State     SessionState
	CreatedAt time.Time
	// UpdatedAt is when the last chunk landed, or when the session ended.
	UpdatedAt time.Time
	// Error is diagnostic text for a failed session, not copy for a user.
	Error string
}

// ListSessionsParams names whose sessions to list. Only a session's owner sees
// it, the same as every other call on it.
type ListSessionsParams struct {
	UserID int64
}

// ListSessionsResult is the caller's sessions: those in flight, oldest first,
// then those that ended, newest first.
type ListSessionsResult struct {
	Active   []SessionSummary
	Finished []SessionSummary
}

// Writable reports whether an upload for this serial has anywhere to go. A
// session is worth opening only if the bytes it collects can eventually land.
func (d Destination) Writable(serial string) bool {
	_, err := vfs.FilesFS(d.Registry, serial)
	return err == nil
}

// WriteMultipartVFS streams every file part of a multipart body into the VFS
// namespace. Parts that are not files under the "files" form name are skipped,
// and each one is written straight from the wire — the body is never buffered.
// A body that saves no file is [ErrNoFiles]. The caller publishes the upload
// event once, after the last part lands.
func WriteMultipartVFS(params WriteMultipartParams) (WriteMultipartResult, error) {
	var result WriteMultipartResult
	// The destination directory is created with the first file, so a body
	// that saves nothing does not leave an empty folder behind.
	var dirReady bool

	for {
		part, err := params.Reader.NextPart()
		if errors.Is(err, io.EOF) {
			if len(result.Written) == 0 {
				return result, ErrNoFiles
			}
			return result, nil
		}
		if err != nil {
			return result, fmt.Errorf("%w: %w", ErrInvalidBody, err)
		}

		fileName := part.FileName()
		if part.FormName() != "files" || fileName == "" {
			if params.Sidecar != nil {
				params.Sidecar(part, result.Written)
			}
			part.Close()
			continue
		}
		if !dirReady && params.RootDir != "" {
			if err := params.FS.MkdirAll(params.Ctx, params.RootDir); err != nil {
				part.Close()
				return result, err
			}
			dirReady = true
		}

		// The client-supplied name never carries structure; rootDir does (#1603).
		opts := writeOptions(params.Overwrite)
		var created bool
		destPath, err := placeUnderFreeName(params.RootDir, filepath.Base(fileName), params.KeepBoth, func(p string) error {
			created = !params.Overwrite || !vfsExists(params.Ctx, params.FS, p)
			if !created && params.BeforeOverwrite != nil {
				params.BeforeOverwrite(p)
			}
			return params.FS.Write(params.Ctx, p, part, opts)
		})
		part.Close()
		if errors.Is(err, io.ErrUnexpectedEOF) {
			// The body ended inside the part: the client's connection, not
			// the disk. The atomic write left nothing under the name.
			return result, fmt.Errorf("%w: %w", ErrInvalidBody, err)
		}
		if err != nil {
			return result, err
		}
		result.Written = append(result.Written, UploadedFile{
			Path: destPath, Created: created, SourceName: filepath.Base(fileName),
		})
	}
}

// WriteFile streams one file into the destination and publishes the upload
// event the file index and the clients listen for.
func (d Destination) WriteFile(params WriteFileParams) (WriteFileResult, error) {
	// The client-supplied name never carries structure; rootDir does (#1603).
	fileName := filepath.Base(params.FileName)

	fsys, err := vfs.FilesFS(d.Registry, params.Serial)
	if err != nil {
		return WriteFileResult{}, ErrNoDestination
	}
	written, err := writeToVFS(fsys, params, fileName)
	if err != nil {
		return WriteFileResult{}, err
	}

	if d.EventBus != nil {
		d.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         params.RootDir,
			DeviceSerial: params.Serial,
		})
	}
	return WriteFileResult{Path: written.Path, Created: written.Created}, nil
}

// writeToVFS lands one file in fsys: moved in when it is already a host file
// and the namespace can take it by rename (#1828), streamed otherwise.
func writeToVFS(fsys vfs.VFS, params WriteFileParams, fileName string) (UploadedFile, error) {
	if params.RootDir != "" {
		if err := fsys.MkdirAll(params.Ctx, params.RootDir); err != nil {
			return UploadedFile{}, err
		}
	}
	opts := writeOptions(params.Overwrite)
	var created bool
	destPath, err := placeUnderFreeName(params.RootDir, fileName, params.KeepBoth, func(p string) error {
		created = !params.Overwrite || !vfsExists(params.Ctx, fsys, p)
		if !created && params.BeforeOverwrite != nil {
			params.BeforeOverwrite(p)
		}
		if mover, ok := fsys.(vfs.FileMover); ok && params.SourcePath != "" {
			return mover.MoveFileIn(params.Ctx, params.SourcePath, p, opts)
		}
		return fsys.Write(params.Ctx, p, params.Reader, opts)
	})
	return UploadedFile{Path: destPath, Created: created}, err
}

// vfsExists reports whether something occupies a path. Only a definite "not
// found" counts as absent: an upload that cannot tell is treated as replacing
// a file, which grants nothing, rather than creating one, which would.
func vfsExists(ctx context.Context, fsys vfs.VFS, p string) bool {
	_, err := fsys.Stat(ctx, p)
	return !errors.Is(err, vfs.ErrNotFound) && !errors.Is(err, fs.ErrNotExist)
}

// writeOptions is the precondition a write carries: without overwrite, a
// taken name is vfs.ErrConflict rather than a replaced file.
func writeOptions(overwrite bool) vfs.WriteOptions {
	if overwrite {
		return vfs.WriteOptions{}
	}
	return vfs.WriteOptions{IfNoneMatch: "*"}
}

// placeUnderFreeName calls place with dir/fileName and, when keepBoth is set
// and that name is taken, with each numbered name in turn until one is free.
// It returns the path place last tried. Every VFS reports a taken name before
// it reads anything, so retrying with the same reader is safe.
func placeUnderFreeName(dir, fileName string, keepBoth bool, place func(p string) error) (string, error) {
	for n := 0; ; n++ {
		p := path.Join(dir, storageutil.NumberedName(fileName, n))
		err := place(p)
		if !keepBoth || !errors.Is(err, vfs.ErrConflict) {
			return p, err
		}
	}
}

// gone reports that the device with this serial is no longer there to take
// an upload: its namespace is unregistered, or the namespace answers that its
// device is not attached.
func (d Destination) gone(ctx context.Context, serial string) bool {
	fsys, err := vfs.FilesFS(d.Registry, serial)
	if err != nil {
		return true
	}
	_, err = fsys.Stat(ctx, "")
	return errors.Is(err, vfs.ErrNotFound)
}

// taken reports whether a file already sits where an upload would land, so a
// session can be refused before its bytes are sent. Only a definite answer
// counts: an upload that cannot tell goes ahead, and the commit decides.
func (d Destination) taken(ctx context.Context, serial, rootDir, fileName string) bool {
	fsys, err := vfs.FilesFS(d.Registry, serial)
	if err != nil {
		return false
	}
	_, err = fsys.Stat(ctx, path.Join(rootDir, fileName))
	return err == nil
}

// stagingDirName is the directory, under a device data dir's tmp area, where
// partial uploads accumulate. It is deliberately outside the files
// namespace: a partial upload must never be listable as a real file.
const stagingDirName = "upload-sessions"

// stagingPattern names staged uploads. Clearing a staging dir removes only
// these.
const stagingPattern = "upload-*.part"

// session is one file in flight. Everything above the mutex is fixed when the
// session is created; everything below it moves as chunks arrive.
type session struct {
	id        string
	rootDir   string
	fileName  string
	totalSize int64
	serial    string
	overwrite bool
	keepBoth  bool
	// sha256 is the hash the finished file has to match, or empty.
	sha256 string
	// userID is who opened the session; nobody else can see or use it.
	userID    int64
	tempPath  string
	createdAt time.Time
	expiresAt time.Time

	// committed mirrors offset, and updatedAt (Unix nanoseconds) is when the
	// last chunk landed. Both are atomics so ListSessions can read them without
	// taking mu, which a chunk write or a commit holds for as long as the disk
	// takes.
	committed  atomic.Int64
	updatedAt  atomic.Int64
	committing atomic.Bool

	mu     sync.Mutex
	file   *os.File
	offset int64
	closed bool
	// lastProgress is when a chunk last reported ProgressDue.
	lastProgress time.Time
}

// CreateSession validates the upload and stages an empty temp file for it.
// Validation happens here rather than in the handler so the same guards apply
// to any future caller — and so a traversal attempt is refused before a single
// byte is staged, instead of after gigabytes have been written.
func (s *SessionStore) CreateSession(params CreateSessionParams) (CreateSessionResult, error) {
	// Structure travels in rootDir, never in the filename (#1603). The same
	// filepath.Base the multipart path applies is applied here, and again at
	// commit time, so removing either one does not reopen the hole.
	const fileNameCurrentDir = "."
	fileName := filepath.Base(strings.TrimSpace(params.FileName))
	if fileName == fileNameCurrentDir || fileName == ".." || fileName == string(filepath.Separator) {
		return CreateSessionResult{}, fmt.Errorf("%w: fileName is required", ErrInvalidRequest)
	}
	if params.TotalSize <= 0 {
		return CreateSessionResult{}, fmt.Errorf(
			"%w: totalSize must be greater than zero, got %d", ErrInvalidRequest, params.TotalSize)
	}
	rootDir, err := cleanRootDir(params.RootDir)
	if err != nil {
		return CreateSessionResult{}, err
	}
	if params.Overwrite && params.KeepBoth {
		return CreateSessionResult{}, fmt.Errorf("%w: choose overwrite or keepBoth, not both", ErrInvalidRequest)
	}
	if params.SHA256 != "" && !isSHA256Hex(params.SHA256) {
		return CreateSessionResult{}, fmt.Errorf(
			"%w: sha256 must be 64 lowercase hex characters", ErrInvalidRequest)
	}
	if !params.Destination.Writable(params.Serial) {
		return CreateSessionResult{}, ErrNoDestination
	}
	// A taken name is answered now, before the client sends a byte, rather
	// than after it has sent gigabytes. The commit checks again.
	if !params.Overwrite && !params.KeepBoth &&
		params.Destination.taken(orBackground(params.Ctx), params.Serial, rootDir, fileName) {
		return CreateSessionResult{}, fmt.Errorf("%w: %s", vfs.ErrConflict, path.Join(rootDir, fileName))
	}

	id, err := newSessionID()
	if err != nil {
		return CreateSessionResult{}, err
	}
	stagingDir, err := s.stagingDirFor(orBackground(params.Ctx), params.Destination, params.Serial)
	if err != nil {
		return CreateSessionResult{}, err
	}
	file, err := os.CreateTemp(stagingDir, stagingPattern)
	if err != nil {
		return CreateSessionResult{}, fmt.Errorf("failed to stage upload: %w", err)
	}

	const createdOffset = 0
	now := s.now()
	sess := &session{
		id:        id,
		rootDir:   rootDir,
		fileName:  fileName,
		totalSize: params.TotalSize,
		serial:    params.Serial,
		overwrite: params.Overwrite,
		keepBoth:  params.KeepBoth,
		sha256:    params.SHA256,
		userID:    params.UserID,
		tempPath:  file.Name(),
		createdAt: now,
		expiresAt: now.Add(s.ttl),
		file:      file,
		offset:    createdOffset,
		// The first progress hint comes ProgressInterval after the start,
		// not on the first chunk: creating the session is its own news.
		lastProgress: now,
	}
	sess.updatedAt.Store(now.UnixNano())

	if err := s.admit(sess); err != nil {
		sess.discard()
		return CreateSessionResult{}, err
	}

	return CreateSessionResult{
		SessionID: id,
		Offset:    createdOffset,
		ExpiresAt: sess.expiresAt,
	}, nil
}

// WriteChunk appends one chunk and, when the file is whole, moves it into the
// namespace. The server appends and never seeks: a chunk that does not start
// exactly at the committed offset is refused with that offset attached, so the
// client resyncs rather than punching a hole in the file.
func (s *SessionStore) WriteChunk(params WriteChunkParams) (WriteChunkResult, error) {
	sess, err := s.lookup(params.SessionID, params.UserID)
	if err != nil {
		return WriteChunkResult{}, err
	}
	if params.Range.Total != sess.totalSize {
		return WriteChunkResult{}, fmt.Errorf(
			"%w: range declares a %d byte file but the session was opened for %d",
			ErrInvalidRange, params.Range.Total, sess.totalSize)
	}

	// Held across the whole write: two chunks racing on one session would
	// otherwise interleave at the same offset and corrupt the file.
	sess.mu.Lock()
	defer sess.mu.Unlock()
	if sess.closed {
		return WriteChunkResult{}, fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
	}
	// A USB drive unplugged mid-upload took the staged file with it, so the
	// session can never finish. It ends now, and the client is told there is
	// nowhere for the file to go, rather than writing on to a dead file.
	if sess.serial != "" && params.Destination.gone(orBackground(params.Ctx), sess.serial) {
		err := fmt.Errorf("%w: device %q: %w", ErrNoDestination, sess.serial, vfs.ErrNotFound)
		s.endLocked(sess, SessionFailed, err.Error())
		s.forgetStagingDir(filepath.Dir(sess.tempPath))
		return WriteChunkResult{}, err
	}

	switch {
	case params.Range.End < sess.offset:
		// Entirely below the committed offset: this chunk was accepted before
		// and its response was lost on the way back. Answering 409 here would
		// strand a client that is doing exactly the right thing, so the write
		// is skipped and the current offset returned.
	case params.Range.Start != sess.offset:
		return WriteChunkResult{}, &OffsetMismatchError{Start: params.Range.Start, Offset: sess.offset}
	default:
		if err := sess.append(params.Range, params.Body); err != nil {
			return WriteChunkResult{}, err
		}
		sess.committed.Store(sess.offset)
		sess.updatedAt.Store(s.now().UnixNano())
	}

	if sess.offset < sess.totalSize {
		now := s.now()
		due := now.Sub(sess.lastProgress) >= ProgressInterval
		if due {
			sess.lastProgress = now
		}
		return WriteChunkResult{SessionID: sess.id, Offset: sess.offset, ProgressDue: due}, nil
	}
	// Every byte is staged. A replayed final chunk lands here too, which is
	// what makes a commit that failed on a full disk retryable: the client
	// resends the last chunk and the move into the namespace is attempted
	// again, rather than the session sitting complete-but-unwritten until it
	// expires.
	return s.commit(sess, params)
}

// DescribeSession is the resync path: after a dropped connection the client
// asks what landed instead of guessing.
func (s *SessionStore) DescribeSession(params DescribeSessionParams) (DescribeSessionResult, error) {
	sess, err := s.lookup(params.SessionID, params.UserID)
	if err != nil {
		return DescribeSessionResult{}, err
	}
	sess.mu.Lock()
	defer sess.mu.Unlock()
	if sess.closed {
		return DescribeSessionResult{}, fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
	}
	return DescribeSessionResult{
		SessionID: sess.id,
		Offset:    sess.offset,
		TotalSize: sess.totalSize,
		FileName:  sess.fileName,
		RootDir:   sess.rootDir,
		ExpiresAt: sess.expiresAt,
	}, nil
}

// DeleteSession drops a session and its staged bytes. Clients fire this when
// the user cancels, so the disk comes back immediately instead of at the TTL.
func (s *SessionStore) DeleteSession(params DeleteSessionParams) error {
	s.mu.Lock()
	sess, ok := s.sessions[params.SessionID]
	// Someone else's session is left alone and reported as missing, the same
	// as one that never existed.
	ok = ok && sess.userID == params.UserID
	if ok {
		delete(s.sessions, params.SessionID)
		s.recordLocked(sess, SessionCanceled, "")
	}
	s.mu.Unlock()

	if !ok {
		return fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
	}
	sess.discard()
	return nil
}

// Sweep expires every session past its deadline and deletes the bytes it
// staged. Without it an abandoned upload leaks its temp file forever, which on
// a device holding photo libraries is the difference between a full disk and a
// working one.
//
// It takes the clock rather than reading it so a test can force expiry outright
// instead of sleeping through a TTL.
func (s *SessionStore) Sweep(now time.Time) SweepResult {
	s.mu.Lock()
	expired := make([]*session, 0, len(s.sessions))
	for id, sess := range s.sessions {
		if now.After(sess.expiresAt) {
			expired = append(expired, sess)
			delete(s.sessions, id)
			s.recordLocked(sess, SessionExpired, "")
		}
	}
	s.mu.Unlock()

	// Deliberately outside the store lock: discard closes and unlinks files,
	// and it takes each session's own lock, which a chunk write may be holding.
	for _, sess := range expired {
		sess.discard()
	}
	return SweepResult{Expired: len(expired)}
}

// StartSweeper runs Sweep on a ticker until ctx is cancelled, then drops every
// remaining session. Called once from server startup — never from a
// constructor, so building a dependency graph in a test does not leave a
// goroutine behind.
func (s *SessionStore) StartSweeper(ctx context.Context, interval time.Duration) {
	if interval <= 0 {
		interval = DefaultSweepInterval
	}
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				s.Close()
				return
			case now := <-ticker.C:
				if result := s.Sweep(now); result.Expired > 0 {
					log.Printf("[upload] swept %d expired upload session(s)", result.Expired)
				}
			}
		}
	}()
}

// Close drops every session and its staged bytes. Sessions do not survive a
// restart, so leaving the files behind would only strand them.
func (s *SessionStore) Close() error {
	s.mu.Lock()
	remaining := make([]*session, 0, len(s.sessions))
	for id, sess := range s.sessions {
		remaining = append(remaining, sess)
		delete(s.sessions, id)
	}
	s.mu.Unlock()

	for _, sess := range remaining {
		sess.discard()
	}
	return nil
}

// ListSessions reports the caller's upload sessions: every one in flight and
// the ones that ended in the last FinishedSessionMaxAge. It reads only what a
// session keeps in atomics, so a chunk write or a slow commit never holds it up.
func (s *SessionStore) ListSessions(params ListSessionsParams) ListSessionsResult {
	now := s.now()
	s.mu.Lock()
	defer s.mu.Unlock()

	var result ListSessionsResult
	for _, sess := range s.sessions {
		if sess.userID == params.UserID {
			result.Active = append(result.Active, sess.summary(sess.liveState(), time.Unix(0, sess.updatedAt.Load()), ""))
		}
	}
	slices.SortFunc(result.Active, func(a, b SessionSummary) int { return a.CreatedAt.Compare(b.CreatedAt) })

	kept := s.finished[params.UserID][:0]
	for _, ended := range s.finished[params.UserID] {
		if now.Sub(ended.UpdatedAt) <= FinishedSessionMaxAge {
			kept = append(kept, ended)
		}
	}
	if len(kept) == 0 {
		delete(s.finished, params.UserID)
	} else {
		s.finished[params.UserID] = kept
	}
	for i := len(kept) - 1; i >= 0; i-- {
		result.Finished = append(result.Finished, kept[i])
	}
	return result
}

// recordLocked keeps how a session ended for ListSessions. Called with s.mu
// held.
func (s *SessionStore) recordLocked(sess *session, state SessionState, errText string) {
	ended := append(s.finished[sess.userID], sess.summary(state, s.now(), errText))
	if extra := len(ended) - MaxFinishedSessionsPerUser; extra > 0 {
		ended = slices.Delete(ended, 0, extra)
	}
	s.finished[sess.userID] = ended
}

// StagingDir is where partial uploads accumulate. Exported for tests that check
// nothing is left behind.
func (s *SessionStore) StagingDir() string {
	return s.stagingDir
}

// stagingDirFor is where a session for this serial stages. A USB drive's
// session stages on that drive, beside its files, so the commit is a rename
// on one filesystem rather than a copy off the internal drive (#3970). The
// internal drive, and a namespace that cannot take a file by rename, use the
// store's own dir. A drive that is gone is ErrNoDestination.
func (s *SessionStore) stagingDirFor(ctx context.Context, dest Destination, serial string) (string, error) {
	dir := s.stagingDir
	var err error
	fsys, fsErr := vfs.FilesFS(dest.Registry, serial)
	if mover, ok := fsys.(vfs.FileMover); fsErr == nil && ok && serial != "" {
		dir, err = mover.StagingDir(ctx, stagingDirName)
	} else {
		err = os.MkdirAll(dir, 0o755)
	}
	if errors.Is(err, vfs.ErrNotFound) {
		return "", fmt.Errorf("%w: device %q: %w", ErrNoDestination, serial, err)
	}
	if err != nil {
		return "", fmt.Errorf("failed to create upload staging directory: %w", err)
	}
	s.clearStranded(dir)
	return dir, nil
}

// clearStranded removes the staged uploads an earlier process left in dir,
// the first time this store stages there. Sessions live in memory, so a
// process that died mid-upload stranded its files, and on a USB drive nothing
// else clears them: the startup wipe covers only the internal data dir. Until
// the clear is done no session of this store has staged in dir, so every
// staged upload in it belongs to an earlier process.
func (s *SessionStore) clearStranded(dir string) {
	s.stagingMu.Lock()
	defer s.stagingMu.Unlock()
	if s.prepared[dir] {
		return
	}
	s.prepared[dir] = true
	// Glob fails only on a malformed pattern, and stagingPattern is constant.
	stranded, _ := filepath.Glob(filepath.Join(dir, stagingPattern))
	for _, p := range stranded {
		if err := os.Remove(p); err != nil && !os.IsNotExist(err) {
			log.Printf("[upload] failed to remove stranded upload %s: %v", p, err)
		}
	}
	if len(stranded) > 0 {
		log.Printf("[upload] cleared %d stranded upload(s) from %s", len(stranded), dir)
	}
}

// forgetStagingDir has the next session in dir clear it again. A drive
// unplugged mid-upload keeps the staged files its sessions could not remove,
// and the next session after it is plugged back in clears them.
func (s *SessionStore) forgetStagingDir(dir string) {
	s.stagingMu.Lock()
	delete(s.prepared, dir)
	s.stagingMu.Unlock()
}

// lookup resolves a session id for the user asking, expiring the session on
// the way past if its deadline has gone by. Lazy expiry means a session cannot
// be resumed between its deadline and the next sweep, which would otherwise be
// a window of up to DefaultSweepInterval. A session opened by someone else is
// not found, and is neither expired nor touched on their behalf.
func (s *SessionStore) lookup(id string, userID int64) (*session, error) {
	s.mu.Lock()
	sess, ok := s.sessions[id]
	ok = ok && sess.userID == userID
	expired := ok && s.now().After(sess.expiresAt)
	if expired {
		delete(s.sessions, id)
		s.recordLocked(sess, SessionExpired, "")
	}
	s.mu.Unlock()

	if !ok {
		return nil, fmt.Errorf("%w: %q", ErrSessionNotFound, id)
	}
	if expired {
		sess.discard()
		return nil, fmt.Errorf("%w: %q has expired", ErrSessionNotFound, id)
	}
	return sess, nil
}

// admit adds a new session unless that would put its owner past
// MaxSessionsPerUser or the store past MaxSessions. Sessions already past
// their deadline are dropped first, so an abandoned upload holds no slot
// between its deadline and the next sweep.
func (s *SessionStore) admit(sess *session) error {
	s.mu.Lock()
	var expired []*session
	owned := 0
	for id, other := range s.sessions {
		switch {
		case sess.createdAt.After(other.expiresAt):
			expired = append(expired, other)
			delete(s.sessions, id)
			s.recordLocked(other, SessionExpired, "")
		case other.userID == sess.userID:
			owned++
		}
	}
	full := owned >= MaxSessionsPerUser || len(s.sessions) >= MaxSessions
	if !full {
		s.sessions[sess.id] = sess
	}
	s.mu.Unlock()

	// Outside the store lock, as in Sweep.
	for _, other := range expired {
		other.discard()
	}
	if full {
		return ErrTooManySessions
	}
	return nil
}

// commit moves a fully staged file into the namespace. Called with the
// session's lock held.
func (s *SessionStore) commit(sess *session, params WriteChunkParams) (WriteChunkResult, error) {
	if err := sess.file.Sync(); err != nil {
		return WriteChunkResult{}, fmt.Errorf("failed to flush staged upload: %w", err)
	}
	// The staged bytes are checked before the move, not after it: a file that
	// fails never lands, so a bad overwrite cannot replace a good file and no
	// listing event goes out for something that was then removed (#4160).
	if sess.sha256 != "" {
		sum, err := sess.stagedSHA256()
		if err != nil {
			return WriteChunkResult{}, err
		}
		if sum != sess.sha256 {
			s.endLocked(sess, SessionFailed, ErrChecksumMismatch.Error())
			return WriteChunkResult{}, ErrChecksumMismatch
		}
	}
	if _, err := sess.file.Seek(0, io.SeekStart); err != nil {
		return WriteChunkResult{}, fmt.Errorf("failed to rewind staged upload: %w", err)
	}

	// SourcePath lets a host-backed namespace rename the staged file into
	// place rather than copy it (#1828). sess.file stays open across the move —
	// on the platforms we build for an open file can be renamed — so a failed
	// commit can still be retried, and discardLocked closes it afterwards.
	sess.committing.Store(true)
	defer sess.committing.Store(false)
	beforeOverwrite := params.BeforeOverwrite
	if sess.serial != "" {
		beforeOverwrite = nil
	}
	written, err := params.Destination.WriteFile(WriteFileParams{
		Ctx:             params.Ctx,
		Reader:          sess.file,
		SourcePath:      sess.tempPath,
		RootDir:         sess.rootDir,
		FileName:        sess.fileName,
		Serial:          sess.serial,
		Overwrite:       sess.overwrite,
		KeepBoth:        sess.keepBoth,
		BeforeOverwrite: beforeOverwrite,
	})
	if err != nil {
		// A transient failure (I/O, a full disk, a dropped request) keeps the
		// session so the client can resend the last chunk; re-staging gigabytes
		// to work around it would be the wrong trade. A failure no retry can
		// fix ends the session now rather than holding a full copy of the file
		// on disk until the TTL.
		if commitCannotSucceed(err) {
			s.endLocked(sess, SessionFailed, err.Error())
		}
		return WriteChunkResult{}, err
	}
	s.endLocked(sess, SessionCompleted, "")

	return WriteChunkResult{
		SessionID: sess.id,
		Offset:    sess.offset,
		Complete:  true,
		Path:      written.Path,
		Serial:    sess.serial,
		Created:   written.Created,
		SHA256:    sess.sha256,
	}, nil
}

// endLocked removes a session from the store, records how it ended, and
// discards its staged file. Called with the session's lock held.
func (s *SessionStore) endLocked(sess *session, state SessionState, errText string) {
	s.mu.Lock()
	delete(s.sessions, sess.id)
	s.recordLocked(sess, state, errText)
	s.mu.Unlock()
	sess.discardLocked()
}

// commitCannotSucceed reports a commit failure that resending the last chunk
// would only repeat: the name is taken and overwrite was not asked for, the
// destination escapes its root, or the namespace can never hold the file.
// Everything else is treated as transient.
func commitCannotSucceed(err error) bool {
	return errors.Is(err, vfs.ErrConflict) ||
		errors.Is(err, vfs.ErrPermissionDenied) ||
		errors.Is(err, vfs.ErrTooLarge)
}

// append writes one chunk at the committed offset. Called with the session's
// lock held.
func (sess *session) append(chunk ContentRange, body io.Reader) error {
	if _, err := sess.file.Seek(sess.offset, io.SeekStart); err != nil {
		return fmt.Errorf("failed to seek staged upload: %w", err)
	}

	want := chunk.Length()
	got, err := io.CopyN(sess.file, body, want)
	if err != nil || got != want {
		// Either the client lied about the length or the connection died
		// mid-chunk. Both mean the staged file now ends somewhere the client
		// does not expect, so it is cut back to the last committed byte and the
		// chunk is refused; the client resends from an offset that is still true.
		sess.rollback()
		return fmt.Errorf("%w: chunk body carried %d of the declared %d bytes", ErrInvalidRange, got, want)
	}

	// A body longer than its declared range means the two sides disagree about
	// what was just committed. Silently dropping the tail would leave that
	// disagreement in the file.
	var probe [1]byte
	if extra, _ := body.Read(probe[:]); extra > 0 {
		sess.rollback()
		return fmt.Errorf("%w: chunk body is longer than the declared %d bytes", ErrInvalidRange, want)
	}

	sess.offset += got
	return nil
}

// stagedSHA256 hashes the staged file from its first byte, streaming it so a
// multi-gigabyte upload costs one copy buffer. Called with the session's lock
// held, once every byte is staged.
func (sess *session) stagedSHA256() (string, error) {
	if _, err := sess.file.Seek(0, io.SeekStart); err != nil {
		return "", fmt.Errorf("failed to rewind staged upload: %w", err)
	}
	digest := sha256.New()
	if _, err := io.Copy(digest, sess.file); err != nil {
		return "", fmt.Errorf("failed to hash staged upload: %w", err)
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
}

// rollback cuts the staged file back to the committed offset after a failed
// chunk. Best effort: if the truncate itself fails there is nothing better to
// try, and the mismatch surfaces on the next chunk as a 409 the client can act on.
func (sess *session) rollback() {
	if err := sess.file.Truncate(sess.offset); err != nil {
		log.Printf("[upload] failed to roll back session %s to offset %d: %v", sess.id, sess.offset, err)
	}
}

// liveState is what a session in the store is doing right now.
func (sess *session) liveState() SessionState {
	if sess.committing.Load() {
		return SessionCommitting
	}
	return SessionUploading
}

// summary describes the session for ListSessions without taking its lock.
func (sess *session) summary(state SessionState, updatedAt time.Time, errText string) SessionSummary {
	return SessionSummary{
		SessionID: sess.id,
		FileName:  sess.fileName,
		RootDir:   sess.rootDir,
		Serial:    sess.serial,
		TotalSize: sess.totalSize,
		Offset:    sess.committed.Load(),
		State:     state,
		CreatedAt: sess.createdAt,
		UpdatedAt: updatedAt,
		Error:     errText,
	}
}

// discard closes the staged file and unlinks it.
func (sess *session) discard() {
	sess.mu.Lock()
	defer sess.mu.Unlock()
	sess.discardLocked()
}

// discardLocked is discard for callers already holding the session lock.
func (sess *session) discardLocked() {
	if sess.closed {
		return
	}
	sess.closed = true
	if err := sess.file.Close(); err != nil {
		log.Printf("[upload] failed to close staged upload %s: %v", sess.tempPath, err)
	}
	if err := os.Remove(sess.tempPath); err != nil && !os.IsNotExist(err) {
		log.Printf("[upload] failed to remove staged upload %s: %v", sess.tempPath, err)
	}
}

// cleanRootDir applies the traversal guard the multipart upload gets from
// storageutil.SafeJoin, only earlier: at session creation, before any byte is
// staged, instead of at the write that would have escaped. The base is a
// sentinel because the real files directory is not known until the commit picks
// a destination — the check being done is "can this path climb out", which is
// independent of what it climbs out of.
func cleanRootDir(rootDir string) (string, error) {
	const sentinelRoot = "/upload-root"

	trimmed := strings.Trim(strings.TrimSpace(rootDir), "/")
	if trimmed == "" {
		return "", nil
	}
	if _, err := storageutil.SafeJoin(sentinelRoot, trimmed); err != nil {
		return "", fmt.Errorf("%w: rootDir %q escapes the upload root", ErrInvalidRequest, rootDir)
	}
	return path.Clean(trimmed), nil
}

// isSHA256Hex reports whether s is a SHA-256 written as 64 lowercase hex
// characters, the one spelling a session accepts.
func isSHA256Hex(s string) bool {
	if len(s) != hex.EncodedLen(sha256.Size) {
		return false
	}
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// newSessionID returns an opaque, URL-safe id. It has to be unguessable: the id
// is the only thing standing between one user's in-flight upload and another
// caller appending to it, so a counter or a timestamp will not do.
func newSessionID() (string, error) {
	const idBytes = 16
	var buf [idBytes]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return "", fmt.Errorf("failed to generate upload session id: %w", err)
	}
	return hex.EncodeToString(buf[:]), nil
}

// orBackground is the context to check a name with when the caller gave none.
func orBackground(ctx context.Context) context.Context {
	if ctx == nil {
		return context.Background()
	}
	return ctx
}

// Attach stores a "thumbnail" or "preview" part for the most recent file
// written under the name it carries. A part that is neither, names no file
// written before it, belongs to a file that does not take it (a thumbnail
// only for a photo, video or 3D model, a preview only for a HEIC or video),
// or does not hold a valid picture is skipped: the file it came with has
// landed, and it only goes without a client-rendered one, the same as from
// an older client.
func (s Sidecars) Attach(part *multipart.Part, written []UploadedFile) {
	kind := part.FormName()
	if kind != "thumbnail" && kind != "preview" {
		return
	}
	name := filepath.Base(part.FileName())
	for i := len(written) - 1; i >= 0; i-- {
		if written[i].SourceName != name {
			continue
		}
		store := s.store
		if kind == "preview" {
			store = s.storePreview
		}
		if err := store(part, written[i].Path); err != nil {
			slog.Warn("upload: skipped a "+kind, "file", written[i].Path, "err", err)
		}
		return
	}
	slog.Warn("upload: skipped a "+kind+" for a file not uploaded before it", "name", name)
}

func (s Sidecars) storePreview(part *multipart.Part, relPath string) error {
	_, err := photos.StoreClientPreview(photos.StoreClientPreviewParams{
		Serial:  s.Serial,
		RelPath: relPath,
		Reader:  part,
	})
	return err
}

func (s Sidecars) store(part *multipart.Part, relPath string) error {
	if !photos.TakesClientThumbnail(relPath) {
		return photos.ErrNotMedia
	}
	var queries db.Querier
	if s.Database != nil {
		queries = s.Database.Queries
	}
	// The photo is read for its content hash. One that cannot be opened is
	// stored with its perceptual hash alone.
	var source io.ReadSeeker
	if s.FS != nil {
		if f, err := s.FS.Open(context.Background(), relPath); err == nil {
			defer func() { _ = f.Close() }()
			source = f
		}
	}
	_, err := photos.StoreClientThumbnail(photos.StoreClientThumbnailParams{
		Queries:  queries,
		Serial:   s.Serial,
		RelPath:  relPath,
		Source:   source,
		Reader:   part,
		SkipHash: storageutil.DetermineFileTypeFromPath(relPath) != storageutil.FileTypeImage,
	})
	return err
}
