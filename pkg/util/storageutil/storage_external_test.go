package storageutil_test

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/stretchr/testify/assert"
)

func TestIsBackupPath(t *testing.T) {
	assert.True(t, storageutil.IsBackupPath("backups"))
	assert.True(t, storageutil.IsBackupPath("backups/"))
	assert.True(t, storageutil.IsBackupPath("/backups/2026-11-09 06.38/Quark (USB 90C82C65)/sample-12s.mp3"))
	assert.True(t, storageutil.IsBackupPath("./backups/run/a.jpg"))
	assert.True(t, storageutil.IsBackupPath("a/../backups/run/a.jpg"))

	assert.False(t, storageutil.IsBackupPath(""))
	assert.False(t, storageutil.IsBackupPath("."))
	assert.False(t, storageutil.IsBackupPath("backups2/a.mp3"))
	assert.False(t, storageutil.IsBackupPath("backups-old/a.mp3"))
	assert.False(t, storageutil.IsBackupPath("photos/backups/a.jpg"))
	assert.False(t, storageutil.IsBackupPath("../backups/a.jpg"))
}

func TestIsComputerBackupPath(t *testing.T) {
	assert.True(t, storageutil.IsComputerBackupPath("users/bob/Computer backup"))
	assert.True(t, storageutil.IsComputerBackupPath("/users/bob/Computer backup/"))
	assert.True(t, storageutil.IsComputerBackupPath("users/bob/Computer backup/laptop/Documents/invoice.pdf"))
	assert.True(t, storageutil.IsComputerBackupPath("./users/bob/Books/../Computer backup/laptop/a.mp3"))

	assert.False(t, storageutil.IsComputerBackupPath(""))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob"))
	assert.False(t, storageutil.IsComputerBackupPath("Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("groups/family/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob/Documents/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob/Computer backup 2/a.pdf"))
}

func TestIsTrashPath(t *testing.T) {
	assert.True(t, storageutil.IsTrashPath(".trash"))
	assert.True(t, storageutil.IsTrashPath(".trash/x"))
	assert.True(t, storageutil.IsTrashPath("./.trash/x/"))
	assert.False(t, storageutil.IsTrashPath(".trashy"))
	assert.False(t, storageutil.IsTrashPath("docs/.trash"))
}

func TestInstanceOwnerOfAGeneratedIDIsTheID(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "")
	id := storageutil.InstanceID()
	if !strings.HasPrefix(id, "inst-") || len(id) <= len("inst-") {
		t.Fatalf("InstanceID() = %q, want a generated inst-* id", id)
	}
	if got := storageutil.InstanceID(); got != id {
		t.Errorf("InstanceID() changed within one process: %q then %q", id, got)
	}
	// A generated id is already new on every start, so the owner adds nothing.
	if owner := storageutil.InstanceOwner(); owner != id {
		t.Errorf("InstanceOwner() = %q, want the generated id %q", owner, id)
	}
}

func TestInstanceOwnerOfAConfiguredIDIsNewOnEveryStart(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "")
	generated := storageutil.InstanceID()

	t.Setenv(storageutil.InstanceIDEnvVar, "pod-alpha")
	owner := storageutil.InstanceOwner()
	// The configured id leads, so a row names the instance holding it. The
	// per-process part follows, so a restart under the same id, or a second
	// process wrongly given it, is a different owner.
	nonce, ok := strings.CutPrefix(owner, "pod-alpha:")
	if !ok || nonce == "" {
		t.Fatalf("InstanceOwner() = %q, want pod-alpha:<per-process part>", owner)
	}
	if "inst-"+nonce != generated {
		t.Errorf("InstanceOwner() = %q does not end with this process's part of %q", owner, generated)
	}
	if got := storageutil.InstanceOwner(); got != owner {
		t.Errorf("InstanceOwner() changed within one process: %q then %q", owner, got)
	}
}

func TestInstanceOwnerIgnoresAnUnsafeConfiguredID(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "../escape")
	if id, owner := storageutil.InstanceID(), storageutil.InstanceOwner(); owner != id || strings.Contains(owner, "escape") {
		t.Errorf("InstanceID() = %q, InstanceOwner() = %q, want the generated id for both", id, owner)
	}
}

func TestProbeDisk_ReturnsResult(t *testing.T) {
	dir := t.TempDir()
	result := storageutil.ProbeDisk(dir)

	// On any real filesystem the probe should succeed and give a valid speed.
	if result.SpeedClass == storageutil.DiskSpeedUnknown {
		t.Errorf("expected a classified result, got DiskSpeedUnknown; seqReadMBps=%.2f", result.SeqReadMBps)
	}
	if result.SeqReadMBps <= 0 {
		t.Errorf("expected positive SeqReadMBps, got %.2f", result.SeqReadMBps)
	}
	if result.RandReadLatencyMs < 0 {
		t.Errorf("unexpected negative RandReadLatencyMs: %.2f", result.RandReadLatencyMs)
	}
}

func TestProbeDisk_ConcurrentProbesDoNotCollide(t *testing.T) {
	dir := t.TempDir()

	const workers = 6
	results := make([]storageutil.DiskProbeResult, workers)
	var wg sync.WaitGroup
	for i := range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = storageutil.ProbeDisk(dir)
		}()
	}
	wg.Wait()

	for i, r := range results {
		if r.SpeedClass == storageutil.DiskSpeedUnknown {
			t.Errorf("worker %d got DiskSpeedUnknown; concurrent probes collided", i)
		}
	}

	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("readdir: %v", err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.ProbeTempPrefix) {
			t.Errorf("probe temp file left behind: %s", e.Name())
		}
	}
}

