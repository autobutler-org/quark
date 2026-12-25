package backup

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ResticRepoDir is the restic repository folder inside a backup drive's root.
const ResticRepoDir = BackupsDir + "/restic"

// resticPasswordFileEnv overrides the managed restic password file path.
const resticPasswordFileEnv = "QUARK_RESTIC_PASSWORD_FILE"

const (
	resticTagQuark   = "quark-backup"
	resticTagRunPref = "run:"
	resticTagMeta    = "meta:"
)

// ErrNotEnoughSpace ends the message of a backup that did not fit on its
// drive: "not enough space on <drive> for this backup: delete old backups or
// use a bigger drive", which the app shows as it is.
var ErrNotEnoughSpace = errors.New("delete old backups or use a bigger drive")

// resticMaxUnused is how much unused data a prune leaves in the repository
// rather than repacking it. A pack nothing uses any more is deleted whatever
// the limit; repacking a partly used one means reading and rewriting its live
// blobs over USB, and needs free space for the new pack before the old one
// goes, which a nearly full drive lacks. Twice restic's 5% default makes
// those rewrites rarer while bounding the waste to a tenth of the repository.
const resticMaxUnused = "10%"

// ErrResticNotFound reports that the restic binary is not installed on PATH.
var ErrResticNotFound = errors.New("restic binary not found on PATH; install restic to run snapshot backups")

// ResticProgress carries incremental progress reported by restic backup --json.
type ResticProgress struct {
	PercentDone float64
	TotalFiles  int
	FilesDone   int
	TotalBytes  int64
	BytesDone   int64
	CurrentFile string
}

// ResticBackupRequest configures one restic backup invocation.
type ResticBackupRequest struct {
	RunFolder string
	Sources   []SourceDevice
	DBDumpDir string
	DBFile    string
	// ChatAttachmentsDir is the host directory of the chat's attachment
	// ciphertext, archived when it exists. "" archives none.
	ChatAttachmentsDir string
	OnProgress         func(ResticProgress)
	IOSem              *iosemutil.Semaphore
}

// chatAttachmentsDir is where the chat keeps its attachment ciphertext.
func chatAttachmentsDir(dataDir string) string {
	return filepath.Join(dataDir, storageutil.ChatAttachmentsDirName)
}

// ResticBackupResult summarizes a completed restic backup snapshot.
type ResticBackupResult struct {
	Run          Run
	TotalFiles   int
	FilesCopied  int
	FilesSkipped int
	TotalBytes   int64
	BytesCopied  int64
}

// ResticCheckRequest configures a restic check verification.
type ResticCheckRequest struct {
	Run  Run
	Full bool
}

// ResticRestoreFilesRequest configures restoring one or more drive folders
// from a restic snapshot back onto target VFS namespaces without overwriting.
type ResticRestoreFilesRequest struct {
	Run      Run
	Folders  []RestoreFolder
	Registry vfs.Registry
	EventBus *eventbus.Bus
	IOSem    *iosemutil.Semaphore
	Report   func(float64)
}

// ResticRunner is the narrow boundary around restic repository operations.
// Production uses [ExecResticRunner]; tests can install [FakeResticRunner]
// via [SetResticRunner].
type ResticRunner interface {
	Init(ctx context.Context, target vfs.VFS) error
	Backup(ctx context.Context, target vfs.VFS, req ResticBackupRequest) (ResticBackupResult, error)
	Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error)
	Check(ctx context.Context, target vfs.VFS, req ResticCheckRequest) (*VerifyResult, error)
	Forget(ctx context.Context, target vfs.VFS, snapshotID string, prune bool) error
	// ForgetExpired removes the snapshots the retention policy no longer
	// keeps, prunes the data only they used, and returns the runs removed.
	// newID is the snapshot the backup just made.
	ForgetExpired(ctx context.Context, target vfs.VFS, newID string) ([]Run, error)
	RestoreFiles(ctx context.Context, target vfs.VFS, req ResticRestoreFilesRequest) (RestoreFilesResult, error)
	RestoreDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (dbFile string, err error)
	// AddKey adds phrase to the repository as another key that opens it. A
	// backup drive's Backup Key is one.
	AddKey(ctx context.Context, target vfs.VFS, phrase string) error
	// ReadOnly reads the repository with the password in passwordFile
	// instead of this Quark's own, taking no lock.
	ReadOnly(passwordFile string) ResticReader
	// dataDir is where a backup stages its database dump
	// ([dbDumpStagingDir]).
	dataDir() string
}

