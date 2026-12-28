package backup

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestExecResticRunner_EnsurePasswordFile(t *testing.T) {
	dataDir := t.TempDir()
	r := &ExecResticRunner{DataDir: dataDir}
	keyPath, err := r.EnsurePasswordFile()
	if err != nil {
		t.Fatalf("EnsurePasswordFile: %v", err)
	}
	info, err := os.Stat(keyPath)
	if err != nil {
		t.Fatalf("stat key file: %v", err)
	}
	if perm := info.Mode().Perm(); perm != 0o600 {
		t.Errorf("key file perm = %o, want 0600", perm)
	}
	firstBytes, err := os.ReadFile(keyPath)
	if err != nil || len(strings.TrimSpace(string(firstBytes))) != 64 {
		t.Fatalf("key content = %q (%v), want 64 hex chars", string(firstBytes), err)
	}

	// Second call reuses the exact same key.
	keyPath2, err := r.EnsurePasswordFile()
	if err != nil || keyPath2 != keyPath {
		t.Fatalf("second EnsurePasswordFile = %q, %v; want %q", keyPath2, err, keyPath)
	}
	secondBytes, _ := os.ReadFile(keyPath2)
	if string(secondBytes) != string(firstBytes) {
		t.Errorf("EnsurePasswordFile overwrote existing key")
	}

	// Environment variable override takes precedence.
	custom := filepath.Join(t.TempDir(), "custom.key")
	t.Setenv(resticPasswordFileEnv, custom)
	got, err := r.EnsurePasswordFile()
	if err != nil || got != custom {
		t.Errorf("with env override = %q, %v; want %q", got, err, custom)
	}
}

func TestExecResticRunner_MissingBinaryReturnsErrResticNotFound(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	r := &ExecResticRunner{
		DataDir:  t.TempDir(),
		lookPath: func(string) (string, error) { return "", exec.ErrNotFound },
	}
	if err := r.Init(context.Background(), target.VFS); !errors.Is(err, ErrResticNotFound) {
		t.Fatalf("Init with missing binary = %v, want ErrResticNotFound", err)
	}
}