func TestProbeDisk_InvalidDir(t *testing.T) {
	result := storageutil.ProbeDisk("/nonexistent/path/that/does/not/exist")
	// Should return unknown gracefully, not panic.
	if result.SpeedClass != storageutil.DiskSpeedUnknown {
		t.Errorf("expected DiskSpeedUnknown for invalid dir, got %q", result.SpeedClass)
	}
}

func TestInternalAndBackedUpNames(t *testing.T) {
	for _, name := range []string{
		storageutil.AvatarsDirName,
		storageutil.EmojiDirName,
		storageutil.ClientThumbnailsDirName,
		storageutil.ProbeTempPrefix + "12345",
		storageutil.WriteTempPrefix + "convert-abc.qsheet",
	} {
		if !storageutil.IsInternalName(name) {
			t.Errorf("IsInternalName(%q) = false, want true", name)
		}
	}
	for _, name := range []string{
		storageutil.OriginalsDirName,
		storageutil.AvatarsDirName,
		storageutil.EmojiDirName,
		storageutil.ClientThumbnailsDirName,
	} {
		if !storageutil.IsBackedUpInternalName(name) {
			t.Errorf("IsBackedUpInternalName(%q) = false, want true", name)
		}
	}
	if storageutil.IsBackedUpInternalName(storageutil.VersionsDirName) {
		t.Errorf("IsBackedUpInternalName(%q) = true, want false", storageutil.VersionsDirName)
	}
	if storageutil.IsInternalName(".env") {
		t.Error("IsInternalName(\".env\") = true, want false")
	}
}

func TestReapStaleWriteTemps(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	oldTime := now.Add(-25 * time.Hour)
	freshTime := now.Add(-1 * time.Hour)

	shared := t.TempDir()
	// Symlink the root to mirror shared-mount multi-instance setups.
	linkParent := t.TempDir()
	filesLink := filepath.Join(linkParent, "files")
	if err := os.Symlink(shared, filesLink); err != nil {
		t.Fatal(err)
	}

	writeAged := func(rel string, data []byte, mod time.Time) string {
		t.Helper()
		full := filepath.Join(shared, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(full, mod, mod); err != nil {
			t.Fatal(err)
		}
		return full
	}

	// Stale temps that MUST be reaped.
	staleFile := writeAged("sub/"+storageutil.WriteTempPrefix+"1234", make([]byte, 100), oldTime)
	staleConvert := writeAged(storageutil.WriteTempPrefix+"convert-abc.qsheet", make([]byte, 50), oldTime)
	staleAvatarTmp := writeAged(storageutil.AvatarsDirName+"/"+storageutil.WriteTempPrefix+"avatar-1", make([]byte, 20), oldTime)
	staleProbe := writeAged(storageutil.ProbeTempPrefix+"9999", make([]byte, 30), oldTime)

	// Stale extraction staging directory — MUST be reaped whole.
	staleExtractDir := filepath.Join(shared, storageutil.WriteTempPrefix+"extract-old")
	staleExtractChild := writeAged(storageutil.WriteTempPrefix+"extract-old/a.txt", make([]byte, 40), oldTime)
	_ = os.Chtimes(staleExtractDir, oldTime, oldTime)

	// Active extraction staging directory (old dir mtime, fresh child) — MUST be kept.
	activeExtractDir := filepath.Join(shared, storageutil.WriteTempPrefix+"extract-live")
	activeExtractChild := writeAged(storageutil.WriteTempPrefix+"extract-live/a.txt", []byte("live"), freshTime)
	_ = os.Chtimes(activeExtractDir, oldTime, oldTime)

	// Fresh temp file — MUST be kept.
	freshFile := writeAged("sub/"+storageutil.WriteTempPrefix+"fresh", []byte("in-flight"), freshTime)

	// Old normal user files and dotfiles — MUST be kept.
	userFile := writeAged("sub/notes.txt", []byte("keep"), oldTime)
	userDotfile := writeAged(".env", []byte("SECRET=1"), oldTime)

	res, err := storageutil.ReapStaleWriteTemps(context.Background(), storageutil.ReapStaleWriteTempsParams{
		Root: filesLink,
		Now:  now,
	})
	if err != nil {
		t.Fatalf("ReapStaleWriteTemps: %v", err)
	}
	if res.Removed != 5 || res.Bytes != 240 {
		t.Errorf("result = %+v, want 5 removed and 240 bytes", res)
	}

	for _, gone := range []string{staleFile, staleConvert, staleAvatarTmp, staleProbe, staleExtractDir, staleExtractChild} {
		if _, err := os.Stat(gone); !os.IsNotExist(err) {
			t.Errorf("expected stale temp %s to be removed", gone)
		}
	}
	for _, kept := range []string{activeExtractChild, freshFile, userFile, userDotfile} {
		if _, err := os.Stat(kept); err != nil {
			t.Errorf("expected %s to survive: %v", kept, err)
		}
	}
}

func TestReapStaleWriteTempsValidationAndMissingRoot(t *testing.T) {
	t.Parallel()

	for _, bad := range []string{"", ".", "rel/path", "/"} {
		if _, err := storageutil.ReapStaleWriteTemps(context.Background(), storageutil.ReapStaleWriteTempsParams{Root: bad}); err == nil {
			t.Errorf("ReapStaleWriteTemps(%q) succeeded, want error", bad)
		}
	}
	missing := filepath.Join(t.TempDir(), "does-not-exist")
	res, err := storageutil.ReapStaleWriteTemps(context.Background(), storageutil.ReapStaleWriteTempsParams{Root: missing})
	if err != nil || res.Removed != 0 {
		t.Errorf("missing root = %+v, %v; want zero and nil", res, err)
	}
}