var (
	resticRunnerMu      sync.RWMutex
	defaultResticRunner ResticRunner = &ExecResticRunner{}
)

// SetResticRunner replaces the package-level [ResticRunner] and returns a
// function that restores the previous runner. Intended for tests.
func SetResticRunner(r ResticRunner) func() {
	resticRunnerMu.Lock()
	prev := defaultResticRunner
	if r == nil {
		defaultResticRunner = &ExecResticRunner{}
	} else {
		defaultResticRunner = r
	}
	resticRunnerMu.Unlock()
	return func() {
		resticRunnerMu.Lock()
		defaultResticRunner = prev
		resticRunnerMu.Unlock()
	}
}

func currentResticRunner() ResticRunner {
	resticRunnerMu.RLock()
	r := defaultResticRunner
	resticRunnerMu.RUnlock()
	return r
}

func runnerOrDefault(r ResticRunner) ResticRunner {
	if r != nil {
		return r
	}
	return currentResticRunner()
}

// snapshotMeta is JSON-encoded (base64url) into a restic snapshot's meta: tag
// so snapshots carry structured Quark drive and DB dump metadata without a
// separate manifest file.
type snapshotMeta struct {
	Folder      string             `json:"folder"`
	CompletedAt time.Time          `json:"completedAt"`
	Drives      []snapshotMetaItem `json:"drives"`
	DBFile      string             `json:"dbFile,omitempty"`
	DBHostDir   string             `json:"dbHostDir,omitempty"`
	// ChatHostDir is the host path of the chat attachments in the snapshot,
	// "" when it holds none.
	ChatHostDir string `json:"chatHostDir,omitempty"`
	// QuarkVersion is the release that made the snapshot, "" for a
	// development build or a snapshot from before the field.
	QuarkVersion string `json:"quarkVersion,omitempty"`
}

type snapshotMetaItem struct {
	Folder   string `json:"folder"`
	Serial   string `json:"serial"`
	Name     string `json:"name"`
	HostPath string `json:"hostPath,omitempty"`
}

func encodeSnapshotMetaTag(meta snapshotMeta) (string, error) {
	raw, err := json.Marshal(meta)
	if err != nil {
		return "", err
	}
	return resticTagMeta + base64.RawURLEncoding.EncodeToString(raw), nil
}

func decodeSnapshotMetaTags(tags []string) (snapshotMeta, bool) {
	for _, tag := range tags {
		encoded, ok := strings.CutPrefix(tag, resticTagMeta)
		if !ok {
			continue
		}
		raw, err := base64.RawURLEncoding.DecodeString(encoded)
		if err != nil {
			continue
		}
		var meta snapshotMeta
		if err := json.Unmarshal(raw, &meta); err == nil {
			return meta, true
		}
	}
	return snapshotMeta{}, false
}

