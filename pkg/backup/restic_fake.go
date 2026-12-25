package backup

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	fakeConfigPath = ResticRepoDir + "/config.json"
	fakeIndexDir   = ResticRepoDir + "/index"
	fakeDataDir    = ResticRepoDir + "/data"
	fakeDBDir      = ResticRepoDir + "/db"
)

type fakeFileRecord struct {
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

type fakeSnapshotRecord struct {
	ID          string                    `json:"id"`
	Folder      string                    `json:"folder"`
	CompletedAt time.Time                 `json:"completedAt"`
	Drives      []ManifestDrive           `json:"drives"`
	SizeBytes   int64                     `json:"sizeBytes"`
	DBFile      string                    `json:"dbFile,omitempty"`
	Files       map[string]fakeFileRecord `json:"files"`
	// ChatDir is the host directory the snapshot's chat attachments came
	// from, "" when it holds none.
	ChatDir string `json:"chatDir,omitempty"`
	// QuarkVersion is the release the snapshot says made it.
	QuarkVersion string `json:"quarkVersion,omitempty"`
}

// FakeResticRunner is a VFS-backed [ResticRunner] for deterministic unit and
// HTTP handler tests without requiring the restic binary on PATH.
type FakeResticRunner struct{}

// NewFakeResticRunner returns a new [FakeResticRunner].
func NewFakeResticRunner() *FakeResticRunner {
	return &FakeResticRunner{}
}

// SeedRunParams configures [FakeResticRunner.SeedRun] for tests.
type SeedRunParams struct {
	Folder      string
	CompletedAt time.Time
	Drives      []ManifestDrive
	// Files maps "<driveFolder>/<relPath>" to file content.
	Files map[string]string
	// DBDumpDir and DBFile optionally attach a host DB dump (and its .mac) to the run.
	DBDumpDir string
	DBFile    string
	// QuarkVersion is the release the run says made it.
	QuarkVersion string
}

// SeedRun inserts a completed snapshot directly into target's fake restic repo.
func (f *FakeResticRunner) SeedRun(ctx context.Context, target vfs.VFS, params SeedRunParams) (Run, error) {
	if err := f.Init(ctx, target); err != nil {
		return Run{}, err
	}
	id := randomSnapshotID()
	completedAt := params.CompletedAt
	if completedAt.IsZero() {
		completedAt = time.Now()
	}
	folder := params.Folder
	if folder == "" {
		folder = completedAt.Format(runFolderLayout)
	}
	rec := fakeSnapshotRecord{
		ID:          id,
		Folder:      folder,
		CompletedAt: completedAt,
		Drives:      params.Drives,
		DBFile:      params.DBFile,
		Files:       map[string]fakeFileRecord{},

		QuarkVersion: params.QuarkVersion,
	}
	if rec.Drives == nil {
		rec.Drives = []ManifestDrive{}
	}
	for rel, content := range params.Files {
		dst := path.Join(fakeDataDir, id, rel)
		if err := target.MkdirAll(ctx, path.Dir(dst)); err != nil {
			return Run{}, err
		}
		if err := target.Write(ctx, dst, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			return Run{}, err
		}
		sum := sha256.Sum256([]byte(content))
		rec.Files[rel] = fakeFileRecord{
			SHA256: hex.EncodeToString(sum[:]),
			Size:   int64(len(content)),
		}
		rec.SizeBytes += int64(len(content))
	}
	if params.DBDumpDir != "" && params.DBFile != "" {
		if err := f.storeDBFiles(ctx, target, id, params.DBDumpDir, params.DBFile, &rec); err != nil {
			return Run{}, err
		}
	}
	if err := f.writeIndex(ctx, target, rec); err != nil {
		return Run{}, err
	}
	return rec.toRun(), nil
}

func (f *FakeResticRunner) Init(ctx context.Context, target vfs.VFS) error {
	if _, err := target.Stat(ctx, fakeConfigPath); err == nil {
		return nil
	}
	if err := target.MkdirAll(ctx, ResticRepoDir); err != nil {
		return err
	}
	if err := f.initMarkers(ctx, target); err != nil {
		return err
	}
	return target.Write(ctx, fakeConfigPath, strings.NewReader(`{"version":2}`), vfs.WriteOptions{ContentType: "application/json"})
}

func (f *FakeResticRunner) Backup(ctx context.Context, target vfs.VFS, req ResticBackupRequest) (ResticBackupResult, error) {
	if err := f.Init(ctx, target); err != nil {
		return ResticBackupResult{}, err
	}
	id := randomSnapshotID()
	dataRoot := path.Join(fakeDataDir, id)
	dbRoot := path.Join(fakeDBDir, id)
	cleanup := func() {
		cleanCtx := context.WithoutCancel(ctx)
		_ = target.Delete(cleanCtx, dataRoot, vfs.DeleteOptions{Recursive: true})
		_ = target.Delete(cleanCtx, dbRoot, vfs.DeleteOptions{Recursive: true})
	}

	// Count total files/bytes across sources for progress reporting.
	totalFiles := 0
	var totalBytes int64
	for _, src := range req.Sources {
		err := walkBackedUp(ctx, src.Files, "", func(fi vfs.FileInfo) error {
			if err := skipBackupsDir(fi); err != nil {
				return err
			}
			if !fi.IsDir {
				totalFiles++
				totalBytes += fi.Size
			}
			return nil
		})
		if err != nil {
			return ResticBackupResult{}, fmt.Errorf("scan %s: %w", src.Name, err)
		}
	}

	drives := make([]ManifestDrive, 0, len(req.Sources))
	filesMap := map[string]fakeFileRecord{}
	filesDone := 0
	var bytesDone int64

	for _, src := range req.Sources {
		driveFolder := driveDirName(src.Name, src.Serial)
		drives = append(drives, ManifestDrive{Folder: driveFolder, Serial: src.Serial, Name: src.Name})
		err := walkBackedUp(ctx, src.Files, "", func(fi vfs.FileInfo) error {
			if err := ctx.Err(); err != nil {
				return err
			}
			if err := skipBackupsDir(fi); err != nil {
				return err
			}
			if fi.IsDir {
				return nil
			}
			if req.IOSem != nil {
				if !req.IOSem.AcquireDefault(ctx) {
					return fmt.Errorf("snapshot: IO semaphore timeout copying %s", fi.Path)
				}
				defer req.IOSem.Release()
			}
			rel := path.Join(driveFolder, fi.Path)
			dst := path.Join(dataRoot, rel)
			if err := target.MkdirAll(ctx, path.Dir(dst)); err != nil {
				return err
			}
			reader, err := src.Files.Open(ctx, fi.Path)
			if err != nil {
				return err
			}
			raw, readErr := io.ReadAll(reader)
			_ = reader.Close()
			if readErr != nil {
				return readErr
			}
			if err := target.Write(ctx, dst, bytes.NewReader(raw), vfs.WriteOptions{}); err != nil {
				return err
			}
			sum := sha256.Sum256(raw)
			filesMap[rel] = fakeFileRecord{SHA256: hex.EncodeToString(sum[:]), Size: int64(len(raw))}
			filesDone++
			bytesDone += int64(len(raw))
			if req.OnProgress != nil {
				pct := 1.0
				if totalFiles > 0 {
					pct = float64(filesDone) / float64(totalFiles)
				}
				req.OnProgress(ResticProgress{
					PercentDone: pct,
					TotalFiles:  totalFiles,
					FilesDone:   filesDone,
					TotalBytes:  totalBytes,
					BytesDone:   bytesDone,
					CurrentFile: fi.Path,
				})
			}
			return nil
		})
		if err != nil {
			cleanup()
			return ResticBackupResult{}, fmt.Errorf("backup %s: %w", src.Name, err)
		}
	}

	rec := fakeSnapshotRecord{
		ID:          id,
		Folder:      req.RunFolder,
		CompletedAt: time.Now(),
		Drives:      drives,
		SizeBytes:   bytesDone,
		DBFile:      req.DBFile,
		Files:       filesMap,
	}
	if rec.Folder == "" {
		rec.Folder = id
	}
	if req.DBDumpDir != "" && req.DBFile != "" {
		if err := f.storeDBFiles(ctx, target, id, req.DBDumpDir, req.DBFile, &rec); err != nil {
			cleanup()
			return ResticBackupResult{}, err
		}
	}
	if req.ChatAttachmentsDir != "" {
		if err := f.storeChatAttachments(ctx, target, id, req.ChatAttachmentsDir, &rec); err != nil {
			cleanup()
			return ResticBackupResult{}, err
		}
	}
	if err := f.writeIndex(ctx, target, rec); err != nil {
		cleanup()
		return ResticBackupResult{}, err
	}
	return ResticBackupResult{
		Run:         rec.toRun(),
		TotalFiles:  filesDone,
		FilesCopied: filesDone,
		TotalBytes:  bytesDone,
		BytesCopied: bytesDone,
	}, nil
}

func (f *FakeResticRunner) Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error) {
	entries, err := target.List(ctx, fakeIndexDir, &vfs.ListFilter{SkipFolderSizes: true})
	if errors.Is(err, vfs.ErrNotFound) {
		return []Run{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("list restic snapshots: %w", err)
	}
	runs := []Run{}
	for _, entry := range entries {
		name := strings.TrimSuffix(entry.Name, "/")
		if entry.IsDir || !strings.HasSuffix(name, ".json") || strings.HasPrefix(name, ".") {
			continue
		}
		rec, err := f.readIndex(ctx, target, path.Join(fakeIndexDir, name))
		if err != nil {
			continue
		}
		runs = append(runs, rec.toRun())
	}
	sortRunsNewestFirst(runs)
	return runs, nil
}

func (f *FakeResticRunner) Check(ctx context.Context, target vfs.VFS, req ResticCheckRequest) (*VerifyResult, error) {
	rec, err := f.readIndex(ctx, target, path.Join(fakeIndexDir, req.Run.SnapshotID+".json"))
	if err != nil {
		return nil, err
	}
	result := &VerifyResult{Run: req.Run.Folder}
	for rel, expected := range rec.Files {
		filePath := path.Join(fakeDataDir, rec.ID, rel)
		info, err := target.Stat(ctx, filePath)
		if err != nil || info.IsDir {
			result.Missing = append(result.Missing, rel)
			continue
		}
		if !req.Full {
			if info.Size == expected.Size {
				result.OK++
			} else {
				result.Corrupted = append(result.Corrupted, rel)
			}
			continue
		}
		file, err := target.Open(ctx, filePath)
		if err != nil {
			result.Errors = append(result.Errors, fmt.Sprintf("%s: %v", rel, err))
			continue
		}
		h := sha256.New()
		_, copyErr := io.Copy(h, file)
		_ = file.Close()
		if copyErr != nil {
			result.Errors = append(result.Errors, fmt.Sprintf("%s: %v", rel, copyErr))
			continue
		}
		if hex.EncodeToString(h.Sum(nil)) != expected.SHA256 {
			result.Corrupted = append(result.Corrupted, rel)
		} else {
			result.OK++
		}
	}
	return result, nil
}

func (f *FakeResticRunner) Forget(ctx context.Context, target vfs.VFS, snapshotID string, _ bool) error {
	if err := target.Delete(ctx, path.Join(fakeIndexDir, snapshotID+".json"), vfs.DeleteOptions{}); err != nil {
		return err
	}
	_ = target.Delete(ctx, path.Join(fakeDataDir, snapshotID), vfs.DeleteOptions{Recursive: true})
	_ = target.Delete(ctx, path.Join(fakeDBDir, snapshotID), vfs.DeleteOptions{Recursive: true})
	return nil
}

// ForgetExpired keeps every fake snapshot; the policy itself is
// [expiredRuns], tested on its own.
func (f *FakeResticRunner) ForgetExpired(context.Context, vfs.VFS, string) ([]Run, error) {
	return nil, nil
}

// dataDir stages the fake's database dumps in a temp folder of this process,
// so tests never write to the real data directory and test binaries running
// side by side never share one.
func (f *FakeResticRunner) dataDir() string {
	return filepath.Join(os.TempDir(), "quark-fake-restic-"+strconv.Itoa(os.Getpid()))
}

func (f *FakeResticRunner) RestoreFiles(ctx context.Context, target vfs.VFS, req ResticRestoreFilesRequest) (RestoreFilesResult, error) {
	rec, err := f.readIndex(ctx, target, path.Join(fakeIndexDir, req.Run.SnapshotID+".json"))
	if err != nil {
		return RestoreFilesResult{}, err
	}

	var result RestoreFilesResult
	total := len(rec.Files)
	for _, folder := range req.Folders {
		dst, err := files.FilesVFS(req.Registry, folder.TargetSerial)
		if err != nil {
			return result, fmt.Errorf("restore %s: %w", folder.Folder, err)
		}
		prefix := folder.Folder + "/"
		for rel := range rec.Files {
			if !strings.HasPrefix(rel, prefix) {
				continue
			}
			if err := ctx.Err(); err != nil {
				return result, err
			}
			inner := strings.TrimPrefix(rel, prefix)
			dstPath := inner
			if folder.ToBuiltIn {
				dstPath = path.Join(folder.Folder, inner)
			}
			srcPath := path.Join(fakeDataDir, rec.ID, rel)
			copied, size, err := restoreVFSFile(ctx, req.IOSem, target, srcPath, dst, dstPath)
			if err != nil {
				return result, fmt.Errorf("restore %s: %w", folder.Folder, err)
			}
			if copied {
				result.FilesCopied++
				result.BytesCopied += size
				if req.EventBus != nil {
					req.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dstPath, DeviceSerial: folder.TargetSerial})
				}
			} else {
				result.FilesKept++
			}
		}
	}
	if req.Report != nil && total > 0 {
		req.Report(1.0)
	}
	return result, nil
}

