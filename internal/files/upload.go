package files

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/versions"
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

	// MaxGroupNames is how many files one group may name (#4212). A Live
	// Photo with an edit and its sidecars is a handful.
	MaxGroupNames = 16

	// MaxGroupIDBytes is the longest group id a session may carry.
	MaxGroupIDBytes = 256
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

	// ErrBaseNeedsOneFile marks a multipart body with a BaseSHA256 and more
	// than the one file it describes.
	ErrBaseNeedsOneFile error = serverutil.NewHttpError(http.StatusBadRequest, "baseSha256 takes a request with a single file and no other parts")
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
	// Existing is true when a file with the same bytes already sat under the
	// name, so nothing was written and Path is that file (#4212).
	Existing bool
	// SourceName is the file name the client sent, before any rename. A
	// sidecar part names its file by it.
	SourceName string
	// SHA256 is the lowercase hex SHA-256 of the uploaded bytes for photo and
	// video files, computed as they streamed in.
	SHA256 string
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
	// MinNumber is the lowest storageutil.NumberedName the file may land
	// under: the number its group reserved (#4212). Zero is the name itself.
	MinNumber int
	// Size is how many bytes Reader holds. A taken file of another size cannot
	// hold the same bytes, so it is never hashed.
	Size int64
	// SHA256, when set, returns the hash of the bytes being written, as
	// lowercase hex. A taken name whose file hashes the same is the answer:
	// nothing is written and the result is Existing (#4212). It is called
	// only when a taken file has the same Size.
	SHA256 func() (string, error)
	// BeforeOverwrite, when set, is called with the file's path just before
	// the write replaces it, while the old content is still there to snapshot.
	BeforeOverwrite BeforeOverwriteFunc
	// BaseSHA256, when set with Overwrite, is the hash of the copy the file
	// replaces (#5576). KeepReplaced runs in place of BeforeOverwrite, and a
	// file that is gone or holds anything else is [vfs.ErrPreconditionFailed]
	// and stays as it is.
	BaseSHA256 string
	// KeepReplaced keeps the replaced copy. With a BaseSHA256 and no
	// KeepReplaced, nothing is replaced: [versions.ErrNotKept].
	KeepReplaced KeepReplacedFunc
}

// KeepReplacedFunc keeps the content of the file at path, whose SHA-256 has to
// be baseSHA256, before a backup replaces it. An error means it was not kept,
// and the file must not be replaced. The release is as BeforeOverwriteFunc's.
type KeepReplacedFunc func(path, baseSHA256 string) (release func(), err error)

// BeforeOverwriteFunc is the hook a save runs before it replaces the file at
// path, while the old content is still there to snapshot. It returns the
// release the save calls once its write has landed or failed: the hook may
// hold the file's version lock until then, so a restore cannot slip a write
// in between and replace the save without a history entry (#4716).
type BeforeOverwriteFunc func(path string) (release func())

