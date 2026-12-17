package storageutil_test

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestInstanceIDHonorsEnvAndRejectsUnsafeValues(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "pod-alpha_01.local")
	if got := storageutil.InstanceID(); got != "pod-alpha_01.local" {
		t.Fatalf("InstanceID() = %q, want pod-alpha_01.local", got)
	}

	// Unsafe path traversal or separator values fall back to the process ID.
	for _, bad := range []string{"", ".", "..", "../escape", "a/b", `a\b`} {
		t.Setenv(storageutil.InstanceIDEnvVar, bad)
		got := storageutil.InstanceID()
		if got == "" || got == bad || got == "." || got == ".." {
			t.Errorf("InstanceID() with %q = %q, want safe fallback", bad, got)
		}
	}
}

func TestClearTmpDirWipesOwnAndReapsOnlyStaleSiblings(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	oldTime := now.Add(-25 * time.Hour)
	freshTime := now.Add(-1 * time.Hour)

	dataDir := t.TempDir()
	tmpDir := filepath.Join(dataDir, "tmp")

	// 1. This instance's own tmp/<self> is wiped unconditionally, even when fresh.
	selfFile := filepath.Join(tmpDir, "inst-a", "upload-sessions", "upload-1.part")
	if err := os.MkdirAll(filepath.Dir(selfFile), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(selfFile, make([]byte, 1000), 0o600); err != nil {
		t.Fatal(err)
	}

	// 2. Sibling tmp/<other-active> has an old root dir mtime (>24h), but an
	// active file inside modified 1h ago — must NOT be wiped.
	activeSiblingDir := filepath.Join(tmpDir, "inst-active")
	activeSiblingFile := filepath.Join(activeSiblingDir, "transcode-jobs", "transcode-1.mp4")
	if err := os.MkdirAll(filepath.Dir(activeSiblingFile), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(activeSiblingFile, []byte("live"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(activeSiblingFile, freshTime, freshTime); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(filepath.Dir(activeSiblingFile), oldTime, oldTime); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(activeSiblingDir, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}

	// 3. Sibling tmp/<other-stale> has every file and dir older than 24h — MUST be reaped.
	staleSiblingDir := filepath.Join(tmpDir, "inst-dead")
	staleSiblingFile := filepath.Join(staleSiblingDir, "upload-sessions", "upload-old.part")
	if err := os.MkdirAll(filepath.Dir(staleSiblingFile), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(staleSiblingFile, make([]byte, 24), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(staleSiblingFile, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(filepath.Dir(staleSiblingFile), oldTime, oldTime); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(staleSiblingDir, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}

	// 4. Legacy top-level file older than 24h — MUST be reaped.
	legacyOld := filepath.Join(tmpDir, "legacy-old.part")
	if err := os.WriteFile(legacyOld, make([]byte, 16), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(legacyOld, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}

	// 5. Legacy top-level file younger than 24h — MUST be preserved.
	legacyFresh := filepath.Join(tmpDir, "legacy-fresh.part")
	if err := os.WriteFile(legacyFresh, []byte("fresh"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(legacyFresh, freshTime, freshTime); err != nil {
		t.Fatal(err)
	}

	// 6. A sibling of tmp is not tmp's to clear.
	keep := filepath.Join(dataDir, "files", "keep.txt")
	if err := os.MkdirAll(filepath.Dir(keep), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keep, []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}

	result, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{
		DataDir:    dataDir,
		InstanceID: "inst-a",
		Now:        now,
	})
	if err != nil {
		t.Fatalf("ClearTmpDir: %v", err)
	}
	if result.Removed != 3 || result.Bytes != 1040 {
		t.Errorf("result = %+v, want 3 entries and 1040 bytes", result)
	}
	if _, err := os.Stat(filepath.Join(tmpDir, "inst-a")); !os.IsNotExist(err) {
		t.Error("own instance tmp dir was not removed")
	}
	if _, err := os.Stat(staleSiblingDir); !os.IsNotExist(err) {
		t.Error("stale sibling tmp dir was not reaped")
	}
	if _, err := os.Stat(legacyOld); !os.IsNotExist(err) {
		t.Error("stale legacy entry was not reaped")
	}
	if _, err := os.Stat(activeSiblingFile); err != nil {
		t.Errorf("active sibling's staged file was wiped: %v", err)
	}
	if _, err := os.Stat(legacyFresh); err != nil {
		t.Errorf("fresh legacy entry was wiped: %v", err)
	}
	if _, err := os.Stat(keep); err != nil {
		t.Errorf("a file outside tmp was touched: %v", err)
	}
}

func TestClearTmpDirShutdownAndKeepSelfModes(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	oldTime := now.Add(-48 * time.Hour)
	dataDir := t.TempDir()
	tmpDir := filepath.Join(dataDir, "tmp")

	selfFile := filepath.Join(tmpDir, "inst-a", "part")
	staleSibling := filepath.Join(tmpDir, "inst-old", "part")
	for _, p := range []string{selfFile, staleSibling} {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte("data"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	_ = os.Chtimes(staleSibling, oldTime, oldTime)
	_ = os.Chtimes(filepath.Dir(staleSibling), oldTime, oldTime)

	// Shutdown mode (StaleTTL < 0) removes only own instance dir, leaving even stale siblings alone.
	res, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{
		DataDir:    dataDir,
		InstanceID: "inst-a",
		StaleTTL:   -1,
		Now:        now,
	})
	if err != nil {
		t.Fatalf("shutdown ClearTmpDir: %v", err)
	}
	if res.Removed != 1 {
		t.Errorf("shutdown Removed = %d, want 1", res.Removed)
	}
	if _, err := os.Stat(staleSibling); err != nil {
		t.Errorf("shutdown mode touched sibling: %v", err)
	}

	// Re-create self and run KeepSelf mode (periodic sibling reap).
	if err := os.MkdirAll(filepath.Dir(selfFile), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(selfFile, []byte("live"), 0o600); err != nil {
		t.Fatal(err)
	}
	_ = os.Chtimes(selfFile, oldTime, oldTime)
	_ = os.Chtimes(filepath.Dir(selfFile), oldTime, oldTime)

	res, err = storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{
		DataDir:    dataDir,
		InstanceID: "inst-a",
		KeepSelf:   true,
		Now:        now,
	})
	if err != nil {
		t.Fatalf("KeepSelf ClearTmpDir: %v", err)
	}
	if res.Removed != 1 {
		t.Errorf("KeepSelf Removed = %d, want 1", res.Removed)
	}
	if _, err := os.Stat(selfFile); err != nil {
		t.Errorf("KeepSelf removed own instance dir: %v", err)
	}
	if _, err := os.Stat(staleSibling); !os.IsNotExist(err) {
		t.Error("KeepSelf did not reap stale sibling")
	}
}

func TestClearTmpDirWithoutATmpDirIsANoOp(t *testing.T) {
	t.Parallel()

	result, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{DataDir: t.TempDir()})
	if err != nil || result.Removed != 0 {
		t.Errorf("ClearTmpDir = %+v, %v; want nothing removed and no error", result, err)
	}
}

// A data dir that is unset, relative or the filesystem root would point the
// wipe at a tmp dir that is not Quark's — /tmp, or one under the working dir.
func TestClearTmpDirRefusesADataDirThatIsNotQuarks(t *testing.T) {
	t.Parallel()

	for _, dataDir := range []string{"", ".", "data", "/", "//"} {
		if _, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{DataDir: dataDir}); err == nil {
			t.Errorf("ClearTmpDir(%q) succeeded, want a refusal", dataDir)
		}
	}
}

// A tmp that is a symlink would have the wipe follow it somewhere else.
func TestClearTmpDirRefusesASymlinkedTmp(t *testing.T) {
	t.Parallel()

	dataDir := t.TempDir()
	elsewhere := t.TempDir()
	precious := filepath.Join(elsewhere, "precious.txt")
	if err := os.WriteFile(precious, []byte("keep"), 0o644); err != nil {
		t.Fatalf("seed: %v", err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(dataDir, "tmp")); err != nil {
		t.Fatalf("symlink: %v", err)
	}

	if _, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{DataDir: dataDir}); err == nil {
		t.Error("ClearTmpDir followed a symlinked tmp dir")
	}
	if _, err := os.Stat(precious); err != nil {
		t.Errorf("the symlink target was emptied: %v", err)
	}
}