func (f *FakeResticRunner) RestoreDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (string, error) {
	if run.DBFile == "" {
		return "", fmt.Errorf("database backup not found on device: %w", fs.ErrNotExist)
	}
	for _, name := range []string{run.DBFile, run.DBFile + bindingSuffix} {
		srcPath := path.Join(fakeDBDir, run.SnapshotID, name)
		reader, err := target.Open(ctx, srcPath)
		if errors.Is(err, vfs.ErrNotFound) {
			if name == run.DBFile {
				return "", fmt.Errorf("%s not found on device: %w", run.DBFile, fs.ErrNotExist)
			}
			continue
		}
		if err != nil {
			return "", err
		}
		data, readErr := io.ReadAll(reader)
		_ = reader.Close()
		if readErr != nil {
			return "", readErr
		}
		if err := os.WriteFile(filepath.Join(destDir, name), data, 0o600); err != nil {
			return "", err
		}
	}
	return run.DBFile, nil
}

func (f *FakeResticRunner) storeDBFiles(ctx context.Context, target vfs.VFS, id, dbDumpDir, dbFile string, rec *fakeSnapshotRecord) error {
	for _, name := range []string{dbFile, dbFile + bindingSuffix} {
		hostFile := filepath.Join(dbDumpDir, name)
		data, err := os.ReadFile(hostFile)
		if errors.Is(err, fs.ErrNotExist) {
			if name == dbFile {
				return err
			}
			continue
		}
		if err != nil {
			return err
		}
		dst := path.Join(fakeDBDir, id, name)
		if err := target.MkdirAll(ctx, path.Dir(dst)); err != nil {
			return err
		}
		if err := target.Write(ctx, dst, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			return err
		}
		if name == dbFile {
			rec.SizeBytes += int64(len(data))
		}
	}
	return nil
}