func TestExecResticRunner_InitBackupSnapshotsCheckForget(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	src := makeSource(t, "Photos", "USB12345678", map[string]string{"a.jpg": "jpg-data"})
	dataDir := t.TempDir()

	type invocation struct {
		args []string
		env  []string
	}
	var calls []invocation
	var savedMetaTag string

	r := &ExecResticRunner{
		DataDir:  dataDir,
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run: func(_ context.Context, _ string, args []string, env []string, onLine func(string)) ([]byte, error) {
			calls = append(calls, invocation{args: slices.Clone(args), env: slices.Clone(env)})
			repoPath := ""
			for _, e := range env {
				if v, ok := strings.CutPrefix(e, "RESTIC_REPOSITORY="); ok {
					repoPath = v
				}
			}
			switch args[0] {
			case "init":
				if err := os.WriteFile(filepath.Join(repoPath, "config"), []byte(`{}`), 0o600); err != nil {
					return nil, err
				}
				return []byte(`{"id":"repo1"}`), nil
			case "backup":
				for i, a := range args {
					if a == "--tag" && i+1 < len(args) && strings.HasPrefix(args[i+1], resticTagMeta) {
						savedMetaTag = args[i+1]
					}
				}
				if onLine != nil {
					onLine(`{"message_type":"status","percent_done":0.5,"total_files":2,"files_done":1,"total_bytes":100,"bytes_done":50,"current_files":["/tmp/a.jpg"]}`)
					onLine(`{"message_type":"summary","snapshot_id":"snap0001","total_files_processed":2,"total_bytes_processed":100,"files_new":1,"files_changed":0,"files_unmodified":1,"data_added":50}`)
				}
				return nil, nil
			case "snapshots":
				payload, _ := json.Marshal([]map[string]any{
					{
						"id":       "snap0001",
						"short_id": "snap0001",
						"time":     time.Date(2026, 11, 7, 21, 57, 0, 0, time.UTC),
						"tags":     []string{resticTagQuark, resticTagRunPref + "2026-11-07 21.57", savedMetaTag},
						"summary":  map[string]any{"total_bytes_processed": 100},
					},
				})
				return payload, nil
			case "check":
				return []byte(`{"message_type":"summary","num_errors":0}`), nil
			case "forget":
				return []byte(`[]`), nil
			default:
				return nil, errors.New("unexpected subcommand: " + args[0])
			}
		},
	}

	// Empty drive with no repo config returns no runs without invoking restic.
	emptyRuns, err := r.Snapshots(context.Background(), target.VFS)
	if err != nil || len(emptyRuns) != 0 {
		t.Fatalf("Snapshots on empty repo = %+v, %v; want empty", emptyRuns, err)
	}
	if len(calls) != 0 {
		t.Fatalf("Snapshots on empty repo invoked restic %d times", len(calls))
	}

	var gotProgress []ResticProgress
	res, err := r.Backup(context.Background(), target.VFS, ResticBackupRequest{
		RunFolder:  "2026-11-07 21.57",
		Sources:    []SourceDevice{src},
		OnProgress: func(p ResticProgress) { gotProgress = append(gotProgress, p) },
	})
	if err != nil {
		t.Fatalf("Backup: %v", err)
	}
	if res.Run.SnapshotID != "snap0001" || res.TotalFiles != 2 || res.FilesCopied != 1 || res.FilesSkipped != 1 || res.BytesCopied != 50 {
		t.Errorf("Backup result = %+v", res)
	}
	if len(gotProgress) != 1 || gotProgress[0].PercentDone != 0.5 || gotProgress[0].CurrentFile != "/tmp/a.jpg" {
		t.Errorf("progress callbacks = %+v", gotProgress)
	}

	// Second Init is a no-op because config already exists.
	beforeInitCalls := len(calls)
	if err := r.Init(context.Background(), target.VFS); err != nil {
		t.Fatalf("second Init: %v", err)
	}
	if len(calls) != beforeInitCalls {
		t.Errorf("second Init should be a no-op when config exists")
	}

	// Snapshots decodes metadata tags accurately.
	runs, err := r.Snapshots(context.Background(), target.VFS)
	if err != nil || len(runs) != 1 {
		t.Fatalf("Snapshots = %+v, %v; want 1 run", runs, err)
	}
	if runs[0].Folder != "2026-11-07 21.57" || runs[0].SnapshotID != "snap0001" || runs[0].SizeBytes != 100 ||
		len(runs[0].Drives) != 1 || runs[0].Drives[0].Serial != "USB12345678" {
		t.Errorf("decoded run = %+v", runs[0])
	}

	// Check passes --read-data only when Full is true.
	checkQuick, err := r.Check(context.Background(), target.VFS, ResticCheckRequest{Run: runs[0], Full: false})
	if err != nil || checkQuick.OK != 1 || len(checkQuick.Errors) != 0 {
		t.Errorf("quick Check = %+v, %v", checkQuick, err)
	}
	if slices.Contains(calls[len(calls)-1].args, "--read-data") {
		t.Errorf("quick Check passed --read-data: %v", calls[len(calls)-1].args)
	}

	checkFull, err := r.Check(context.Background(), target.VFS, ResticCheckRequest{Run: runs[0], Full: true})
	if err != nil || checkFull.OK != 1 || len(checkFull.Errors) != 0 {
		t.Errorf("full Check = %+v, %v", checkFull, err)
	}
	if !slices.Contains(calls[len(calls)-1].args, "--read-data") {
		t.Errorf("full Check omitted --read-data: %v", calls[len(calls)-1].args)
	}

	// Forget passes --prune when requested.
	if err := r.Forget(context.Background(), target.VFS, "snap0001", true); err != nil {
		t.Fatalf("Forget: %v", err)
	}
	forgetArgs := calls[len(calls)-1].args
	if !slices.Contains(forgetArgs, "snap0001") || !slices.Contains(forgetArgs, "--prune") {
		t.Errorf("Forget args = %v, want snapshot ID and --prune", forgetArgs)
	}

	// Every call sets RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE via env.
	for _, c := range calls {
		hasRepo, hasPW := false, false
		for _, e := range c.env {
			if strings.HasPrefix(e, "RESTIC_REPOSITORY=") {
				hasRepo = true
			}
			if strings.HasPrefix(e, "RESTIC_PASSWORD_FILE=") {
				hasPW = true
			}
		}
		if !hasRepo || !hasPW {
			t.Errorf("call %v missing restic env vars: %v", c.args, c.env)
		}
	}
}

