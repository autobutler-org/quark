package storageutil_test

import (
	"os"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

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
