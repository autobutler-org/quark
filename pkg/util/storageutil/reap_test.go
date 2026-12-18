package storageutil_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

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