// WriteFileResult reports where the file ended up, API-relative.
type WriteFileResult struct {
	Path string
	// Created is false when the write replaced a file that was already there.
	Created bool
	// Existing is true when the file was already there with the same bytes,
	// so nothing was written and Path is that file.
	Existing bool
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
	// BaseSHA256, when set with Overwrite, is the SHA-256 in hex of the copy
	// the body's one file replaces. A file that no longer holds it, or is
	// gone, is [vfs.ErrPreconditionFailed] and stays as it is (#5388). A body
	// with any part after that file is [ErrBaseNeedsOneFile].
	BaseSHA256 string
	// KeepBoth lands a part whose name is taken under a free numbered name.
	KeepBoth bool
	// GroupNames are the names of files that belong together, a Live Photo's
	// still and video or a RAW+JPEG pair (#4212). With KeepBoth, every part
	// named here lands under one number: the lowest free for all of them.
	GroupNames []string
	// Sidecar, when set, is handed every part that is not a file.
	Sidecar SidecarFunc
	// BeforeOverwrite, when set, is called with a file's path just before a
	// part replaces it, while the old content is still there to snapshot.
	BeforeOverwrite BeforeOverwriteFunc
	// CheckWrite, when set, validates each destination relPath before creating
	// directories or writing file bytes (#4121).
	CheckWrite func(relPath string) error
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

// SessionStore holds the in-flight resumable uploads. When backed by Database,
// session metadata and group reservations live in PostgreSQL and partial files
// for the internal drive stage under <filesDir>/.quark-uploads/, so chunks can
// alternate across instances and survive a single instance restart (#2967).
// When Database is nil, sessions stay in memory for unit tests.
type SessionStore struct {
	// db, when non-nil, stores sessions and group reservations in PostgreSQL.
	db *db.DatabaseSqlc
	// registry resolves the staging directory on calls without a Destination
	// (DeleteSession, Sweep).
	registry vfs.Registry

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

	// groupsMu guards groups: the numbers groups of files reserved, by
	// account, device, directory and group id (#4212).
	groupsMu sync.Mutex
	groups   map[string]*groupReservation

	// stagingDir is the internal drive's. A USB drive's sessions stage on the
	// drive itself, beside its files (#3970).
	stagingDir         string
	stagingDirExplicit bool
	ttl                time.Duration
	now                func() time.Time

	// inFlightUploads counts direct multipart uploads running outside a
	// resumable session, so automatic updates defer while any upload is active (#3113).
	inFlightUploads atomic.Int64
}

// NewSessionStoreParams configures a store. All fields have production defaults
// so tests can pin a temp dir and a short TTL without the rest of the codebase
// caring.
type NewSessionStoreParams struct {
	// Database, when set, persists upload sessions and group reservations in
	// PostgreSQL so multiple instances share them (#2967). Nil keeps sessions
	// in memory.
	Database *db.DatabaseSqlc
	// Registry, when set alongside Database, resolves device staging paths
	// during DeleteSession and Sweep.
	Registry vfs.Registry
	// StagingDir is where partial uploads to the internal drive are staged.
	// Empty means <filesDir>/.quark-uploads when Database is set, or the data
	// dir's tmp area in memory-only mode. An upload to a USB drive stages on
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
	stagingDirExplicit := params.StagingDir != ""
	stagingDir := params.StagingDir
	if stagingDir == "" {
		if params.Database != nil && params.Database.Db != nil {
			stagingDir = filepath.Join(storageutil.ConstructFilesDir(storageutil.GetDataDir()), storageutil.UploadStagingDirName)
		} else {
			stagingDir = filepath.Join(storageutil.InstanceTmpDir(storageutil.GetDataDir()), stagingDirName)
		}
	}
	ttl := params.TTL
	if ttl <= 0 {
		ttl = DefaultSessionTTL
	}
	now := params.Now
	if now == nil {
		now = time.Now
	}
	var database *db.DatabaseSqlc
	if params.Database != nil && params.Database.Db != nil {
		database = params.Database
	}
	return &SessionStore{
		db:                 database,
		registry:           params.Registry,
		sessions:           make(map[string]*session),
		finished:           make(map[int64][]SessionSummary),
		groups:             make(map[string]*groupReservation),
		prepared:           make(map[string]bool),
		stagingDir:         stagingDir,
		stagingDirExplicit: stagingDirExplicit,
		ttl:                ttl,
		now:                now,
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
	// BaseSHA256, when set, is the hash of the copy the upload replaces, as 64
	// hex characters, and needs Overwrite (#5576). A file that is gone or
	// holds anything else is [vfs.ErrPreconditionFailed], at creation as well
	// as at commit, and the commit keeps the replaced copy as a version or
	// replaces nothing. Where that copy cannot be a version, on a drive named
	// by Serial or over [versions.MaxStoreBytes], the session is KeepBoth
	// instead, and nothing is compared.
	BaseSHA256 string
	// UserID is who opened the session. Every later call on it has to come
	// from the same user; anyone else is told it does not exist (#1903).
	UserID int64
	// Group is a client-made id shared by the sessions of files that belong
	// together: a Live Photo's still and video, a RAW+JPEG pair, sidecars
	// (#4212). With KeepBoth, the first session in a group reserves the
	// lowest number free for every name in GroupNames, and every session in
	// it lands under that number. The reservation lasts as long as a session
	// would.
	Group string
	// GroupNames is every file name in Group, this one included.
	GroupNames []string
}

// CreateSessionResult is what the client needs to start sending. When
// Existing, the file is already there and no session was opened.
type CreateSessionResult struct {
	SessionID string
	Offset    int64
	ExpiresAt time.Time
	// Existing is true when a file with the upload's SHA-256 already sits
	// under its name, at Path (#4212). There is nothing to send.
	Existing bool
	Path     string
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
	BeforeOverwrite BeforeOverwriteFunc
	// KeepReplaced runs instead for a session opened with a BaseSHA256.
	KeepReplaced KeepReplacedFunc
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
	// Existing is true when a file with the same bytes was already there, at
	// Path, so nothing was written (#4212).
	Existing bool
	// SHA256 is the verified hash of the finished file, set only when the
	// session was opened with one.
	SHA256 string
	// ContentSHA256 is the SHA-256 of the finished file when known from the
	// session or computed for media files at commit, for indexing known hashes.
	ContentSHA256 string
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
//
// A part whose name is taken by a file with the same bytes is reported as
// that file, Existing, and leaves nothing new behind (#4212). Its hash is
// only known once it is written, so it is written under a free name first and
// removed again.
func WriteMultipartVFS(params WriteMultipartParams) (WriteMultipartResult, error) {
	var result WriteMultipartResult
	// The destination directory is created with the first file, so a body
	// that saves nothing does not leave an empty folder behind.
	var dirReady bool
	// The number every part named in GroupNames lands under, chosen with the
	// first of them.
	group := newNameGroup(params.GroupNames)
	groupNumber := -1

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
		// The client-supplied name never carries structure; rootDir does (#1603).
		sourceName := filepath.Base(fileName)
		name := storageutil.SafeFileName(sourceName)
		if params.CheckWrite != nil {
			if err := params.CheckWrite(path.Join(params.RootDir, name)); err != nil {
				part.Close()
				return result, err
			}
		}
		// A missing directory cannot hold the copy BaseSHA256 names.
		if !dirReady && params.RootDir != "" && params.BaseSHA256 == "" {
			if err := params.FS.MkdirAll(params.Ctx, params.RootDir); err != nil {
				part.Close()
				return result, err
			}
			dirReady = true
		}
		minNumber := 0
		if params.KeepBoth && group.has(name) {
			if groupNumber < 0 {
				groupNumber = group.number(takenNames(params.Ctx, params.FS, params.RootDir), nil)
			}
			minNumber = groupNumber
		}
		landed, err := writeMultipartPart(params, part, name, minNumber)
		part.Close()
		if errors.Is(err, io.ErrUnexpectedEOF) {
			// The body ended inside the part: the client's connection, not
			// the disk. The atomic write left nothing under the name.
			return result, fmt.Errorf("%w: %w", ErrInvalidBody, err)
		}
		if err != nil {
			return result, err
		}
		landed.SourceName = sourceName
		result.Written = append(result.Written, landed)
		if params.BaseSHA256 != "" {
			return result, nil
		}
	}
}

// writeMultipartPart lands one part under the collision rules, hashing it on
// the way in, and answers with the file already there when a taken name it
// passed over holds the same bytes.
func writeMultipartPart(params WriteMultipartParams, part io.Reader, name string, minNumber int) (UploadedFile, error) {
	opts := writeOptions(params.Overwrite)
	if params.BaseSHA256 != "" {
		opts.IfMatch = params.BaseSHA256
		part = &onlyPartReader{part: part, body: params.Reader}
	}
	digest := sha256.New()
	counted := &countingReader{r: io.TeeReader(part, digest)}
	var created bool
	placed, err := placeUnderFreeName(placeParams{
		Ctx: params.Ctx, FS: params.FS, Dir: params.RootDir, Name: name,
		Overwrite: params.Overwrite, KeepBoth: params.KeepBoth, MinNumber: minNumber,
		Place: func(p string) error {
			created = !params.Overwrite || !vfsExists(params.Ctx, params.FS, p)
			if !created && params.BeforeOverwrite != nil {
				defer params.BeforeOverwrite(p)()
			}
			return params.FS.Write(params.Ctx, p, counted, opts)
		},
	})
	if err != nil {
		return UploadedFile{Path: placed.Path}, err
	}
	sum := hex.EncodeToString(digest.Sum(nil))
	for _, other := range placed.PassedOver {
		if other.Size != counted.n {
			continue
		}
		if got, _ := vfsSHA256(params.Ctx, params.FS, other.Path); got != sum {
			continue
		}
		if err := params.FS.Delete(params.Ctx, placed.Path, vfs.DeleteOptions{}); err != nil {
			// The copy stays; a second copy is better than a failed upload.
			log.Printf("[upload] failed to remove duplicate %s of %s: %v", placed.Path, other.Path, err)
			break
		}
		var mediaSHA256 string
		if isMediaPath(other.Path) {
			mediaSHA256 = sum
		}
		return UploadedFile{Path: other.Path, Existing: true, SHA256: mediaSHA256}, nil
	}
	var mediaSHA256 string
	if isMediaPath(placed.Path) {
		mediaSHA256 = sum
	}
	return UploadedFile{Path: placed.Path, Created: created, SHA256: mediaSHA256}, nil
}

// WriteFile streams one file into the destination and publishes the upload
// event the file index and the clients listen for. A file found already there
// (Existing) changed nothing, so nothing is published for it.
func (d Destination) WriteFile(params WriteFileParams) (WriteFileResult, error) {
	// The client-supplied name never carries structure; rootDir does (#1603).
	fileName := storageutil.SafeFileName(filepath.Base(params.FileName))

	fsys, err := vfs.FilesFS(d.Registry, params.Serial)
	if err != nil {
		return WriteFileResult{}, ErrNoDestination
	}
	written, err := writeToVFS(fsys, params, fileName)
	if err != nil {
		return WriteFileResult{}, err
	}

	if d.EventBus != nil && !written.Existing {
		d.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         params.RootDir,
			DeviceSerial: params.Serial,
		})
	}
	return WriteFileResult{Path: written.Path, Created: written.Created, Existing: written.Existing}, nil
}

// writeToVFS lands one file in fsys: moved in when it is already a host file
// and the namespace can take it by rename (#1828), streamed otherwise.
func writeToVFS(fsys vfs.VFS, params WriteFileParams, fileName string) (UploadedFile, error) {
	// A missing directory cannot hold the copy BaseSHA256 names.
	if params.RootDir != "" && params.BaseSHA256 == "" {
		if err := fsys.MkdirAll(params.Ctx, params.RootDir); err != nil {
			return UploadedFile{}, err
		}
	}
	opts := writeOptions(params.Overwrite)
	opts.IfMatch = params.BaseSHA256
	var created bool
	var identical func(vfs.FileInfo) (bool, error)
	if params.SHA256 != nil {
		identical = func(other vfs.FileInfo) (bool, error) {
			if other.Size != params.Size {
				return false, nil
			}
			want, err := params.SHA256()
			if err != nil {
				return false, err
			}
			got, err := vfsSHA256(params.Ctx, fsys, other.Path)
			return got == want, err
		}
	}
	placed, err := placeUnderFreeName(placeParams{
		Ctx: params.Ctx, FS: fsys, Dir: params.RootDir, Name: fileName,
		Overwrite: params.Overwrite, KeepBoth: params.KeepBoth, MinNumber: params.MinNumber,
		Identical: identical,
		Place: func(p string) error {
			if params.BaseSHA256 != "" {
				if params.KeepReplaced == nil {
					return versions.ErrNotKept
				}
				release, err := params.KeepReplaced(p, params.BaseSHA256)
				if err != nil {
					return err
				}
				defer release()
			} else {
				created = !params.Overwrite || !vfsExists(params.Ctx, fsys, p)
				if !created && params.BeforeOverwrite != nil {
					defer params.BeforeOverwrite(p)()
				}
			}
			if mover, ok := fsys.(vfs.FileMover); ok && params.SourcePath != "" {
				return mover.MoveFileIn(params.Ctx, params.SourcePath, p, opts)
			}
			return fsys.Write(params.Ctx, p, params.Reader, opts)
		},
	})
	if placed.Existing {
		return UploadedFile{Path: placed.Path, Existing: true}, err
	}
	return UploadedFile{Path: placed.Path, Created: created}, err
}

