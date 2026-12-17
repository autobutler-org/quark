package gdrive

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"path"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	maxSameDayFolders = 1000
	detailMinInterval = 500 * time.Millisecond
)

// PickDestinationFolder chooses a free dated folder name at the drive root:
// "Google Drive YYYY-MM-DD", or "Google Drive YYYY-MM-DD (2)" and so on when an
// earlier import already ran on the same day.
func PickDestinationFolder(ctx context.Context, fsys vfs.VFS, now time.Time) (string, error) {
	base := FolderPrefix + now.Format("2006-01-02")
	for n := 1; n <= maxSameDayFolders; n++ {
		name := base
		if n > 1 {
			name = fmt.Sprintf("%s (%d)", base, n)
		}
		_, err := fsys.Stat(ctx, name)
		if errors.Is(err, vfs.ErrNotFound) {
			if err := fsys.MkdirAll(ctx, name); err != nil {
				return "", fmt.Errorf("create destination folder %s: %w", name, err)
			}
			return name, nil
		}
		if err != nil {
			return "", fmt.Errorf("stat destination folder %s: %w", name, err)
		}
	}
	return "", fmt.Errorf("could not allocate destination folder for %s", base)
}

// ImportParams configures a single Google Drive import run.
type ImportParams struct {
	Ctx         context.Context
	JobID       int64
	Job         JobParams
	Service     *Service
	Registry    vfs.Registry
	Queries     db.Querier
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
	Report      func(float64)
}

// FailedConversion records one Google Workspace conversion or file download
// that failed and was listed in Import report.txt.
type FailedConversion struct {
	FileID   string
	Name     string
	MimeType string
	RelPath  string
	Reason   string
}

// ExportedRecord records one Google Workspace file converted and written to
// disk.
type ExportedRecord struct {
	FileID     string
	Name       string
	SourceType string
	RelPath    string
	Bytes      int64
}

// ImportResult summarizes a completed import run.
type ImportResult struct {
	TotalFiles        int
	CompletedFiles    int
	ExportedFiles     int
	SkippedFiles      int
	FailedFiles       int
	BytesWritten      int64
	ReportPath        string
	Exported          []ExportedRecord
	FailedConversions []FailedConversion
	Plan              ImportPlan
}