func TestExecResticRunner_RestoreFilesAndRestoreDB(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	srcHostPath := "/fake/source/drive"
	dbHostDir := "/fake/db/stage"

	r := &ExecResticRunner{
		DataDir:  t.TempDir(),
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run: func(_ context.Context, _ string, args []string, _ []string, _ func(string)) ([]byte, error) {
			if args[0] != "restore" {
				return nil, errors.New("unexpected subcommand")
			}
			var targetDir, include string
			for i, a := range args {
				if a == "--target" && i+1 < len(args) {
					targetDir = args[i+1]
				}
				if a == "--include" && i+1 < len(args) {
					include = args[i+1]
				}
			}
			switch include {
			case srcHostPath:
				p1 := filepath.Join(targetDir, srcHostPath, "docs", "keep.txt")
				p2 := filepath.Join(targetDir, srcHostPath, "docs", "restored.txt")
				_ = os.MkdirAll(filepath.Dir(p1), 0o755)
				_ = os.WriteFile(p1, []byte("from-backup"), 0o644)
				_ = os.WriteFile(p2, []byte("hello"), 0o644)
			case dbHostDir:
				dir := filepath.Join(targetDir, dbHostDir)
				_ = os.MkdirAll(dir, 0o755)
				_ = os.WriteFile(filepath.Join(dir, backupPostgresFilename), []byte("pg-bytes"), 0o600)
				_ = os.WriteFile(filepath.Join(dir, backupPostgresFilename+bindingSuffix), []byte("deadbeef"), 0o600)
			}
			return nil, nil
		},
	}

	dstFS := memWith(t, "", map[string]string{"docs/keep.txt": "live-version"})
	reg := memNamespaces(t, map[string]vfs.VFS{"": dstFS})
	run := Run{
		Folder:     "2026-11-07 21.57",
		SnapshotID: "snap0001",
		Drives:     []ManifestDrive{{Folder: builtInFolder, Serial: "", Name: "Pi", HostPath: srcHostPath}},
		DBFile:     backupPostgresFilename,
		DBHostDir:  dbHostDir,
	}

	res, err := r.RestoreFiles(context.Background(), target.VFS, ResticRestoreFilesRequest{
		Run:      run,
		Folders:  []RestoreFolder{{Folder: builtInFolder, TargetSerial: ""}},
		Registry: reg,
	})
	if err != nil {
		t.Fatalf("RestoreFiles: %v", err)
	}
	if res.FilesCopied != 1 || res.FilesKept != 1 {
		t.Errorf("RestoreFiles = %+v, want 1 copied and 1 kept", res)
	}
	assertMemContent(t, dstFS, "docs/keep.txt", "live-version")
	assertMemContent(t, dstFS, "docs/restored.txt", "hello")

	// RestoreDB extracts DB dump and .mac into destDir.
	destDir := t.TempDir()
	dbFile, err := r.RestoreDB(context.Background(), target.VFS, run, destDir)
	if err != nil || dbFile != backupPostgresFilename {
		t.Fatalf("RestoreDB = %q, %v; want %q", dbFile, err, backupPostgresFilename)
	}
	assertFileContent(t, filepath.Join(destDir, backupPostgresFilename), "pg-bytes")
	assertFileContent(t, filepath.Join(destDir, backupPostgresFilename+bindingSuffix), "deadbeef")

	// Snapshot without DB metadata returns fs.ErrNotExist.
	if _, err := r.RestoreDB(context.Background(), target.VFS, Run{SnapshotID: "snap0002"}, t.TempDir()); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("RestoreDB without DB metadata = %v, want fs.ErrNotExist", err)
	}
}