// vfsExists reports whether something occupies a path. Only a definite "not
// found" counts as absent: an upload that cannot tell is treated as replacing
// a file, which grants nothing, rather than creating one, which would.
func vfsExists(ctx context.Context, fsys vfs.VFS, p string) bool {
	_, err := fsys.Stat(ctx, p)
	return !errors.Is(err, vfs.ErrNotFound) && !errors.Is(err, fs.ErrNotExist)
}

// vfsSHA256 hashes the file at p, streaming it.
func vfsSHA256(ctx context.Context, fsys vfs.VFS, p string) (string, error) {
	f, err := fsys.Open(ctx, p)
	if err != nil {
		return "", err
	}
	defer f.Close()
	digest := sha256.New()
	if _, err := io.Copy(digest, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
}

// writeOptions is the precondition a write carries: without overwrite, a
// taken name is vfs.ErrConflict rather than a replaced file.
func writeOptions(overwrite bool) vfs.WriteOptions {
	if overwrite {
		return vfs.WriteOptions{}
	}
	return vfs.WriteOptions{IfNoneMatch: "*"}
}

// placeParams is one file looking for its name in a directory.
type placeParams struct {
	Ctx context.Context
	FS  vfs.VFS
	Dir string
	// Name is the file's name, already made safe.
	Name      string
	Overwrite bool
	KeepBoth  bool
	// MinNumber is the lowest NumberedName the file may be written under:
	// the number its group reserved. A taken name below it is still checked
	// for the same bytes.
	MinNumber int
	// Identical, when set, reports whether a taken file holds the bytes being
	// uploaded. Nil when they are not known before the write.
	Identical func(other vfs.FileInfo) (bool, error)
	// Place writes the file at p, refusing a taken p with vfs.ErrConflict
	// unless Overwrite.
	Place func(p string) error
}

// placement is where placeUnderFreeName put a file.
type placement struct {
	// Path is where the file is: where Place wrote it, or the taken file
	// Identical matched.
	Path string
	// Existing is true when Path is a file that was already there.
	Existing bool
	// PassedOver lists the taken files keepBoth moved past, with their
	// files-relative paths, for a caller that compares bytes afterwards.
	PassedOver []vfs.FileInfo
}

// placeUnderFreeName finds a file's name under the collision rules (#4212)
// and calls Place there. Names are compared by storageutil.FoldName against a
// listing of the directory, so a name taken in another case or Unicode form
// counts as taken on every drive. A taken name holding the same bytes is the
// answer itself. Otherwise Overwrite replaces the taken file, under its own
// spelling, KeepBoth moves on to the next storageutil.NumberedName, and
// neither is vfs.ErrConflict.
//
// Place refusing a name the listing showed free means another upload took it
// a moment ago; the name is looked at again as taken. Every VFS reports a
// taken name before it reads anything, so retrying with the same reader is
// safe.
func placeUnderFreeName(params placeParams) (placement, error) {
	taken := takenNames(params.Ctx, params.FS, params.Dir)
	var passed []vfs.FileInfo
	for n := 0; ; n++ {
		name := storageutil.NumberedName(params.Name, n)
		p := path.Join(params.Dir, name)
		if other, ok := taken[storageutil.FoldName(name)]; ok {
			if !params.Overwrite && params.Identical != nil {
				same, err := params.Identical(other)
				if err != nil {
					return placement{Path: other.Path}, err
				}
				if same {
					return placement{Path: other.Path, Existing: true}, nil
				}
			}
			switch {
			case params.Overwrite && n == 0:
				p = other.Path
			case params.KeepBoth:
				passed = append(passed, other)
				continue
			default:
				return placement{Path: other.Path}, fmt.Errorf("%w: %s", vfs.ErrConflict, other.Path)
			}
		} else if n < params.MinNumber {
			continue
		}
		err := params.Place(p)
		if errors.Is(err, vfs.ErrConflict) && !params.Overwrite {
			if info, statErr := params.FS.Stat(params.Ctx, p); statErr == nil {
				info.Name, info.Path = path.Base(p), p
				taken[storageutil.FoldName(name)] = info
				n--
				continue
			}
		}
		return placement{Path: p, PassedOver: passed}, err
	}
}

// takenNames lists dir by folded name, each entry with its files-relative
// path. A directory that is not there yet, or that cannot be listed, takes
// nothing: the write's own precondition still refuses an exact match.
func takenNames(ctx context.Context, fsys vfs.VFS, dir string) map[string]vfs.FileInfo {
	entries, err := fsys.List(ctx, dir, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return map[string]vfs.FileInfo{}
	}
	taken := make(map[string]vfs.FileInfo, len(entries))
	for _, entry := range entries {
		entry.Path = path.Join(dir, entry.Name)
		taken[storageutil.FoldName(entry.Name)] = entry
	}
	return taken
}

// onlyPartReader reads a part that has to be its body's last. It looks for
// another at the part's end, before the write reading it has put the file in
// place, so a body with one lands nothing.
type onlyPartReader struct {
	part io.Reader
	body *multipart.Reader
}

func (r *onlyPartReader) Read(p []byte) (int, error) {
	n, err := r.part.Read(p)
	if !errors.Is(err, io.EOF) {
		return n, err
	}
	_, next := r.body.NextPart()
	switch {
	case next == nil:
		return n, ErrBaseNeedsOneFile
	case !errors.Is(next, io.EOF):
		return n, fmt.Errorf("%w: %w", ErrInvalidBody, next)
	}
	return n, io.EOF
}

// countingReader counts the bytes read through it.
type countingReader struct {
	r io.Reader
	n int64
}

func (c *countingReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n += int64(n)
	return n, err
}

// nameGroup is the files that belong together, a Live Photo's still and
// video or a RAW+JPEG pair, by folded name (#4212). They land under one
// number.
type nameGroup map[string]string

// newNameGroup makes a group of names, each made safe. Fewer than two names
// are no group.
func newNameGroup(names []string) nameGroup {
	group := nameGroup{}
	for _, name := range names {
		safe := storageutil.SafeFileName(filepath.Base(name))
		group[storageutil.FoldName(safe)] = safe
	}
	if len(group) < 2 {
		return nameGroup{}
	}
	return group
}

// has reports whether name, made safe, is one of the group's.
func (g nameGroup) has(name string) bool {
	_, ok := g[storageutil.FoldName(name)]
	return ok
}

// number is the lowest n at which every name in the group is free, in taken
// and in reserved (folded names another group holds).
func (g nameGroup) number(taken map[string]vfs.FileInfo, reserved map[string]bool) int {
	for n := 0; ; n++ {
		free := true
		for _, name := range g {
			folded := storageutil.FoldName(storageutil.NumberedName(name, n))
			if _, ok := taken[folded]; ok || reserved[folded] {
				free = false
				break
			}
		}
		if free {
			return n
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
	// minNumber is the number the session's group reserved, which the file
	// lands under (#4212). Zero is its own name.
	minNumber int
	// sha256 is the hash the finished file has to match, or empty.
	sha256 string
	// baseSHA256 is the hash of the copy the file replaces, or empty.
	baseSHA256 string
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
	params.BaseSHA256 = strings.ToLower(params.BaseSHA256)
	if params.BaseSHA256 != "" && (!params.Overwrite || !isSHA256Hex(params.BaseSHA256)) {
		return CreateSessionResult{}, fmt.Errorf("%w: %w", ErrInvalidRequest, errBadBaseSHA256)
	}
	if len(params.Group) > MaxGroupIDBytes || len(params.GroupNames) > MaxGroupNames {
		return CreateSessionResult{}, fmt.Errorf(
			"%w: a group is an id of at most %d bytes and at most %d names",
			ErrInvalidRequest, MaxGroupIDBytes, MaxGroupNames)
	}
	if !params.Destination.Writable(params.Serial) {
		return CreateSessionResult{}, ErrNoDestination
	}
	// A taken name is answered now, before the client sends a byte, rather
	// than after it has sent gigabytes: the same bytes are already there, or
	// the name is refused. The commit checks again.
	if params.BaseSHA256 != "" {
		existing, err := checkBase(orBackground(params.Ctx), &params, rootDir, storageutil.SafeFileName(fileName))
		if err != nil || existing != "" {
			return CreateSessionResult{Existing: existing != "", Path: existing}, err
		}
	}
	named, err := s.nameSession(orBackground(params.Ctx), params, rootDir, storageutil.SafeFileName(fileName))
	if err != nil || named.existing != "" {
		return CreateSessionResult{Existing: named.existing != "", Path: named.existing}, err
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
	now := s.now().UTC()
	expiresAt := now.Add(s.ttl)
	if s.db != nil {
		stagedName := filepath.Base(file.Name())
		tempPath := file.Name()
		if err := file.Close(); err != nil {
			_ = os.Remove(tempPath)
			return CreateSessionResult{}, fmt.Errorf("failed to stage upload: %w", err)
		}
		if err := s.admitDB(orBackground(params.Ctx), params.Destination, db.InsertUploadSessionParams{
			ID:              id,
			UserID:          params.UserID,
			Serial:          params.Serial,
			RootDir:         rootDir,
			FileName:        fileName,
			StagedName:      stagedName,
			TotalSize:       params.TotalSize,
			CommittedOffset: createdOffset,
			// A release without base_sha256 has to refuse the taken name
			// rather than replace the file and lose its old content.
			Overwrite:      params.Overwrite && params.BaseSHA256 == "",
			KeepBoth:       params.KeepBoth,
			MinNumber:      int64(named.minNumber),
			Sha256:         params.SHA256,
			BaseSha256:     params.BaseSHA256,
			CreatedAt:      now,
			UpdatedAt:      now,
			ExpiresAt:      expiresAt,
			LastProgressAt: now,
		}); err != nil {
			_ = os.Remove(tempPath)
			return CreateSessionResult{}, err
		}
		return CreateSessionResult{
			SessionID: id,
			Offset:    createdOffset,
			ExpiresAt: expiresAt,
		}, nil
	}

	sess := &session{
		id:         id,
		rootDir:    rootDir,
		fileName:   fileName,
		totalSize:  params.TotalSize,
		serial:     params.Serial,
		overwrite:  params.Overwrite,
		keepBoth:   params.KeepBoth,
		minNumber:  named.minNumber,
		sha256:     params.SHA256,
		baseSHA256: params.BaseSHA256,
		userID:     params.UserID,
		tempPath:   file.Name(),
		createdAt:  now,
		expiresAt:  expiresAt,
		file:       file,
		offset:     createdOffset,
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
	if s.db != nil {
		return s.writeChunkDB(params)
	}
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
	if s.db != nil {
		return s.describeSessionDB(params)
	}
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
	if s.db != nil {
		return s.deleteSessionDB(params)
	}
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
	if s.db != nil {
		return s.sweepDB(now)
	}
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
	s.dropExpiredGroups(now)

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
	if s.db != nil {
		// Shared sessions live in PostgreSQL and stage on the shared mount so
		// stopping one instance does not abort another instance's in-flight
		// uploads or uploads resuming after a restart (#2967).
		return nil
	}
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
	if s.db != nil {
		return s.listSessionsDB(params)
	}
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

// ActiveCount returns the total number of uploads currently in flight across
// resumable upload sessions and direct multipart uploads (#3113).
func (s *SessionStore) ActiveCount() int {
	if s == nil {
		return 0
	}
	var sessions int
	if s.db != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if counts, err := s.db.Queries.CountActiveUploadSessions(ctx, 0); err == nil {
			sessions = int(counts.Total)
		}
	} else {
		s.mu.Lock()
		sessions = len(s.sessions)
		s.mu.Unlock()
	}
	return sessions + int(s.inFlightUploads.Load())
}

// BeginDirectUpload marks one direct multipart upload as in flight and returns
// an idempotent callback to call when it finishes (#3113).
func (s *SessionStore) BeginDirectUpload() func() {
	if s == nil {
		return func() {}
	}
	s.inFlightUploads.Add(1)
	var once sync.Once
	return func() {
		once.Do(func() {
			s.inFlightUploads.Add(-1)
		})
	}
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
	return s.stagingDirForRegistry(ctx, dest.Registry, serial, true)
}

func (s *SessionStore) stagingDirForRegistry(ctx context.Context, registry vfs.Registry, serial string, create bool) (string, error) {
	dir := s.stagingDir
	var err error
	var fsys vfs.VFS
	var fsErr error
	if registry != nil {
		fsys, fsErr = vfs.FilesFS(registry, serial)
	}
	switch {
	case fsErr == nil && serial != "" && fsys != nil:
		if mover, ok := fsys.(vfs.FileMover); ok {
			dir, err = mover.StagingDir(ctx, stagingDirName)
		} else if create {
			err = os.MkdirAll(dir, 0o755)
		}
	case s.db != nil && !s.stagingDirExplicit && fsErr == nil && fsys != nil:
		if hp, ok := fsys.(vfs.HostPather); ok {
			if filesDir, hpErr := hp.HostPath(ctx, ""); hpErr == nil && filesDir != "" {
				dir = filepath.Join(filesDir, storageutil.UploadStagingDirName)
			}
		}
		if create {
			err = os.MkdirAll(dir, 0o755)
		}
	default:
		if create {
			err = os.MkdirAll(dir, 0o755)
		}
	}
	if errors.Is(err, vfs.ErrNotFound) {
		return "", fmt.Errorf("%w: device %q: %w", ErrNoDestination, serial, err)
	}
	if err != nil {
		return "", fmt.Errorf("failed to create upload staging directory: %w", err)
	}
	if create && s.db == nil {
		s.clearStranded(dir)
	}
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
	// A taken name is compared with the staged bytes, hashed at most once.
	var stagedSum string
	written, err := params.Destination.WriteFile(WriteFileParams{
		Ctx:        params.Ctx,
		Reader:     sess.file,
		SourcePath: sess.tempPath,
		RootDir:    sess.rootDir,
		FileName:   sess.fileName,
		Serial:     sess.serial,
		Overwrite:  sess.overwrite,
		KeepBoth:   sess.keepBoth,
		MinNumber:  sess.minNumber,
		Size:       sess.totalSize,
		SHA256: func() (string, error) {
			if stagedSum == "" && sess.sha256 != "" {
				stagedSum = sess.sha256
			}
			if stagedSum != "" {
				return stagedSum, nil
			}
			sum, err := sess.stagedSHA256()
			if err != nil {
				return "", err
			}
			if _, err := sess.file.Seek(0, io.SeekStart); err != nil {
				return "", fmt.Errorf("failed to rewind staged upload: %w", err)
			}
			stagedSum = sum
			return sum, nil
		},
		BeforeOverwrite: beforeOverwrite,
		BaseSHA256:      sess.baseSHA256,
		KeepReplaced:    params.KeepReplaced,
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
	contentSHA256 := sess.sha256
	if contentSHA256 == "" {
		contentSHA256 = stagedSum
	}
	if contentSHA256 == "" && isMediaPath(written.Path) {
		if sum, hashErr := sess.stagedSHA256(); hashErr == nil {
			contentSHA256 = sum
		}
	}
	s.endLocked(sess, SessionCompleted, "")

	return WriteChunkResult{
		SessionID:     sess.id,
		Offset:        sess.offset,
		Complete:      true,
		Path:          written.Path,
		Serial:        sess.serial,
		Created:       written.Created,
		Existing:      written.Existing,
		SHA256:        sess.sha256,
		ContentSHA256: contentSHA256,
	}, nil
}

func isMediaPath(relPath string) bool {
	ft := storageutil.DetermineFileTypeFromPath(relPath)
	return ft == storageutil.FileTypeImage || ft == storageutil.FileTypeVideo
}

// sessionName is what nameSession decided about a new session's name.
type sessionName struct {
	// existing is the path of a file that already holds the upload's bytes.
	// The session is not opened.
	existing string
	// minNumber is the number the file's group reserved.
	minNumber int
}

// groupReservation is the number a group of files reserved in a directory
// (#4212): every member lands under storageutil.NumberedName(member, number).
// It lasts as long as a session opened for the group would.
type groupReservation struct {
	// dir is the serial and rootDir the group lands in.
	dir       string
	number    int
	members   nameGroup
	expiresAt time.Time
}

// nameSession checks a new session's name against what its directory holds,
// and reserves its group's number. Overwrite asks for neither. With the
// upload's SHA-256, a taken name holding the same bytes is the answer, and
// the session is not needed (#4212). Without KeepBoth any other taken name
// is vfs.ErrConflict. Names compare by storageutil.FoldName.
func (s *SessionStore) nameSession(ctx context.Context, params CreateSessionParams, rootDir, fileName string) (sessionName, error) {
	if params.Overwrite {
		return sessionName{}, nil
	}
	fsys, err := vfs.FilesFS(params.Destination.Registry, params.Serial)
	if err != nil {
		return sessionName{}, ErrNoDestination
	}
	taken := takenNames(ctx, fsys, rootDir)
	var group nameGroup
	if params.KeepBoth && params.Group != "" {
		group = newNameGroup(append(slices.Clone(params.GroupNames), fileName))
	}
	dir := params.Serial + "\x00" + rootDir
	key := fmt.Sprintf("%d\x00%s\x00%s", params.UserID, dir, params.Group)
	minNumber := -1
	if len(group) > 0 {
		minNumber = s.reservedNumber(ctx, params.UserID, params.Serial, rootDir, params.Group, key)
	}

	if params.SHA256 != "" {
		for n := 0; params.KeepBoth || n == 0; n++ {
			other, ok := taken[storageutil.FoldName(storageutil.NumberedName(fileName, n))]
			if !ok {
				if n < minNumber {
					continue
				}
				break
			}
			if other.Size != params.TotalSize {
				continue
			}
			if sum, err := vfsSHA256(ctx, fsys, other.Path); err != nil || sum != params.SHA256 {
				continue
			}
			if len(group) > 0 {
				s.reserve(ctx, params.UserID, params.Serial, rootDir, params.Group, key, dir, group, taken, n)
			}
			return sessionName{existing: other.Path}, nil
		}
	}
	if _, ok := taken[storageutil.FoldName(fileName)]; ok && !params.KeepBoth {
		return sessionName{}, fmt.Errorf("%w: %s", vfs.ErrConflict, path.Join(rootDir, fileName))
	}
	if len(group) == 0 {
		return sessionName{}, nil
	}
	return sessionName{minNumber: s.reserve(ctx, params.UserID, params.Serial, rootDir, params.Group, key, dir, group, taken, -1)}, nil
}

// checkBase looks at the file a session with a BaseSHA256 asks to replace,
// before a byte is sent. It answers the file's path when it already holds the
// upload's own bytes, a replacement whose answer was lost, and turns the
// session into a KeepBoth one when the file cannot be kept as a version.
func checkBase(ctx context.Context, params *CreateSessionParams, rootDir, fileName string) (existing string, err error) {
	fsys, err := vfs.FilesFS(params.Destination.Registry, params.Serial)
	if err != nil {
		return "", ErrNoDestination
	}
	if params.Serial == "" {
		current, ok := takenNames(ctx, fsys, rootDir)[storageutil.FoldName(fileName)]
		if !ok || current.IsDir {
			return "", vfs.ErrPreconditionFailed
		}
		if current.Size <= versions.MaxStoreBytes {
			sum, err := vfsSHA256(ctx, fsys, current.Path)
			switch {
			case err != nil:
				return "", err
			case sum == params.SHA256:
				return current.Path, nil
			case sum != params.BaseSHA256:
				return "", vfs.ErrPreconditionFailed
			}
			return "", nil
		}
	}
	params.Overwrite, params.KeepBoth, params.BaseSHA256 = false, true, ""
	return "", nil
}

// reservedNumber is the number the group under key holds, or -1.
func (s *SessionStore) reservedNumber(ctx context.Context, userID int64, serial, rootDir, groupID, key string) int {
	if s.db != nil {
		res, err := s.db.Queries.GetUploadGroupReservation(ctx, db.GetUploadGroupReservationParams{
			UserID:  userID,
			Serial:  serial,
			RootDir: rootDir,
			GroupID: groupID,
			Now:     s.now().UTC(),
		})
		if err == nil {
			return int(res.ReservedNumber)
		}
		return -1
	}
	s.groupsMu.Lock()
	defer s.groupsMu.Unlock()
	if res, ok := s.groups[key]; ok && !s.now().After(res.expiresAt) {
		return res.number
	}
	return -1
}

// reserve returns the number the group under key holds, reserving one if it
// holds none: number when it is not negative, else the lowest free for every
// member in taken and in what other groups in the directory reserved. Every
// call keeps the reservation for another session TTL.
func (s *SessionStore) reserve(ctx context.Context, userID int64, serial, rootDir, groupID, key, dir string, group nameGroup, taken map[string]vfs.FileInfo, number int) int {
	if s.db != nil {
		return s.reserveDB(ctx, userID, serial, rootDir, groupID, dir, group, taken, number)
	}
	s.groupsMu.Lock()
	defer s.groupsMu.Unlock()
	now := s.now()
	res, ok := s.groups[key]
	if !ok || now.After(res.expiresAt) {
		if number < 0 {
			reserved := map[string]bool{}
			for otherKey, other := range s.groups {
				if otherKey == key || other.dir != dir || now.After(other.expiresAt) {
					continue
				}
				for _, member := range other.members {
					reserved[storageutil.FoldName(storageutil.NumberedName(member, other.number))] = true
				}
			}
			number = group.number(taken, reserved)
		}
		res = &groupReservation{dir: dir, number: number, members: group}
		s.groups[key] = res
	}
	res.expiresAt = now.Add(s.ttl)
	return res.number
}

// dropExpiredGroups forgets the group reservations no session can use any
// more.
func (s *SessionStore) dropExpiredGroups(now time.Time) {
	s.groupsMu.Lock()
	defer s.groupsMu.Unlock()
	for key, res := range s.groups {
		if now.After(res.expiresAt) {
			delete(s.groups, key)
		}
	}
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
// file is no longer the copy the session named as its base, the
// destination escapes its root, or the namespace can never hold the file.
// Everything else is treated as transient.
func commitCannotSucceed(err error) bool {
	return errors.Is(err, vfs.ErrConflict) ||
		errors.Is(err, vfs.ErrPreconditionFailed) ||
		errors.Is(err, vfs.ErrPermissionDenied) ||
		errors.Is(err, vfs.ErrTooLarge)
}

// append writes one chunk at the committed offset. Called with the session's
// lock held.
func (sess *session) append(chunk ContentRange, body io.Reader) error {
	got, err := appendChunkToFile(sess.file, sess.offset, chunk, body, sess.id)
	if err != nil {
		return err
	}
	sess.offset += got
	return nil
}

// appendChunkToFile appends chunk from body at offset in f, cutting f back to
// offset if the body is shorter or longer than declared.
func appendChunkToFile(f *os.File, offset int64, chunk ContentRange, body io.Reader, sessionID string) (int64, error) {
	if _, err := f.Seek(offset, io.SeekStart); err != nil {
		return 0, fmt.Errorf("failed to seek staged upload: %w", err)
	}

	want := chunk.Length()
	got, err := io.CopyN(f, body, want)
	if err != nil || got != want {
		// Either the client lied about the length or the connection died
		// mid-chunk. Both mean the staged file now ends somewhere the client
		// does not expect, so it is cut back to the last committed byte and the
		// chunk is refused; the client resends from an offset that is still true.
		if truncErr := f.Truncate(offset); truncErr != nil {
			log.Printf("[upload] failed to roll back session %s to offset %d: %v", sessionID, offset, truncErr)
		}
		return 0, fmt.Errorf("%w: chunk body carried %d of the declared %d bytes", ErrInvalidRange, got, want)
	}

	// A body longer than its declared range means the two sides disagree about
	// what was just committed. Silently dropping the tail would leave that
	// disagreement in the file.
	var probe [1]byte
	if extra, _ := body.Read(probe[:]); extra > 0 {
		if truncErr := f.Truncate(offset); truncErr != nil {
			log.Printf("[upload] failed to roll back session %s to offset %d: %v", sessionID, offset, truncErr)
		}
		return 0, fmt.Errorf("%w: chunk body is longer than the declared %d bytes", ErrInvalidRange, want)
	}

	return got, nil
}

// stagedSHA256 hashes the staged file from its first byte, streaming it so a
// multi-gigabyte upload costs one copy buffer. Called with the session's lock
// held, once every byte is staged.
func (sess *session) stagedSHA256() (string, error) {
	return hashStagedFile(sess.file)
}

func hashStagedFile(f *os.File) (string, error) {
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return "", fmt.Errorf("failed to rewind staged upload: %w", err)
	}
	digest := sha256.New()
	if _, err := io.Copy(digest, f); err != nil {
		return "", fmt.Errorf("failed to hash staged upload: %w", err)
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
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
		// The picture is of the file as it landed, the version it is
		// stored for (#3413).
		err := errors.New("no namespace to find the file in")
		var info vfs.FileInfo
		if s.FS != nil {
			info, err = s.FS.Stat(context.Background(), written[i].Path)
		}
		if err == nil {
			err = store(part, written[i].Path, info)
		}
		if err != nil {
			slog.Warn("upload: skipped a "+kind, "file", written[i].Path, "err", err)
		}
		return
	}
	slog.Warn("upload: skipped a "+kind+" for a file not uploaded before it", "name", name)
}

func (s Sidecars) storePreview(part *multipart.Part, relPath string, info vfs.FileInfo) error {
	_, err := photos.StoreClientPreview(photos.StoreClientPreviewParams{
		Serial:        s.Serial,
		RelPath:       relPath,
		SourceModTime: info.ModTime,
		SourceSize:    info.Size,
		Reader:        part,
	})
	return err
}

func (s Sidecars) store(part *multipart.Part, relPath string, info vfs.FileInfo) error {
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
		Queries:       queries,
		Serial:        s.Serial,
		RelPath:       relPath,
		SourceModTime: info.ModTime,
		SourceSize:    info.Size,
		Source:        source,
		Reader:        part,
		SkipHash:      storageutil.DetermineFileTypeFromPath(relPath) != storageutil.FileTypeImage,
	})
	return err
}

// --- PostgreSQL-backed SessionStore methods (#2967, S1, S2) ---

func (s *SessionStore) safeStagedPath(ctx context.Context, registry vfs.Registry, serial, stagedName string, create bool) (string, error) {
	if stagedName == "" || stagedName == "." || stagedName == ".." || filepath.Base(stagedName) != stagedName || strings.ContainsAny(stagedName, `/\`) {
		return "", fmt.Errorf("invalid staged upload filename %q", stagedName)
	}
	if registry == nil {
		registry = s.registry
	}
	dir, err := s.stagingDirForRegistry(ctx, registry, serial, create)
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, stagedName), nil
}

func (s *SessionStore) removeStagedFile(ctx context.Context, dest Destination, serial, stagedName string) {
	if stagedName == "" {
		return
	}
	stagedPath, err := s.safeStagedPath(ctx, dest.Registry, serial, stagedName, false)
	if err != nil {
		return
	}
	if err := os.Remove(stagedPath); err != nil && !os.IsNotExist(err) {
		log.Printf("[upload] failed to remove staged upload %s: %v", stagedPath, err)
	}
}

func (s *SessionStore) admitDB(ctx context.Context, dest Destination, row db.InsertUploadSessionParams) error {
	var expired []db.ExpireUploadSessionsRow
	var full bool
	err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
		if err := q.LockUploadSessionsAdmit(ctx); err != nil {
			return err
		}
		var err error
		expired, err = q.ExpireUploadSessions(ctx, row.CreatedAt)
		if err != nil {
			return err
		}
		counts, err := q.CountActiveUploadSessions(ctx, row.UserID)
		if err != nil {
			return err
		}
		if counts.Owned >= MaxSessionsPerUser || counts.Total >= MaxSessions {
			full = true
			return nil
		}
		return q.InsertUploadSession(ctx, row)
	})
	for _, exp := range expired {
		s.removeStagedFile(ctx, dest, exp.Serial, exp.StagedName)
	}
	if err != nil {
		return fmt.Errorf("failed to admit upload session: %w", err)
	}
	if full {
		return ErrTooManySessions
	}
	return nil
}

func (s *SessionStore) writeChunkDB(params WriteChunkParams) (WriteChunkResult, error) {
	ctx := orBackground(params.Ctx)
	var (
		result        WriteChunkResult
		shouldCommit  bool
		commitRow     db.GetActiveUploadSessionForUpdateRow
		expiredStaged *db.GetActiveUploadSessionForUpdateRow
		goneStaged    *db.GetActiveUploadSessionForUpdateRow
		goneErr       error
	)

	err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
		row, err := q.GetActiveUploadSessionForUpdate(ctx, db.GetActiveUploadSessionForUpdateParams{
			ID:     params.SessionID,
			UserID: params.UserID,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
		}
		if err != nil {
			return err
		}

		now := s.now().UTC()
		if now.After(row.ExpiresAt) {
			if err := s.finishSessionTx(ctx, q, row.ID, row.UserID, SessionExpired, "", now); err != nil {
				return err
			}
			r := row
			expiredStaged = &r
			return nil
		}
		if params.Range.Total != row.TotalSize {
			return fmt.Errorf(
				"%w: range declares a %d byte file but the session was opened for %d",
				ErrInvalidRange, params.Range.Total, row.TotalSize)
		}
		if row.Serial != "" && params.Destination.gone(ctx, row.Serial) {
			goneErr = fmt.Errorf("%w: device %q: %w", ErrNoDestination, row.Serial, vfs.ErrNotFound)
			if err := s.finishSessionTx(ctx, q, row.ID, row.UserID, SessionFailed, goneErr.Error(), now); err != nil {
				return err
			}
			r := row
			goneStaged = &r
			return nil
		}
		if row.State == string(SessionCommitting) {
			return &OffsetMismatchError{Start: params.Range.Start, Offset: row.CommittedOffset}
		}

		newOffset := row.CommittedOffset
		switch {
		case params.Range.End < row.CommittedOffset:
			// Already committed; skip writing and report current offset or retry commit.
		case params.Range.Start != row.CommittedOffset:
			return &OffsetMismatchError{Start: params.Range.Start, Offset: row.CommittedOffset}
		default:
			stagedPath, err := s.safeStagedPath(ctx, params.Destination.Registry, row.Serial, row.StagedName, false)
			if err != nil {
				return err
			}
			f, err := os.OpenFile(stagedPath, os.O_RDWR, 0o600)
			if err != nil {
				return fmt.Errorf("failed to open staged upload: %w", err)
			}
			got, appendErr := appendChunkToFile(f, row.CommittedOffset, params.Range, params.Body, row.ID)
			closeErr := f.Close()
			if appendErr != nil {
				return appendErr
			}
			if closeErr != nil {
				return fmt.Errorf("failed to close staged upload: %w", closeErr)
			}
			newOffset += got
		}

		now = s.now().UTC()
		if newOffset < row.TotalSize {
			lastProgress := row.LastProgressAt
			due := now.Sub(lastProgress) >= ProgressInterval
			if due {
				lastProgress = now
			}
			if newOffset != row.CommittedOffset || due {
				if err := q.UpdateUploadSessionOffset(ctx, db.UpdateUploadSessionOffsetParams{
					CommittedOffset: newOffset,
					UpdatedAt:       now,
					LastProgressAt:  lastProgress,
					ID:              row.ID,
				}); err != nil {
					return err
				}
			}
			result = WriteChunkResult{SessionID: row.ID, Offset: newOffset, ProgressDue: due}
			return nil
		}

		if newOffset != row.CommittedOffset {
			if err := q.UpdateUploadSessionOffset(ctx, db.UpdateUploadSessionOffsetParams{
				CommittedOffset: newOffset,
				UpdatedAt:       now,
				LastProgressAt:  row.LastProgressAt,
				ID:              row.ID,
			}); err != nil {
				return err
			}
		}
		if err := q.SetUploadSessionState(ctx, db.SetUploadSessionStateParams{
			State:     string(SessionCommitting),
			UpdatedAt: now,
			ID:        row.ID,
		}); err != nil {
			return err
		}
		row.CommittedOffset = newOffset
		commitRow = row
		shouldCommit = true
		return nil
	})
	if err != nil {
		return WriteChunkResult{}, err
	}
	if expiredStaged != nil {
		s.removeStagedFile(ctx, params.Destination, expiredStaged.Serial, expiredStaged.StagedName)
		return WriteChunkResult{}, fmt.Errorf("%w: %q has expired", ErrSessionNotFound, params.SessionID)
	}
	if goneStaged != nil {
		s.removeStagedFile(ctx, params.Destination, goneStaged.Serial, goneStaged.StagedName)
		return WriteChunkResult{}, goneErr
	}
	if !shouldCommit {
		return result, nil
	}
	return s.commitDB(ctx, commitRow, params)
}

func (s *SessionStore) commitDB(ctx context.Context, row db.GetActiveUploadSessionForUpdateRow, params WriteChunkParams) (WriteChunkResult, error) {
	stagedPath, err := s.safeStagedPath(ctx, params.Destination.Registry, row.Serial, row.StagedName, false)
	if err != nil {
		s.revertToUploadingDB(ctx, row.ID)
		return WriteChunkResult{}, err
	}
	f, err := os.OpenFile(stagedPath, os.O_RDWR, 0o600)
	if err != nil {
		s.revertToUploadingDB(ctx, row.ID)
		return WriteChunkResult{}, fmt.Errorf("failed to open staged upload for commit: %w", err)
	}
	defer func() {
		if f != nil {
			_ = f.Close()
		}
	}()

	if err := f.Sync(); err != nil {
		s.revertToUploadingDB(ctx, row.ID)
		return WriteChunkResult{}, fmt.Errorf("failed to flush staged upload: %w", err)
	}
	if row.Sha256 != "" {
		sum, err := hashStagedFile(f)
		if err != nil {
			s.revertToUploadingDB(ctx, row.ID)
			return WriteChunkResult{}, err
		}
		if sum != row.Sha256 {
			_ = f.Close()
			f = nil
			s.finishSessionDB(ctx, row.ID, row.UserID, SessionFailed, ErrChecksumMismatch.Error())
			_ = os.Remove(stagedPath)
			return WriteChunkResult{}, ErrChecksumMismatch
		}
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		s.revertToUploadingDB(ctx, row.ID)
		return WriteChunkResult{}, fmt.Errorf("failed to rewind staged upload: %w", err)
	}

	beforeOverwrite := params.BeforeOverwrite
	if row.Serial != "" {
		beforeOverwrite = nil
	}
	var stagedSum string
	written, err := params.Destination.WriteFile(WriteFileParams{
		Ctx:        ctx,
		Reader:     f,
		SourcePath: stagedPath,
		RootDir:    row.RootDir,
		FileName:   row.FileName,
		Serial:     row.Serial,
		Overwrite:  row.Overwrite || row.BaseSha256 != "",
		KeepBoth:   row.KeepBoth,
		MinNumber:  int(row.MinNumber),
		Size:       row.TotalSize,
		SHA256: func() (string, error) {
			if stagedSum == "" && row.Sha256 != "" {
				stagedSum = row.Sha256
			}
			if stagedSum != "" {
				return stagedSum, nil
			}
			sum, hashErr := hashStagedFile(f)
			if hashErr != nil {
				return "", hashErr
			}
			if _, seekErr := f.Seek(0, io.SeekStart); seekErr != nil {
				return "", fmt.Errorf("failed to rewind staged upload: %w", seekErr)
			}
			stagedSum = sum
			return sum, nil
		},
		BeforeOverwrite: beforeOverwrite,
		BaseSHA256:      row.BaseSha256,
		KeepReplaced:    params.KeepReplaced,
	})
	if err != nil {
		if commitCannotSucceed(err) {
			_ = f.Close()
			f = nil
			s.finishSessionDB(ctx, row.ID, row.UserID, SessionFailed, err.Error())
			_ = os.Remove(stagedPath)
		} else {
			s.revertToUploadingDB(ctx, row.ID)
		}
		return WriteChunkResult{}, err
	}

	contentSHA256 := row.Sha256
	if contentSHA256 == "" {
		contentSHA256 = stagedSum
	}
	if contentSHA256 == "" && isMediaPath(written.Path) {
		if sum, hashErr := hashStagedFile(f); hashErr == nil {
			contentSHA256 = sum
		}
	}
	_ = f.Close()
	f = nil
	s.finishSessionDB(ctx, row.ID, row.UserID, SessionCompleted, "")
	_ = os.Remove(stagedPath)

	return WriteChunkResult{
		SessionID:     row.ID,
		Offset:        row.CommittedOffset,
		Complete:      true,
		Path:          written.Path,
		Serial:        row.Serial,
		Created:       written.Created,
		Existing:      written.Existing,
		SHA256:        row.Sha256,
		ContentSHA256: contentSHA256,
	}, nil
}

func (s *SessionStore) revertToUploadingDB(ctx context.Context, id string) {
	if err := s.db.Queries.SetUploadSessionState(context.WithoutCancel(ctx), db.SetUploadSessionStateParams{
		State:     string(SessionUploading),
		UpdatedAt: s.now().UTC(),
		ID:        id,
	}); err != nil {
		slog.Warn("upload: failed to reset committing session back to uploading", "session", id, "err", err)
	}
}

func (s *SessionStore) finishSessionTx(ctx context.Context, q db.Querier, id string, userID int64, state SessionState, errText string, now time.Time) error {
	if err := q.FinishUploadSession(ctx, db.FinishUploadSessionParams{
		State:     string(state),
		ErrorText: errText,
		UpdatedAt: now,
		ID:        id,
	}); err != nil {
		return err
	}
	return q.PruneFinishedUploadSessionsForUser(ctx, db.PruneFinishedUploadSessionsForUserParams{
		UserID: userID,
		Cutoff: now.Add(-FinishedSessionMaxAge),
		Limit:  MaxFinishedSessionsPerUser,
	})
}

func (s *SessionStore) finishSessionDB(ctx context.Context, id string, userID int64, state SessionState, errText string) {
	now := s.now().UTC()
	if err := db.InTx(context.WithoutCancel(ctx), s.db.Db, func(q db.Querier) error {
		return s.finishSessionTx(context.WithoutCancel(ctx), q, id, userID, state, errText, now)
	}); err != nil {
		slog.Warn("upload: failed to record finished session state", "session", id, "state", state, "err", err)
	}
}

func (s *SessionStore) describeSessionDB(params DescribeSessionParams) (DescribeSessionResult, error) {
	ctx := context.Background()
	var (
		res           DescribeSessionResult
		expiredStaged *db.GetActiveUploadSessionForUpdateRow
	)
	err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
		row, err := q.GetActiveUploadSessionForUpdate(ctx, db.GetActiveUploadSessionForUpdateParams{
			ID:     params.SessionID,
			UserID: params.UserID,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
		}
		if err != nil {
			return err
		}
		now := s.now().UTC()
		if now.After(row.ExpiresAt) {
			if err := s.finishSessionTx(ctx, q, row.ID, row.UserID, SessionExpired, "", now); err != nil {
				return err
			}
			r := row
			expiredStaged = &r
			return nil
		}
		res = DescribeSessionResult{
			SessionID: row.ID,
			Offset:    row.CommittedOffset,
			TotalSize: row.TotalSize,
			FileName:  row.FileName,
			RootDir:   row.RootDir,
			ExpiresAt: row.ExpiresAt,
		}
		return nil
	})
	if err != nil {
		return DescribeSessionResult{}, err
	}
	if expiredStaged != nil {
		s.removeStagedFile(ctx, Destination{}, expiredStaged.Serial, expiredStaged.StagedName)
		return DescribeSessionResult{}, fmt.Errorf("%w: %q has expired", ErrSessionNotFound, params.SessionID)
	}
	return res, nil
}

func (s *SessionStore) deleteSessionDB(params DeleteSessionParams) error {
	ctx := context.Background()
	var canceled db.GetActiveUploadSessionForUpdateRow
	err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
		row, err := q.GetActiveUploadSessionForUpdate(ctx, db.GetActiveUploadSessionForUpdateParams{
			ID:     params.SessionID,
			UserID: params.UserID,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("%w: %q", ErrSessionNotFound, params.SessionID)
		}
		if err != nil {
			return err
		}
		canceled = row
		return s.finishSessionTx(ctx, q, row.ID, row.UserID, SessionCanceled, "", s.now().UTC())
	})
	if err != nil {
		return err
	}
	s.removeStagedFile(ctx, Destination{}, canceled.Serial, canceled.StagedName)
	return nil
}

func (s *SessionStore) sweepDB(now time.Time) SweepResult {
	ctx := context.Background()
	now = now.UTC()
	expired, err := s.db.Queries.ExpireUploadSessions(ctx, now)
	if err != nil {
		slog.Warn("upload: failed to sweep expired sessions", "err", err)
		return SweepResult{}
	}
	for _, exp := range expired {
		s.removeStagedFile(ctx, Destination{}, exp.Serial, exp.StagedName)
	}
	if err := s.db.Queries.PruneExpiredFinishedUploadSessions(ctx, now.Add(-FinishedSessionMaxAge)); err != nil {
		slog.Warn("upload: failed to prune finished sessions", "err", err)
	}
	if err := s.db.Queries.DeleteExpiredUploadGroupReservations(ctx, now); err != nil {
		slog.Warn("upload: failed to prune expired group reservations", "err", err)
	}
	s.reapOrphanedPartFiles(ctx, now)
	return SweepResult{Expired: len(expired)}
}

// reapOrphanedPartFiles removes staged .part files in the internal staging
// directory that are older than the session TTL and not referenced by any
// active session in PostgreSQL. Live uploads owned by other instances are
// untouched.
func (s *SessionStore) reapOrphanedPartFiles(ctx context.Context, now time.Time) {
	dir, err := s.stagingDirForRegistry(ctx, s.registry, "", false)
	if err != nil {
		return
	}
	matches, _ := filepath.Glob(filepath.Join(dir, stagingPattern))
	if len(matches) == 0 {
		return
	}
	activeNames, err := s.db.Queries.ListActiveStagedNamesForSerial(ctx, "")
	if err != nil {
		slog.Warn("upload: failed to list active staged names during orphan reap", "err", err)
		return
	}
	active := make(map[string]struct{}, len(activeNames))
	for _, name := range activeNames {
		active[name] = struct{}{}
	}
	cutoff := now.Add(-s.ttl)
	for _, fullPath := range matches {
		base := filepath.Base(fullPath)
		if _, ok := active[base]; ok {
			continue
		}
		info, statErr := os.Stat(fullPath)
		if statErr != nil || !info.ModTime().Before(cutoff) {
			continue
		}
		if rmErr := os.Remove(fullPath); rmErr != nil && !os.IsNotExist(rmErr) {
			log.Printf("[upload] failed to remove orphaned upload %s: %v", fullPath, rmErr)
		}
	}
}

func (s *SessionStore) listSessionsDB(params ListSessionsParams) ListSessionsResult {
	ctx := context.Background()
	now := s.now().UTC()
	var result ListSessionsResult

	active, err := s.db.Queries.ListActiveUploadSessionsForUser(ctx, params.UserID)
	if err != nil {
		slog.Warn("upload: failed to list active sessions", "user", params.UserID, "err", err)
	} else {
		result.Active = make([]SessionSummary, 0, len(active))
		for _, row := range active {
			result.Active = append(result.Active, SessionSummary{
				SessionID: row.ID,
				FileName:  row.FileName,
				RootDir:   row.RootDir,
				Serial:    row.Serial,
				TotalSize: row.TotalSize,
				Offset:    row.CommittedOffset,
				State:     SessionState(row.State),
				CreatedAt: row.CreatedAt,
				UpdatedAt: row.UpdatedAt,
				Error:     row.ErrorText,
			})
		}
	}

	finished, err := s.db.Queries.ListFinishedUploadSessionsForUser(ctx, db.ListFinishedUploadSessionsForUserParams{
		UserID: params.UserID,
		Cutoff: now.Add(-FinishedSessionMaxAge),
		Limit:  MaxFinishedSessionsPerUser,
	})
	if err != nil {
		slog.Warn("upload: failed to list finished sessions", "user", params.UserID, "err", err)
	} else {
		result.Finished = make([]SessionSummary, 0, len(finished))
		for _, row := range finished {
			result.Finished = append(result.Finished, SessionSummary{
				SessionID: row.ID,
				FileName:  row.FileName,
				RootDir:   row.RootDir,
				Serial:    row.Serial,
				TotalSize: row.TotalSize,
				Offset:    row.CommittedOffset,
				State:     SessionState(row.State),
				CreatedAt: row.CreatedAt,
				UpdatedAt: row.UpdatedAt,
				Error:     row.ErrorText,
			})
		}
	}
	return result
}

func (s *SessionStore) reserveDB(ctx context.Context, userID int64, serial, rootDir, groupID, dirKey string, group nameGroup, taken map[string]vfs.FileInfo, number int) int {
	now := s.now().UTC()
	expiresAt := now.Add(s.ttl)
	members := make([]string, 0, len(group))
	for _, member := range group {
		members = append(members, member)
	}
	slices.Sort(members)
	membersBytes, _ := json.Marshal(members)
	membersJSON := string(membersBytes)

	chosen := max(number, 0)
	err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
		if err := q.LockUploadGroups(ctx, dirKey); err != nil {
			return err
		}
		existing, err := q.GetUploadGroupReservation(ctx, db.GetUploadGroupReservationParams{
			UserID:  userID,
			Serial:  serial,
			RootDir: rootDir,
			GroupID: groupID,
			Now:     now,
		})
		if err == nil {
			chosen = int(existing.ReservedNumber)
			return q.UpsertUploadGroupReservation(ctx, db.UpsertUploadGroupReservationParams{
				UserID:         userID,
				Serial:         serial,
				RootDir:        rootDir,
				GroupID:        groupID,
				ReservedNumber: existing.ReservedNumber,
				MembersJson:    existing.MembersJson,
				ExpiresAt:      expiresAt,
			})
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if number < 0 {
			others, err := q.ListActiveUploadGroupReservationsInDir(ctx, db.ListActiveUploadGroupReservationsInDirParams{
				Serial:  serial,
				RootDir: rootDir,
				Now:     now,
			})
			if err != nil {
				return err
			}
			reserved := map[string]bool{}
			for _, other := range others {
				if other.UserID == userID && other.GroupID == groupID {
					continue
				}
				var otherMembers []string
				_ = json.Unmarshal([]byte(other.MembersJson), &otherMembers)
				for _, member := range otherMembers {
					reserved[storageutil.FoldName(storageutil.NumberedName(member, int(other.ReservedNumber)))] = true
				}
			}
			chosen = group.number(taken, reserved)
		} else {
			chosen = number
		}
		return q.UpsertUploadGroupReservation(ctx, db.UpsertUploadGroupReservationParams{
			UserID:         userID,
			Serial:         serial,
			RootDir:        rootDir,
			GroupID:        groupID,
			ReservedNumber: int64(chosen),
			MembersJson:    membersJSON,
			ExpiresAt:      expiresAt,
		})
	})
	if err != nil {
		slog.Warn("upload: failed to reserve group number in database", "group", groupID, "err", err)
	}
	return chosen
}