// RunImport executes or resumes one Google Drive import job.
func RunImport(params ImportParams) (ImportResult, error) {
	ctx := params.Ctx
	svc := params.Service
	fsys, err := vfs.FilesFS(params.Registry, params.Job.Serial)
	if err != nil {
		return ImportResult{}, err
	}

	tokenRec, err := svc.TokenStore.Load(params.Job.TokenID)
	if err != nil {
		return ImportResult{}, err
	}

	var detailMu sync.Mutex
	detail := JobDetail{
		Phase:             PhaseListing,
		DestinationSerial: params.Job.Serial,
		DestinationPath:   params.Job.RelPath,
		Message:           "Listing files in Google Drive",
	}
	var lastDetailAt time.Time
	saveDetail := func(force bool) {
		detailMu.Lock()
		if !force && time.Since(lastDetailAt) < detailMinInterval {
			detailMu.Unlock()
			return
		}
		lastDetailAt = time.Now()
		snap := detail
		detailMu.Unlock()

		if params.Queries == nil || params.JobID == 0 {
			return
		}
		encoded, err := json.Marshal(snap)
		if err != nil {
			return
		}
		_ = params.Queries.UpdateJobDetail(context.WithoutCancel(ctx), db.UpdateJobDetailParams{
			Detail: string(encoded),
			ID:     params.JobID,
		})
	}
	reportProgress := func(frac float64) {
		if params.Report != nil {
			params.Report(frac)
		}
	}

	// Publish listing phase before the first file appears.
	saveDetail(true)
	reportProgress(0)

	client := NewClient(ClientParams{
		APIBaseURL:   svc.Config.APIBaseURL,
		OAuthBaseURL: svc.Config.OAuthBaseURL,
		HTTPClient:   svc.Config.HTTPClient,
		Token:        tokenRec,
		Now:          svc.Config.Now,
		Sleep:        svc.Config.Sleep,
		OnTokenSave: func(updated TokenRecord) {
			if saveErr := svc.TokenStore.Save(params.Job.TokenID, updated); saveErr != nil {
				log.Printf("[gdrive] save refreshed token for job %d: %v", params.JobID, saveErr)
			}
		},
		OnRateLimit: func(limited bool) {
			detailMu.Lock()
			changed := detail.RateLimited != limited
			detail.RateLimited = limited
			if limited {
				detail.Message = "Waiting for Google Drive rate limit"
			} else if detail.Phase == PhaseTransferring {
				detail.Message = "Downloading files from Google Drive"
			}
			detailMu.Unlock()
			if changed {
				saveDetail(true)
			}
		},
	})

	items, err := client.ListMyDrive(ctx)
	if err != nil {
		return ImportResult{}, err
	}
	plan := BuildPlan(items)

	if err := fsys.MkdirAll(ctx, params.Job.RelPath); err != nil {
		return ImportResult{}, fmt.Errorf("create destination folder: %w", err)
	}
	checkpoint, err := OpenCheckpoint(ctx, fsys, params.Job.RelPath)
	if err != nil {
		return ImportResult{}, err
	}

	// Create every planned folder in the destination tree before copying bytes.
	for _, folder := range plan.Folders {
		if err := ctx.Err(); err != nil {
			return ImportResult{}, err
		}
		if err := fsys.MkdirAll(ctx, path.Join(params.Job.RelPath, folder)); err != nil {
			if storageutil.IsNoSpace(err) {
				markDiskFull(&detailMu, &detail, saveDetail)
				return ImportResult{}, ErrDiskFull
			}
			return ImportResult{}, fmt.Errorf("create folder %s: %w", folder, err)
		}
	}

	checkFreeSpace := func(ctx context.Context) (uint64, bool) {
		if svc.Config.FreeSpace != nil {
			free, err := svc.Config.FreeSpace(ctx)
			return free, err == nil
		}
		if sr, ok := fsys.(vfs.SpaceReporter); ok {
			free, err := sr.FreeSpace(ctx)
			return free, err == nil
		}
		return 0, false
	}

	// Account for files already finished in a prior run (resume).
	var pending []PlannedFile
	var bytesAlreadyWritten int64
	var remainingBlobBytes int64
	completedCount := 0
	exportedCount := 0
	var exportedRecords []ExportedRecord
	var failedRecords []FailedConversion

	for _, pf := range plan.Files {
		if entry, ok := checkpoint.IsDone(pf.File); ok {
			destFile := path.Join(params.Job.RelPath, pf.RelPath)
			if _, statErr := fsys.Stat(ctx, destFile); statErr == nil {
				completedCount++
				bytesAlreadyWritten += entry.Bytes
				if pf.IsWorkspace {
					exportedCount++
					exportedRecords = append(exportedRecords, ExportedRecord{
						FileID:     pf.File.ID,
						Name:       pf.File.Name,
						SourceType: pf.Export.TypeLabel,
						RelPath:    pf.RelPath,
						Bytes:      entry.Bytes,
					})
				}
				continue
			}
		}
		pending = append(pending, pf)
		if !pf.IsWorkspace {
			remainingBlobBytes += pf.File.SizeBytes()
		}
	}

	freeSpace, hasFreeSpace := checkFreeSpace(ctx)
	detailMu.Lock()
	detail.Phase = PhaseTransferring
	detail.TotalFiles = len(plan.Files)
	detail.CompletedFiles = completedCount
	detail.ExportedFiles = exportedCount
	detail.SkippedFiles = len(plan.Skipped)
	detail.BlobBytesTotal = plan.BlobBytesTotal
	detail.BytesWritten = bytesAlreadyWritten
	detail.FreeSpaceBytes = freeSpace
	detail.RequiredBytesEstimate = bytesAlreadyWritten + remainingBlobBytes
	detail.Message = "Downloading files from Google Drive"
	detailMu.Unlock()
	saveDetail(true)

	if len(plan.Files) > 0 {
		reportProgress(float64(completedCount) / float64(len(plan.Files)))
	}

	// Pre-flight check: if disk is already below headroom or cannot hold the
	// next blob, stop cleanly before downloading so the user can free space.
	if hasFreeSpace && len(pending) > 0 && freeSpace <= svc.Config.MinFreeBytes {
		markDiskFull(&detailMu, &detail, saveDetail)
		return ImportResult{}, ErrDiskFull
	}

	// Bounded concurrent transfer: separate semaphores for blobs and Workspace
	// conversions.
	workCtx, cancelWork := context.WithCancel(ctx)
	defer cancelWork()

	blobSem := make(chan struct{}, svc.Config.BlobConcurrency)
	convSem := make(chan struct{}, svc.Config.ConvertConcurrency)

	var (
		wg         sync.WaitGroup
		recMu      sync.Mutex
		fatalMu    sync.Mutex
		fatalErr   error
		diskFull   bool
		totalFiles = len(plan.Files)
	)
	setFatal := func(err error, isDiskFull bool) {
		fatalMu.Lock()
		if fatalErr == nil {
			fatalErr = err
			diskFull = isDiskFull
			cancelWork()
		}
		fatalMu.Unlock()
	}

	for _, pf := range pending {
		if workCtx.Err() != nil {
			break
		}
		sem := blobSem
		if pf.IsWorkspace {
			sem = convSem
		}
		select {
		case <-workCtx.Done():
			continue
		case sem <- struct{}{}:
		}

		wg.Add(1)
		go func(pf PlannedFile, sem chan struct{}) {
			defer wg.Done()
			defer func() { <-sem }()

			if workCtx.Err() != nil {
				return
			}

			// Re-check free space before each file write.
			if free, ok := checkFreeSpace(workCtx); ok {
				detailMu.Lock()
				detail.FreeSpaceBytes = free
				detailMu.Unlock()
				need := svc.Config.MinFreeBytes
				if !pf.IsWorkspace && pf.File.SizeBytes() > 0 {
					need += uint64(pf.File.SizeBytes())
				}
				if free < need {
					setFatal(ErrDiskFull, true)
					return
				}
			}

			if params.IOSemaphore != nil {
				if !params.IOSemaphore.AcquireDefault(workCtx) {
					if workCtx.Err() == nil {
						setFatal(fmt.Errorf("IO semaphore timeout writing %s", pf.RelPath), false)
					}
					return
				}
				defer params.IOSemaphore.Release()
			}

			destFile := path.Join(params.Job.RelPath, pf.RelPath)
			detailMu.Lock()
			detail.CurrentFile = pf.RelPath
			detailMu.Unlock()
			saveDetail(false)

			onBytes := func(delta int64) {
				detailMu.Lock()
				detail.BytesWritten += delta
				detailMu.Unlock()
				saveDetail(false)
			}

			var written int64
			var txErr error
			if pf.IsWorkspace {
				written, txErr = client.ExportWorkspaceToVFS(workCtx, fsys, destFile, pf.File.ID, pf.Export.TargetMimeType, onBytes)
			} else {
				written, txErr = client.DownloadBlobToVFS(workCtx, fsys, destFile, pf.File, onBytes)
			}

			if txErr != nil {
				if workCtx.Err() != nil {
					return
				}
				if storageutil.IsNoSpace(txErr) || errors.Is(txErr, ErrDiskFull) {
					setFatal(ErrDiskFull, true)
					return
				}
				if errors.Is(txErr, ErrPolicyEnforced) {
					setFatal(txErr, false)
					return
				}
				// Record failed conversion / file transfer in checkpoint and report,
				// then continue importing remaining files.
				recMu.Lock()
				failedRecords = append(failedRecords, FailedConversion{
					FileID:   pf.File.ID,
					Name:     pf.File.Name,
					MimeType: pf.File.MimeType,
					RelPath:  pf.RelPath,
					Reason:   txErr.Error(),
				})
				recMu.Unlock()
				_ = checkpoint.Append(workCtx, CheckpointEntry{
					FileID:   pf.File.ID,
					Revision: pf.File.HeadRevisionID,
					MD5:      pf.File.MD5Checksum,
					RelPath:  pf.RelPath,
					Status:   checkpointStatusFailed,
					Exported: pf.IsWorkspace,
					Error:    txErr.Error(),
				})
				detailMu.Lock()
				detail.FailedFiles++
				frac := 0.0
				if totalFiles > 0 {
					frac = float64(detail.CompletedFiles+detail.FailedFiles) / float64(totalFiles)
				}
				detailMu.Unlock()
				saveDetail(false)
				reportProgress(frac)
				return
			}

			// Preserve Drive modification time when available.
			if pf.File.ModifiedTime != "" {
				if modTime, parseErr := time.Parse(time.RFC3339, pf.File.ModifiedTime); parseErr == nil {
					if setter, ok := fsys.(vfs.TimeSetter); ok {
						_ = setter.SetModTime(workCtx, destFile, modTime)
					}
				}
			}

			// Mark done in checkpoint ONLY after atomic rename (and MD5 match for blobs).
			if err := checkpoint.Append(workCtx, CheckpointEntry{
				FileID:   pf.File.ID,
				Revision: pf.File.HeadRevisionID,
				MD5:      pf.File.MD5Checksum,
				RelPath:  pf.RelPath,
				Status:   checkpointStatusDone,
				Bytes:    written,
				Exported: pf.IsWorkspace,
			}); err != nil {
				if storageutil.IsNoSpace(err) {
					setFatal(ErrDiskFull, true)
					return
				}
				setFatal(err, false)
				return
			}

			if params.EventBus != nil {
				params.EventBus.Publish(eventbus.Event{
					Kind:         eventbus.EventUpload,
					Path:         destFile,
					DeviceSerial: params.Job.Serial,
				})
			}

			if pf.IsWorkspace {
				recMu.Lock()
				exportedRecords = append(exportedRecords, ExportedRecord{
					FileID:     pf.File.ID,
					Name:       pf.File.Name,
					SourceType: pf.Export.TypeLabel,
					RelPath:    pf.RelPath,
					Bytes:      written,
				})
				recMu.Unlock()
			}

			detailMu.Lock()
			detail.CompletedFiles++
			if pf.IsWorkspace {
				detail.ExportedFiles++
			}
			frac := 1.0
			if totalFiles > 0 {
				frac = float64(detail.CompletedFiles+detail.FailedFiles) / float64(totalFiles)
			}
			detailMu.Unlock()
			saveDetail(false)
			reportProgress(frac)
		}(pf, sem)
	}
	wg.Wait()

	if diskFull {
		markDiskFull(&detailMu, &detail, saveDetail)
		return ImportResult{}, ErrDiskFull
	}
	if fatalErr != nil {
		detailMu.Lock()
		detail.Phase = PhaseFailed
		detail.Message = fatalErr.Error()
		detailMu.Unlock()
		saveDetail(true)
		return ImportResult{}, fatalErr
	}
	if err := ctx.Err(); err != nil {
		return ImportResult{}, err
	}

	slices.SortFunc(exportedRecords, func(a, b ExportedRecord) int {
		return strings.Compare(a.RelPath, b.RelPath)
	})
	slices.SortFunc(failedRecords, func(a, b FailedConversion) int {
		return strings.Compare(a.RelPath, b.RelPath)
	})

	detailMu.Lock()
	res := ImportResult{
		TotalFiles:        len(plan.Files),
		CompletedFiles:    detail.CompletedFiles,
		ExportedFiles:     detail.ExportedFiles,
		SkippedFiles:      len(plan.Skipped),
		FailedFiles:       detail.FailedFiles,
		BytesWritten:      detail.BytesWritten,
		ReportPath:        path.Join(params.Job.RelPath, ReportName),
		Exported:          exportedRecords,
		FailedConversions: failedRecords,
		Plan:              plan,
	}
	detailMu.Unlock()

	reportText := FormatReport(res, svc.Config.Now())
	if err := fsys.Write(ctx, res.ReportPath, strings.NewReader(reportText), vfs.WriteOptions{}); err != nil {
		if storageutil.IsNoSpace(err) {
			markDiskFull(&detailMu, &detail, saveDetail)
			return res, ErrDiskFull
		}
		return res, fmt.Errorf("write %s: %w", ReportName, err)
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         res.ReportPath,
			DeviceSerial: params.Job.Serial,
		})
	}

	// Revoke token at Google and delete the local token file upon completion.
	if err := svc.RevokeAndDelete(context.WithoutCancel(ctx), params.Job.TokenID); err != nil {
		log.Printf("[gdrive] revoke/delete token after completion for job %d: %v", params.JobID, err)
	}

	detailMu.Lock()
	detail.Phase = PhaseCompleted
	detail.ReportPath = res.ReportPath
	detail.CurrentFile = ""
	detail.RateLimited = false
	detail.Message = fmt.Sprintf("Imported %d files (%d exported)", res.CompletedFiles, res.ExportedFiles)
	detailMu.Unlock()
	saveDetail(true)
	reportProgress(1)

	return res, nil
}