func TestFakeResticRunner_CheckDetectsMissingAndCorruptedFiles(t *testing.T) {
	t.Parallel()
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(targetSerial(t)))
	fake := NewFakeResticRunner()
	run, err := fake.SeedRun(context.Background(), drive, SeedRunParams{
		Folder: "2026-11-07 21.57",
		Files: map[string]string{
			"Built-in storage/ok.txt":      "good",
			"Built-in storage/corrupt.txt": "original",
			"Built-in storage/missing.txt": "gone",
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	putFile(t, drive, fakeDataDir+"/"+run.SnapshotID+"/Built-in storage/corrupt.txt", "tampered")
	if err := drive.Delete(context.Background(), fakeDataDir+"/"+run.SnapshotID+"/Built-in storage/missing.txt", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}

	res, err := fake.Check(context.Background(), drive, ResticCheckRequest{Run: run, Full: true})
	if err != nil {
		t.Fatalf("Check: %v", err)
	}
	if res.OK != 1 || len(res.Corrupted) != 1 || len(res.Missing) != 1 {
		t.Errorf("Check = %+v, want 1 OK, 1 corrupted, 1 missing", res)
	}
}

// A restic exclude pattern without a leading slash matches at any depth, so the
// Quark's own backups folder is excluded by its absolute path: a person's
// Documents/backups is backed up (#5149). Glob characters in the source path
// are escaped so the pattern names that path literally.
func TestExecResticRunner_BackupAnchorsBackupsExclude(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	srcDir := filepath.Join(t.TempDir(), "drive [1]*")
	if err := os.MkdirAll(srcDir, 0o755); err != nil {
		t.Fatal(err)
	}
	src := SourceDevice{Name: "Photos", Serial: "USB12345678", Files: localFS(t, srcDir)}
	srcPath, err := hostDir(context.Background(), src.Files, "")
	if err != nil {
		t.Fatal(err)
	}

	var backupArgs []string
	r := &ExecResticRunner{
		DataDir:  t.TempDir(),
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run: func(_ context.Context, _ string, args []string, _ []string, _ func(string)) ([]byte, error) {
			if args[0] == "backup" {
				backupArgs = slices.Clone(args)
			}
			return nil, nil
		},
	}
	if _, err := r.Backup(context.Background(), target.VFS, ResticBackupRequest{RunFolder: "2026-12-19 10.00", Sources: []SourceDevice{src}}); err != nil {
		t.Fatalf("Backup: %v", err)
	}

	escaped := strings.NewReplacer(`\`, `\\`, `*`, `\*`, `?`, `\?`, `[`, `\[`).Replace(srcPath)
	want := "--exclude=" + escaped + "/" + BackupsDir
	if !slices.Contains(backupArgs, want) {
		t.Errorf("backup args = %v, want %q", backupArgs, want)
	}
	if slices.Contains(backupArgs, "--exclude="+BackupsDir) {
		t.Errorf("backup args = %v, carry an unanchored backups exclude that skips nested folders", backupArgs)
	}
	// Version stores and Drive checkpoints sit beside files at any depth.
	for _, name := range []string{"--exclude=.quark-versions", "--exclude=.quark-gdrive-checkpoint.jsonl"} {
		if !slices.Contains(backupArgs, name) {
			t.Errorf("backup args = %v, want %q", backupArgs, name)
		}
	}
}

// The chat's attachment ciphertext is archived beside the files and named in
// the snapshot's metadata, so a restore knows where it is. A Quark that has
// none yet archives none.
func TestExecResticRunner_BackupArchivesChatAttachments(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	dataDir := t.TempDir()
	var backupArgs []string
	r := &ExecResticRunner{
		DataDir:  dataDir,
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run: func(_ context.Context, _ string, args []string, _ []string, _ func(string)) ([]byte, error) {
			if args[0] == "backup" {
				backupArgs = slices.Clone(args)
			}
			return nil, nil
		},
	}
	req := ResticBackupRequest{RunFolder: "2026-12-19 10.00", ChatAttachmentsDir: chatAttachmentsDir(dataDir)}
	res, err := r.Backup(context.Background(), target.VFS, req)
	if err != nil {
		t.Fatalf("Backup: %v", err)
	}
	if res.Run.ChatAttachmentsHostDir != "" || slices.Contains(backupArgs, req.ChatAttachmentsDir) {
		t.Errorf("a Quark with no attachments archived %q: %v", res.Run.ChatAttachmentsHostDir, backupArgs)
	}

	writeTestFile(t, req.ChatAttachmentsDir, "7/abcd", "ciphertext")
	res, err = r.Backup(context.Background(), target.VFS, req)
	if err != nil {
		t.Fatalf("Backup: %v", err)
	}
	if res.Run.ChatAttachmentsHostDir != req.ChatAttachmentsDir || !slices.Contains(backupArgs, req.ChatAttachmentsDir) {
		t.Errorf("run names %q and args are %v; want %q archived", res.Run.ChatAttachmentsHostDir, backupArgs, req.ChatAttachmentsDir)
	}
	meta, ok := decodeSnapshotMetaTags(backupArgs)
	if !ok || meta.ChatHostDir != req.ChatAttachmentsDir {
		t.Errorf("snapshot metadata = %+v, want it to name the attachments", meta)
	}
}

// A restore's --include takes the same patterns as --exclude, so host paths
// carrying glob characters are escaped to name exactly that path (#5158).
func TestExecResticRunner_RestoreEscapesIncludePatterns(t *testing.T) {
	t.Parallel()
	target := makeTarget(t)
	srcHostPath := `/fake/drive [1]*?\x`
	dbHostDir := `/fake/db [stage`
	escape := strings.NewReplacer(`\`, `\\`, `*`, `\*`, `?`, `\?`, `[`, `\[`).Replace

	var includes []string
	r := &ExecResticRunner{
		DataDir:  t.TempDir(),
		lookPath: func(string) (string, error) { return "/usr/bin/restic", nil },
		run: func(_ context.Context, _ string, args []string, _ []string, _ func(string)) ([]byte, error) {
			for i, a := range args {
				if a == "--include" && i+1 < len(args) {
					includes = append(includes, args[i+1])
				}
			}
			return nil, nil
		},
	}
	run := Run{
		SnapshotID: "snap0001",
		Drives:     []ManifestDrive{{Folder: builtInFolder, HostPath: srcHostPath}},
		DBFile:     backupPostgresFilename,
		DBHostDir:  dbHostDir,
	}
	// Nothing is extracted, so both restores fail after restic; only the
	// arguments matter here.
	reg := memNamespaces(t, map[string]vfs.VFS{"": memWith(t, "", nil)})
	_, _ = r.RestoreFiles(context.Background(), target.VFS, ResticRestoreFilesRequest{
		Run:      run,
		Folders:  []RestoreFolder{{Folder: builtInFolder}},
		Registry: reg,
	})
	_, _ = r.RestoreDB(context.Background(), target.VFS, run, t.TempDir())

	want := []string{escape(srcHostPath), escape(dbHostDir)}
	if !slices.Equal(includes, want) {
		t.Errorf("--include args = %q, want %q", includes, want)
	}
}

// Against the real restic binary, a folder whose name carries [, *, ? and \
// restores exactly that folder, and not a sibling the unescaped pattern would
// match (#5158).
func TestExecResticRunner_RestoreGlobPathWithRestic(t *testing.T) {
	t.Parallel()
	bin := testkit.LookTool(t, "restic", "make setup/test-tools")
	if bin == "" {
		t.Skip("restic not on PATH; skipping the real-binary restore test")
	}
	parent := t.TempDir()
	var sources []SourceDevice
	var hostPaths []string
	// `d[1]*?\x` read as a pattern matches `d1ax` but not itself.
	for i, name := range []string{`d[1]*?\x`, "d1ax"} {
		dir := filepath.Join(parent, name)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, name+".txt"), []byte(name), 0o644); err != nil {
			t.Fatal(err)
		}
		src := SourceDevice{Name: name, Serial: "USB0000000" + string(rune('0'+i)), Files: localFS(t, dir)}
		hp, err := hostDir(context.Background(), src.Files, "")
		if err != nil {
			t.Fatal(err)
		}
		sources = append(sources, src)
		hostPaths = append(hostPaths, hp)
	}

	target := makeTarget(t)
	var restored []string
	r := &ExecResticRunner{
		Binary:  bin,
		DataDir: t.TempDir(),
		run: func(ctx context.Context, bin string, args []string, env []string, onLine func(string)) ([]byte, error) {
			out, err := defaultRunCommand(ctx, bin, args, env, onLine)
			if args[0] == "restore" {
				_ = filepath.WalkDir(args[3], func(p string, d fs.DirEntry, _ error) error {
					if d != nil && !d.IsDir() {
						restored = append(restored, p)
					}
					return nil
				})
			}
			return out, err
		},
	}
	res, err := r.Backup(context.Background(), target.VFS, ResticBackupRequest{RunFolder: "2026-12-19 10.00", Sources: sources})
	if err != nil {
		t.Fatalf("Backup: %v", err)
	}
	run := Run{
		SnapshotID: res.Run.SnapshotID,
		Drives: []ManifestDrive{
			{Folder: "glob", HostPath: hostPaths[0]},
			{Folder: "sibling", HostPath: hostPaths[1]},
		},
	}
	dst := memWith(t, "", nil)
	got, err := r.RestoreFiles(context.Background(), target.VFS, ResticRestoreFilesRequest{
		Run:      run,
		Folders:  []RestoreFolder{{Folder: "glob"}},
		Registry: memNamespaces(t, map[string]vfs.VFS{"": dst}),
	})
	if err != nil {
		t.Fatalf("RestoreFiles: %v", err)
	}
	if got.FilesCopied != 1 {
		t.Errorf("RestoreFiles = %+v, want 1 copied", got)
	}
	assertMemContent(t, dst, `d[1]*?\x.txt`, `d[1]*?\x`)
	if len(restored) != 1 || !strings.HasSuffix(restored[0], filepath.Join(hostPaths[0], `d[1]*?\x.txt`)) {
		t.Errorf("restic restored %q, want only the glob folder's file", restored)
	}
}