func (f *FakeResticRunner) writeIndex(ctx context.Context, target vfs.VFS, rec fakeSnapshotRecord) error {
	if err := target.MkdirAll(ctx, fakeIndexDir); err != nil {
		return err
	}
	raw, err := json.Marshal(rec)
	if err != nil {
		return err
	}
	return target.Write(ctx, path.Join(fakeIndexDir, rec.ID+".json"), bytes.NewReader(raw), vfs.WriteOptions{ContentType: "application/json"})
}

func (f *FakeResticRunner) readIndex(ctx context.Context, target vfs.VFS, p string) (fakeSnapshotRecord, error) {
	file, err := target.Open(ctx, p)
	if err != nil {
		return fakeSnapshotRecord{}, err
	}
	defer file.Close()
	var rec fakeSnapshotRecord
	if err := json.NewDecoder(file).Decode(&rec); err != nil {
		return fakeSnapshotRecord{}, err
	}
	return rec, nil
}

func (rec fakeSnapshotRecord) toRun() Run {
	drives := make([]ManifestDrive, 0, len(rec.Drives))
	for _, d := range rec.Drives {
		if d.Folder != path.Base(d.Folder) || strings.HasPrefix(d.Folder, ".") {
			continue
		}
		drives = append(drives, d)
	}
	return Run{
		Folder:      rec.Folder,
		CompletedAt: rec.CompletedAt,
		Drives:      drives,
		SizeBytes:   rec.SizeBytes,
		SnapshotID:  rec.ID,
		DBFile:      rec.DBFile,

		ChatAttachmentsHostDir: rec.ChatDir,

		quarkVersion: rec.QuarkVersion,
	}
}

func randomSnapshotID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}