func markDiskFull(mu *sync.Mutex, detail *JobDetail, save func(bool)) {
	mu.Lock()
	detail.Phase = PhasePausedDiskFull
	detail.RateLimited = false
	detail.Message = ErrDiskFull.Error()
	mu.Unlock()
	save(true)
}

// FormatReport renders the human-readable Import report.txt saved in the
// destination folder.
func FormatReport(res ImportResult, finishedAt time.Time) string {
	var b strings.Builder
	fmt.Fprintf(&b, "Google Drive Import Report\n")
	fmt.Fprintf(&b, "Completed: %s\n", finishedAt.UTC().Format(time.RFC3339))
	fmt.Fprintf(&b, "\nSummary\n")
	fmt.Fprintf(&b, "  Files imported:       %d of %d\n", res.CompletedFiles, res.TotalFiles)
	fmt.Fprintf(&b, "  Workspace exported:   %d\n", res.ExportedFiles)
	fmt.Fprintf(&b, "  Types skipped:        %d\n", res.SkippedFiles)
	fmt.Fprintf(&b, "  Conversions failed:   %d\n", res.FailedFiles)
	fmt.Fprintf(&b, "  Names rewritten:      %d\n", len(res.Plan.Renames))
	fmt.Fprintf(&b, "  Shortcuts left behind:%d\n", len(res.Plan.Shortcuts))
	fmt.Fprintf(&b, "  Total bytes written:  %d\n", res.BytesWritten)
	fmt.Fprintf(&b, "  Excluded scopes:      appDataFolder, Shared with me, Shared drives\n")

	fmt.Fprintf(&b, "\nFiles exported\n")
	if len(res.Exported) == 0 {
		fmt.Fprintf(&b, "  (none)\n")
	} else {
		for _, e := range res.Exported {
			fmt.Fprintf(&b, "  - %s (%s) -> %s (%d bytes)\n", e.Name, e.SourceType, e.RelPath, e.Bytes)
		}
	}

	fmt.Fprintf(&b, "\nTypes skipped\n")
	if len(res.Plan.Skipped) == 0 {
		fmt.Fprintf(&b, "  (none)\n")
	} else {
		for _, s := range res.Plan.Skipped {
			fmt.Fprintf(&b, "  - %s [%s]: %s\n", s.Name, s.MimeType, s.Reason)
		}
	}

	fmt.Fprintf(&b, "\nConversions failed\n")
	if len(res.FailedConversions) == 0 {
		fmt.Fprintf(&b, "  (none)\n")
	} else {
		for _, f := range res.FailedConversions {
			fmt.Fprintf(&b, "  - %s (%s): %s\n", f.Name, f.RelPath, f.Reason)
		}
	}

	fmt.Fprintf(&b, "\nNames rewritten\n")
	if len(res.Plan.Renames) == 0 {
		fmt.Fprintf(&b, "  (none)\n")
	} else {
		for _, r := range res.Plan.Renames {
			fmt.Fprintf(&b, "  - %q -> %s (%s)\n", r.OriginalName, r.FinalPath, r.Reason)
		}
	}

	fmt.Fprintf(&b, "\nShortcuts left behind\n")
	if len(res.Plan.Shortcuts) == 0 {
		fmt.Fprintf(&b, "  (none)\n")
	} else {
		for _, sc := range res.Plan.Shortcuts {
			fmt.Fprintf(&b, "  - %s: %s\n", sc.Name, sc.Reason)
		}
	}

	return b.String()
}