// resticGlobEscaper escapes the filepath.Match wildcard characters restic reads in
// an exclude or include pattern, so a path in one is matched literally.
var resticGlobEscaper = strings.NewReplacer(`\`, `\\`, `*`, `\*`, `?`, `\?`, `[`, `\[`)

// ExecResticRunner runs the external restic binary via os/exec.
type ExecResticRunner struct {
	// Binary overrides the "restic" executable name when non-empty.
	Binary string
	// PasswordFile overrides the managed password file path when non-empty.
	PasswordFile string
	// DataDir overrides storageutil.GetDataDir() for the managed password file
	// and the database dump staging folder.
	DataDir string
	// Repository, when set, is the restic repository every call uses instead
	// of the one on the target drive, whose VFS is then never read: the
	// off-site copy's s3: URL ([OpenOffsiteRepository]).
	Repository string
	// Env is added to restic's environment: an off-site repository's access
	// keys, which reach restic no other way and are never logged.
	Env []string
	// GlobalArgs go before every restic command: an off-site repository's
	// --limit-upload.
	GlobalArgs []string

	// Injectable hooks for unit tests of ExecResticRunner.
	lookPath func(string) (string, error)
	run      func(ctx context.Context, bin string, args []string, env []string, onLine func(string)) ([]byte, error)
	// runStdin runs restic with stdin fed from a reader ([ExecResticRunner.AddKey]).
	runStdin func(ctx context.Context, bin string, args []string, env []string, stdin io.Reader) ([]byte, error)
}

func (r *ExecResticRunner) binaryName() string {
	if r.Binary != "" {
		return r.Binary
	}
	return "restic"
}

// FindRestic locates the restic binary on PATH.
func FindRestic() (string, error) {
	return (&ExecResticRunner{}).findBinary()
}

func (r *ExecResticRunner) findBinary() (string, error) {
	lp := r.lookPath
	if lp == nil {
		lp = exec.LookPath
	}
	bin, err := lp(r.binaryName())
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrResticNotFound, err)
	}
	return bin, nil
}

// dataDir is the Quark's own data directory: DataDir, or
// storageutil.GetDataDir().
func (r *ExecResticRunner) dataDir() string {
	if r.DataDir != "" {
		return r.DataDir
	}
	return storageutil.GetDataDir()
}

// EnsurePasswordFile resolves the restic repository password file:
// PasswordFile field -> QUARK_RESTIC_PASSWORD_FILE env -> <DataDir>/restic.key
// (created atomically with 0600 permissions if absent).
func (r *ExecResticRunner) EnsurePasswordFile() (string, error) {
	if r.PasswordFile != "" {
		return r.PasswordFile, nil
	}
	if fromEnv := strings.TrimSpace(os.Getenv(resticPasswordFileEnv)); fromEnv != "" {
		return fromEnv, nil
	}
	dataDir := r.dataDir()
	keyPath := filepath.Join(dataDir, "restic.key")
	if _, err := os.Stat(keyPath); err == nil {
		return keyPath, nil
	}
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return "", fmt.Errorf("create restic key directory: %w", err)
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", fmt.Errorf("generate restic key: %w", err)
	}
	f, err := os.OpenFile(keyPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if errors.Is(err, fs.ErrExist) {
		return keyPath, nil
	}
	if err != nil {
		return "", fmt.Errorf("create restic key file: %w", err)
	}
	_, writeErr := f.WriteString(hex.EncodeToString(raw) + "\n")
	closeErr := f.Close()
	if err := errors.Join(writeErr, closeErr); err != nil {
		_ = os.Remove(keyPath)
		return "", fmt.Errorf("write restic key file: %w", err)
	}
	return keyPath, nil
}

func (r *ExecResticRunner) repoHostPath(ctx context.Context, target vfs.VFS) (string, error) {
	if r.Repository != "" {
		return r.Repository, nil
	}
	return hostDir(ctx, target, ResticRepoDir)
}

func (r *ExecResticRunner) resticEnv(repoPath, pwFile string) []string {
	return append([]string{
		"RESTIC_REPOSITORY=" + repoPath,
		"RESTIC_PASSWORD_FILE=" + pwFile,
	}, r.Env...)
}

func (r *ExecResticRunner) execRestic(ctx context.Context, repoPath string, args []string, onLine func(string)) ([]byte, error) {
	bin, err := r.findBinary()
	if err != nil {
		return nil, err
	}
	pwFile, err := r.EnsurePasswordFile()
	if err != nil {
		return nil, err
	}
	env := r.resticEnv(repoPath, pwFile)
	args = append(slices.Clone(r.GlobalArgs), args...)
	if r.run != nil {
		return r.run(ctx, bin, args, env, onLine)
	}
	return defaultRunCommand(ctx, bin, args, env, onLine)
}

func defaultRunCommand(ctx context.Context, bin string, args []string, env []string, onLine func(string)) ([]byte, error) {
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Env = append(os.Environ(), env...)
	if onLine == nil {
		return cmd.CombinedOutput()
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	var stdoutBuf bytes.Buffer
	scanner := bufio.NewScanner(stdout)
	scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := scanner.Text()
		stdoutBuf.WriteString(line)
		stdoutBuf.WriteByte('\n')
		onLine(line)
	}
	waitErr := cmd.Wait()
	if waitErr != nil {
		out := strings.TrimSpace(stderr.String())
		if out == "" {
			out = strings.TrimSpace(stdoutBuf.String())
		}
		return []byte(out), waitErr
	}
	return stdoutBuf.Bytes(), nil
}

// defaultRunStdin runs restic with stdin fed from a reader and returns its
// combined output.
func defaultRunStdin(ctx context.Context, bin string, args []string, env []string, stdin io.Reader) ([]byte, error) {
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Env = append(os.Environ(), env...)
	cmd.Stdin = stdin
	return cmd.CombinedOutput()
}

// Init initializes the encrypted restic repository on target if not present.
func (r *ExecResticRunner) Init(ctx context.Context, target vfs.VFS) error {
	if r.Repository != "" {
		return r.initRemote(ctx)
	}
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return err
	}
	if _, err := os.Stat(filepath.Join(repoPath, "config")); err == nil {
		return nil
	}
	if err := os.MkdirAll(repoPath, 0o755); err != nil {
		return fmt.Errorf("create restic repo dir: %w", err)
	}
	if out, err := r.execRestic(ctx, repoPath, []string{"init", "--json"}, nil); err != nil {
		return formatResticError("init", out, err)
	}
	return nil
}

// Backup runs restic backup --json for all source drives and any DB dump directory.
func (r *ExecResticRunner) Backup(ctx context.Context, target vfs.VFS, req ResticBackupRequest) (ResticBackupResult, error) {
	if err := r.Init(ctx, target); err != nil {
		return ResticBackupResult{}, err
	}
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return ResticBackupResult{}, err
	}

	meta := snapshotMeta{
		Folder:       req.RunFolder,
		CompletedAt:  time.Now(),
		Drives:       make([]snapshotMetaItem, 0, len(req.Sources)),
		DBFile:       req.DBFile,
		DBHostDir:    req.DBDumpDir,
		QuarkVersion: quarkVersion(),
	}
	var paths, excludes []string
	for _, src := range req.Sources {
		srcPath, err := hostDir(ctx, src.Files, "")
		if err != nil {
			return ResticBackupResult{}, fmt.Errorf("resolve source %s: %w", src.Name, err)
		}
		folder := driveDirName(src.Name, src.Serial)
		meta.Drives = append(meta.Drives, snapshotMetaItem{
			Folder:   folder,
			Serial:   src.Serial,
			Name:     src.Name,
			HostPath: srcPath,
		})
		paths = append(paths, srcPath)
		// A pattern without a leading slash matches at any depth, so the
		// Quark's own top-level backups folder is named by its absolute path,
		// with glob characters escaped (#5149).
		excludes = append(excludes, "--exclude="+resticGlobEscaper.Replace(srcPath)+"/"+BackupsDir)
	}
	if req.DBDumpDir != "" {
		paths = append(paths, req.DBDumpDir)
	}
	if req.ChatAttachmentsDir != "" {
		// A Quark nobody has sent a file on has no such directory yet.
		if _, err := os.Stat(req.ChatAttachmentsDir); err == nil {
			meta.ChatHostDir = req.ChatAttachmentsDir
			paths = append(paths, req.ChatAttachmentsDir)
		} else if !errors.Is(err, fs.ErrNotExist) {
			return ResticBackupResult{}, fmt.Errorf("read chat attachments: %w", err)
		}
	}
	if len(paths) == 0 {
		// Restic requires at least one path; archive an empty temp directory.
		emptyDir, err := os.MkdirTemp("", "quark-restic-empty-")
		if err != nil {
			return ResticBackupResult{}, err
		}
		defer os.RemoveAll(emptyDir)
		paths = append(paths, emptyDir)
	}

	metaTag, err := encodeSnapshotMetaTag(meta)
	if err != nil {
		return ResticBackupResult{}, err
	}
	// Version stores and Drive checkpoints sit beside files at any depth.
	args := append([]string{"backup", "--json"}, excludes...)
	args = append(args,
		"--exclude="+storageutil.VersionsDirName,
		"--exclude="+storageutil.GDriveCheckpointFileName,
		"--tag", resticTagQuark,
		"--tag", resticTagRunPref+req.RunFolder,
		"--tag", metaTag,
	)
	args = append(args, paths...)

	var summary struct {
		SnapshotID          string `json:"snapshot_id"`
		TotalFilesProcessed int    `json:"total_files_processed"`
		TotalBytesProcessed int64  `json:"total_bytes_processed"`
		FilesNew            int    `json:"files_new"`
		FilesChanged        int    `json:"files_changed"`
		FilesUnmodified     int    `json:"files_unmodified"`
		DataAdded           int64  `json:"data_added"`
	}
	onLine := func(line string) {
		var msg struct {
			MessageType         string   `json:"message_type"`
			PercentDone         float64  `json:"percent_done"`
			TotalFiles          int      `json:"total_files"`
			FilesDone           int      `json:"files_done"`
			TotalBytes          int64    `json:"total_bytes"`
			BytesDone           int64    `json:"bytes_done"`
			CurrentFiles        []string `json:"current_files"`
			SnapshotID          string   `json:"snapshot_id"`
			TotalFilesProcessed int      `json:"total_files_processed"`
			TotalBytesProcessed int64    `json:"total_bytes_processed"`
			FilesNew            int      `json:"files_new"`
			FilesChanged        int      `json:"files_changed"`
			FilesUnmodified     int      `json:"files_unmodified"`
			DataAdded           int64    `json:"data_added"`
		}
		if err := json.Unmarshal([]byte(line), &msg); err != nil {
			return
		}
		switch msg.MessageType {
		case "status":
			if req.OnProgress != nil {
				cur := ""
				if len(msg.CurrentFiles) > 0 {
					cur = msg.CurrentFiles[0]
				}
				req.OnProgress(ResticProgress{
					PercentDone: msg.PercentDone,
					TotalFiles:  msg.TotalFiles,
					FilesDone:   msg.FilesDone,
					TotalBytes:  msg.TotalBytes,
					BytesDone:   msg.BytesDone,
					CurrentFile: cur,
				})
			}
		case "summary":
			summary.SnapshotID = msg.SnapshotID
			summary.TotalFilesProcessed = msg.TotalFilesProcessed
			summary.TotalBytesProcessed = msg.TotalBytesProcessed
			summary.FilesNew = msg.FilesNew
			summary.FilesChanged = msg.FilesChanged
			summary.FilesUnmodified = msg.FilesUnmodified
			summary.DataAdded = msg.DataAdded
		}
	}

	// A restic killed mid-run leaves its lock behind, and a stale exclusive
	// one from a prune would refuse every backup after it. unlock removes the
	// locks restic calls stale: from a process on this host name that is
	// gone, or not refreshed for 30 minutes, which after a large clock jump
	// can be a live one. This runs under the drive's lock, which everything
	// else in this process that locks the repository holds too ([driveLock]),
	// so none of theirs can be live. Another Quark using the same repository
	// is not covered. A failure here shows in the backup's.
	_, _ = r.execRestic(ctx, repoPath, []string{"unlock"}, nil)
	if out, err := r.execRestic(ctx, repoPath, args, onLine); err != nil {
		err = formatResticError("backup", out, err)
		// restic 0.20.0 writing to a full volume exits 1 with the errno text
		// and the path of the pack it was writing.
		if msg := string(out); strings.Contains(msg, "no space left on device") && strings.Contains(msg, repoPath) {
			return ResticBackupResult{}, fmt.Errorf("%w: %w", ErrNotEnoughSpace, err)
		}
		return ResticBackupResult{}, err
	}

	completedAt := time.Now()
	drives := make([]ManifestDrive, len(meta.Drives))
	for i, d := range meta.Drives {
		drives[i] = ManifestDrive(d)
	}
	folder := req.RunFolder
	if folder == "" {
		folder = summary.SnapshotID
	}
	return ResticBackupResult{
		Run: Run{
			Folder:      folder,
			CompletedAt: completedAt,
			Drives:      drives,
			SizeBytes:   summary.TotalBytesProcessed,
			SnapshotID:  summary.SnapshotID,
			DBFile:      req.DBFile,
			DBHostDir:   req.DBDumpDir,

			ChatAttachmentsHostDir: meta.ChatHostDir,
		},
		TotalFiles:   summary.TotalFilesProcessed,
		FilesCopied:  summary.FilesNew + summary.FilesChanged,
		FilesSkipped: summary.FilesUnmodified,
		TotalBytes:   summary.TotalBytesProcessed,
		BytesCopied:  summary.DataAdded,
	}, nil
}

// Snapshots lists all Quark snapshots in the restic repository, newest first.
// A drive with no repository yet returns an empty list. It takes no restic
// lock (--no-lock), so listing neither fails during a prune nor leaves a lock
// a backup's unlock or prune could meet, and callers need not hold the drive's.
func (r *ExecResticRunner) Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error) {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return nil, err
	}
	// An off-site repository is made when it is set up, and has no path to stat.
	if _, err := os.Stat(filepath.Join(repoPath, "config")); r.Repository == "" && errors.Is(err, fs.ErrNotExist) {
		return []Run{}, nil
	}
	out, err := r.execRestic(ctx, repoPath, []string{"snapshots", "--no-lock", "--json", "--tag", resticTagQuark}, nil)
	if err != nil {
		return nil, formatResticError("snapshots", out, err)
	}
	var rawSnaps []struct {
		ID      string    `json:"id"`
		ShortID string    `json:"short_id"`
		Time    time.Time `json:"time"`
		Tags    []string  `json:"tags"`
		Summary *struct {
			TotalBytesProcessed int64 `json:"total_bytes_processed"`
		} `json:"summary"`
	}
	trimmed := bytes.TrimSpace(out)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		return []Run{}, nil
	}
	if err := json.Unmarshal(trimmed, &rawSnaps); err != nil {
		return nil, fmt.Errorf("decode restic snapshots: %w", err)
	}
	runs := make([]Run, 0, len(rawSnaps))
	for _, s := range rawSnaps {
		run := Run{
			Folder:      s.ShortID,
			CompletedAt: s.Time,
			Drives:      []ManifestDrive{},
			SnapshotID:  s.ID,
		}
		if run.Folder == "" {
			run.Folder = s.ID
		}
		if s.Summary != nil {
			run.SizeBytes = s.Summary.TotalBytesProcessed
		}
		if meta, ok := decodeSnapshotMetaTags(s.Tags); ok {
			if meta.Folder != "" {
				run.Folder = meta.Folder
			}
			if !meta.CompletedAt.IsZero() {
				run.CompletedAt = meta.CompletedAt
			}
			run.DBFile = meta.DBFile
			run.DBHostDir = meta.DBHostDir
			run.ChatAttachmentsHostDir = meta.ChatHostDir
			run.quarkVersion = meta.QuarkVersion
			drives := make([]ManifestDrive, 0, len(meta.Drives))
			run.serials = make([]string, 0, len(meta.Drives))
			for _, d := range meta.Drives {
				run.serials = append(run.serials, d.Serial)
				if d.Folder != path.Base(d.Folder) || strings.HasPrefix(d.Folder, ".") {
					continue
				}
				drives = append(drives, ManifestDrive(d))
			}
			run.Drives = drives
		} else {
			run.undecoded = true
		}
		runs = append(runs, run)
	}
	sortRunsNewestFirst(runs)
	return runs, nil
}

// Check verifies the restic repository integrity (and reads all data packs
// when req.Full is true).
func (r *ExecResticRunner) Check(ctx context.Context, target vfs.VFS, req ResticCheckRequest) (*VerifyResult, error) {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return nil, err
	}
	args := []string{"check", "--json"}
	if req.Full {
		args = append(args, "--read-data")
	}
	out, err := r.execRestic(ctx, repoPath, args, nil)
	res := &VerifyResult{Run: req.Run.Folder}
	if err != nil {
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			msg = err.Error()
		}
		res.Errors = append(res.Errors, msg)
		return res, nil
	}
	// Repository and snapshot verified cleanly.
	res.OK = max(len(req.Run.Drives), 1)
	return res, nil
}

// Forget removes snapshotID from the restic repository and optionally prunes
// unreferenced data packs.
func (r *ExecResticRunner) Forget(ctx context.Context, target vfs.VFS, snapshotID string, prune bool) error {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return err
	}
	args := []string{"forget", snapshotID, "--json"}
	if prune {
		args = append(args, "--prune")
	}
	if out, err := r.execRestic(ctx, repoPath, args, nil); err != nil {
		return formatResticError("forget", out, err)
	}
	return nil
}

// ForgetExpired removes the snapshots [expiredRuns] no longer keeps, newID
// being the one the backup just made, in one forget that prunes the data only
// they used, and returns the runs removed. When the clock looks wrong it
// removes nothing and returns [errRetentionSkipped].
func (r *ExecResticRunner) ForgetExpired(ctx context.Context, target vfs.VFS, newID string) ([]Run, error) {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return nil, err
	}
	runs, err := r.Snapshots(ctx, target)
	if err != nil {
		return nil, err
	}
	removed, err := expiredRuns(runs, newID, time.Now())
	if err != nil || len(removed) == 0 {
		return nil, err
	}
	args := []string{"forget", "--prune", "--max-unused", resticMaxUnused}
	for _, run := range removed {
		args = append(args, run.SnapshotID)
	}
	out, err := r.execRestic(ctx, repoPath, args, nil)
	if err == nil {
		return removed, nil
	}
	// forget removes the snapshots before it prunes, so ask which are gone.
	err = formatResticError("forget", out, err)
	left, listErr := r.Snapshots(ctx, target)
	if listErr != nil {
		return nil, errors.Join(err, listErr)
	}
	removed = slices.DeleteFunc(removed, func(run Run) bool {
		return slices.ContainsFunc(left, func(l Run) bool { return l.SnapshotID == run.SnapshotID })
	})
	return removed, err
}

// RestoreFiles extracts each requested drive folder from the restic snapshot
// into a temporary host directory and copies files into the target VFS
// namespaces without overwriting existing files.
func (r *ExecResticRunner) RestoreFiles(ctx context.Context, target vfs.VFS, req ResticRestoreFilesRequest) (RestoreFilesResult, error) {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return RestoreFilesResult{}, err
	}
	driveHostPaths := make(map[string]string, len(req.Run.Drives))
	for _, d := range req.Run.Drives {
		driveHostPaths[d.Folder] = d.HostPath
	}

	tmpDir, err := os.MkdirTemp("", "quark-restic-restore-")
	if err != nil {
		return RestoreFilesResult{}, err
	}
	defer os.RemoveAll(tmpDir)

	args := []string{"restore", req.Run.SnapshotID, "--target", tmpDir}
	for _, folder := range req.Folders {
		if hp := driveHostPaths[folder.Folder]; hp != "" {
			args = append(args, "--include", resticGlobEscaper.Replace(hp))
		}
	}
	if out, err := r.execRestic(ctx, repoPath, args, nil); err != nil {
		return RestoreFilesResult{}, formatResticError("restore", out, err)
	}

	var result RestoreFilesResult
	for _, folder := range req.Folders {
		dstVFS, err := files.FilesVFS(req.Registry, folder.TargetSerial)
		if err != nil {
			return result, fmt.Errorf("restore %s: %w", folder.Folder, err)
		}
		hp := driveHostPaths[folder.Folder]
		if hp == "" {
			continue
		}
		srcRoot := filepath.Join(tmpDir, hp)
		err = filepath.WalkDir(srcRoot, func(p string, d fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			if err := ctx.Err(); err != nil {
				return err
			}
			rel, err := filepath.Rel(srcRoot, p)
			if err != nil || rel == "." {
				return err
			}
			relSlash := filepath.ToSlash(rel)
			if folder.ToBuiltIn {
				relSlash = path.Join(folder.Folder, relSlash)
			}
			if d.IsDir() {
				return dstVFS.MkdirAll(ctx, relSlash)
			}
			info, err := d.Info()
			if err != nil {
				return err
			}
			copied, err := copyHostFileToVFS(ctx, req.IOSem, p, dstVFS, relSlash)
			if err != nil {
				return err
			}
			if copied {
				result.FilesCopied++
				result.BytesCopied += info.Size()
				if req.EventBus != nil {
					req.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: relSlash, DeviceSerial: folder.TargetSerial})
				}
			} else {
				result.FilesKept++
			}
			return nil
		})
		if err != nil {
			return result, fmt.Errorf("restore %s: %w", folder.Folder, err)
		}
	}
	if req.Report != nil {
		req.Report(1.0)
	}
	return result, nil
}

// RestoreDB extracts the snapshot's canonical database dump and binding MAC
// into destDir and returns the dump filename.
func (r *ExecResticRunner) RestoreDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (string, error) {
	if run.DBFile == "" || run.DBHostDir == "" {
		return "", fmt.Errorf("database backup not found in snapshot: %w", fs.ErrNotExist)
	}
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return "", err
	}
	tmpDir, err := os.MkdirTemp("", "quark-restic-db-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmpDir)

	args := []string{"restore", run.SnapshotID, "--target", tmpDir, "--include", resticGlobEscaper.Replace(run.DBHostDir)}
	if out, err := r.execRestic(ctx, repoPath, args, nil); err != nil {
		return "", formatResticError("restore", out, err)
	}
	restoredDir := filepath.Join(tmpDir, run.DBHostDir)
	for _, name := range []string{run.DBFile, run.DBFile + bindingSuffix} {
		src := filepath.Join(restoredDir, name)
		if _, err := os.Stat(src); errors.Is(err, fs.ErrNotExist) {
			if name == run.DBFile {
				return "", fmt.Errorf("%s not found on device: %w", run.DBFile, fs.ErrNotExist)
			}
			continue
		}
		if err := copyHostFile(src, filepath.Join(destDir, name)); err != nil {
			return "", err
		}
	}
	return run.DBFile, nil
}

func copyHostFileToVFS(ctx context.Context, ioSem *iosemutil.Semaphore, hostSrc string, dst vfs.VFS, dstPath string) (bool, error) {
	if _, err := dst.Stat(ctx, dstPath); err == nil {
		return false, nil
	} else if !errors.Is(err, vfs.ErrNotFound) {
		return false, fmt.Errorf("stat %s: %w", dstPath, err)
	}
	if ioSem != nil {
		if !ioSem.AcquireDefault(ctx) {
			return false, fmt.Errorf("restore: IO semaphore timeout copying %s", dstPath)
		}
		defer ioSem.Release()
	}
	f, err := os.Open(hostSrc)
	if err != nil {
		return false, err
	}
	defer f.Close()
	if err := dst.MkdirAll(ctx, path.Dir(dstPath)); err != nil {
		return false, err
	}
	err = dst.Write(ctx, dstPath, f, vfs.WriteOptions{IfNoneMatch: "*"})
	if errors.Is(err, vfs.ErrConflict) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return true, nil
}

func copyHostFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_, copyErr := io.Copy(out, in)
	return errors.Join(copyErr, out.Close())
}

func formatResticError(subcommand string, out []byte, err error) error {
	msg := strings.TrimSpace(string(out))
	// Only this Quark's own key is ever tried here, so a repository it does
	// not open is another Quark's, and restic changed nothing on it.
	if strings.Contains(msg, resticWrongPassword) {
		return fmt.Errorf("%w (restic %s: %s)", ErrForeignBackupDrive, subcommand, msg)
	}
	if msg != "" {
		return fmt.Errorf("restic %s failed: %s (%w)", subcommand, msg, err)
	}
	return fmt.Errorf("restic %s failed: %w", subcommand, err)
}

func sortRunsNewestFirst(runs []Run) {
	slices.SortFunc(runs, func(a, b Run) int {
		if c := b.CompletedAt.Compare(a.CompletedAt); c != 0 {
			return c
		}
		return strings.Compare(b.Folder, a.Folder)
	})
}