// NewHandlerParams configures NewHandler.
type NewHandlerParams struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
	Service     *Service
}

// NewHandler builds the resumable jobutil.Handler for Kind.
// It keeps jobs resumable past three restarts/power cuts, preserves refresh
// tokens across restarts and disk-full pauses, and revokes + deletes the token
// when the job completes or is canceled by the user.
func NewHandler(params NewHandlerParams) jobutil.Handler {
	svc := params.Service
	if svc == nil {
		svc = NewService(Config{})
	}
	return jobutil.Handler{
		Resumable: true,
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode google-drive-import params: %w", err)
			}
			creator, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
				Ctx: ctx, Database: params.Database, Storage: params.Storage, UserID: jobutil.UserID(ctx),
			})
			if err != nil {
				return err
			}
			if !creator.Access.Check(job.Serial, job.RelPath, accessutil.Write).Allowed {
				return ErrDestinationForbidden
			}
			jobID := jobutil.JobID(ctx)
			_, err = RunImport(ImportParams{
				Ctx:         ctx,
				JobID:       jobID,
				Job:         job,
				Service:     svc,
				Registry:    params.Registry,
				Queries:     params.Database.Queries,
				EventBus:    params.EventBus,
				IOSemaphore: params.IOSemaphore,
				Report:      report,
			})
			if err != nil && ctx.Err() != nil {
				// Distinguish explicit user cancellation from server shutdown:
				// only revoke and delete the token if the job row is canceled.
				if row, getErr := params.Database.Queries.GetJob(context.WithoutCancel(ctx), jobID); getErr == nil &&
					jobutil.Status(row.Status) == jobutil.StatusCanceled {
					_ = svc.RevokeAndDelete(context.WithoutCancel(ctx), job.TokenID)
				}
			}
			return err
		},
		Validate: func(raw json.RawMessage) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode google-drive-import params: %w", err)
			}
			if strings.TrimSpace(job.RelPath) == "" {
				return errors.New("destination folder is empty")
			}
			if !svc.TokenStore.Exists(job.TokenID) {
				return ErrTokenMissing
			}
			return nil
		},
		RedactParams: func(raw json.RawMessage) json.RawMessage {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return raw
			}
			job.TokenID = ""
			redacted, err := json.Marshal(job)
			if err != nil {
				return raw
			}
			return redacted
		},
		OnCancel: func(ctx context.Context, jobID int64, raw json.RawMessage) {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return
			}
			if err := svc.RevokeAndDelete(ctx, job.TokenID); err != nil {
				log.Printf("[gdrive] revoke/delete token on cancel for job %d: %v", jobID, err)
			}
		},
	}
}
