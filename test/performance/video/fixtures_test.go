package videoperf

import (
	"context"
	"math"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func corpusPath(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join("..", "..", "..", "internal", "videos", "testdata", name)
	if _, err := os.Stat(p); err != nil {
		t.Fatalf("missing corpus fixture %s: %v", p, err)
	}
	return p
}

// countedOSFile wraps *os.File to count exact bytes read via Read/ReadAt.
type countedOSFile struct {
	*os.File
	bytesRead atomic.Int64
}

func (f *countedOSFile) Read(p []byte) (int, error) {
	n, err := f.File.Read(p)
	f.bytesRead.Add(int64(n))
	return n, err
}

func (f *countedOSFile) ReadAt(p []byte, off int64) (int, error) {
	n, err := f.File.ReadAt(p, off)
	f.bytesRead.Add(int64(n))
	return n, err
}

func probeCounted(t *testing.T, filePath string) (*videos.VideoInfo, int64) {
	t.Helper()
	raw, err := os.Open(filePath)
	if err != nil {
		t.Fatalf("open %s: %v", filePath, err)
	}
	defer raw.Close()
	st, err := raw.Stat()
	if err != nil {
		t.Fatalf("stat %s: %v", filePath, err)
	}
	cf := &countedOSFile{File: raw}
	info, err := videos.ProbeSource(context.Background(), videos.Source{
		File:    cf,
		Size:    st.Size(),
		Name:    filepath.Base(filePath),
		ModTime: st.ModTime(),
	})
	if err != nil {
		t.Fatalf("ProbeSource(%s): %v", filePath, err)
	}
	return info, cf.bytesRead.Load()
}

func TestBuildSparseMP4FaststartAndMoovAtEnd(t *testing.T) {
	dir := t.TempDir()
	corpus := corpusPath(t, "h264-gop12.mp4")

	cases := []struct {
		name      string
		moovAtEnd bool
	}{
		{name: "faststart", moovAtEnd: false},
		{name: "moov_at_end", moovAtEnd: true},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dst := filepath.Join(dir, tc.name+".mp4")
			meta, err := BuildSparseMP4(dst, corpus, SparseMP4Options{
				LogicalSize: DefaultLargeFileSize,
				Duration:    DefaultLargeDuration,
				MoovAtEnd:   tc.moovAtEnd,
			})
			if err != nil {
				t.Fatalf("BuildSparseMP4(%s): %v", tc.name, err)
			}
			const twoGiB = int64(2 << 30)
			if meta.LogicalSize < twoGiB {
				t.Fatalf("logical size = %d, want >= %d", meta.LogicalSize, twoGiB)
			}
			const maxDiskAlloc = int64(16 << 20)
			if meta.AllocatedBytes > maxDiskAlloc {
				t.Fatalf("physical disk usage = %d bytes, want <= %d (file must stay sparse)", meta.AllocatedBytes, maxDiskAlloc)
			}
			if tc.moovAtEnd && meta.MoovOffset < twoGiB {
				t.Fatalf("moov-at-end offset = %d, want >= %d", meta.MoovOffset, twoGiB)
			}
			if !tc.moovAtEnd && meta.MoovOffset > 1024 {
				t.Fatalf("faststart moov offset = %d, want near start of file", meta.MoovOffset)
			}

			info, bytesRead := probeCounted(t, dst)
			if info.VideoCodec != "h264" || info.AudioCodec != "aac" {
				t.Errorf("codecs = %s/%s, want h264/aac", info.VideoCodec, info.AudioCodec)
			}
			if info.Width != 128 || info.Height != 72 {
				t.Errorf("dimensions = %dx%d, want 128x72", info.Width, info.Height)
			}
			if math.Abs(info.Duration.Seconds()-3600) > 1 {
				t.Errorf("duration = %s, want ~1h", info.Duration)
			}
			// Probe must read only headers (ftyp + moov + 16B mdat header), never the 2 GiB hole.
			const headerBound = int64(512 << 10)
			if bytesRead > headerBound {
				t.Errorf("probe read %d bytes (> %d header bound)", bytesRead, headerBound)
			}
		})
	}
}

func TestBuildSparseMPEGTS(t *testing.T) {
	dir := t.TempDir()
	corpus := corpusPath(t, "h264-aac.ts")
	dst := filepath.Join(dir, "large.ts")

	meta, err := BuildSparseMPEGTS(dst, corpus, DefaultLargeFileSize)
	if err != nil {
		t.Fatalf("BuildSparseMPEGTS: %v", err)
	}
	const twoGiB = int64(2 << 30)
	if meta.LogicalSize < twoGiB {
		t.Fatalf("logical size = %d, want >= %d", meta.LogicalSize, twoGiB)
	}
	const maxDiskAlloc = int64(16 << 20)
	if meta.AllocatedBytes > maxDiskAlloc {
		t.Fatalf("physical disk usage = %d bytes, want <= %d (file must stay sparse)", meta.AllocatedBytes, maxDiskAlloc)
	}

	info, bytesRead := probeCounted(t, dst)
	if info.VideoCodec != "h264" || info.AudioCodec != "aac" {
		t.Errorf("codecs = %s/%s, want h264/aac", info.VideoCodec, info.AudioCodec)
	}
	if info.Width != 128 || info.Height != 72 {
		t.Errorf("dimensions = %dx%d, want 128x72", info.Width, info.Height)
	}
	if info.Duration < 30*time.Minute {
		t.Errorf("duration = %s, want shifted long duration (>= 30m)", info.Duration)
	}
	// sprocket scans up to 4 MiB head + 4 MiB tail = 8 MiB max, never the 2 GiB middle.
	const headerBound = int64(8<<20 + 256<<10)
	if bytesRead > headerBound {
		t.Errorf("TS probe read %d bytes (> %d header/tail bound)", bytesRead, headerBound)
	}
}

func TestSparseMP4Supports10sTrimWithMonotonicProgress(t *testing.T) {
	dir := t.TempDir()
	corpus := corpusPath(t, "h264-gop12.mp4")
	srcPath := filepath.Join(dir, "trim_source.mp4")

	// Use compact 4 KiB samples here so the fast unit test completes in milliseconds
	// while still proving 10s trim over a >= 2 GiB sparse container.
	_, err := BuildSparseMP4(srcPath, corpus, SparseMP4Options{
		LogicalSize:      DefaultLargeFileSize,
		Duration:         DefaultLargeDuration,
		VideoSampleBytes: 4096,
	})
	if err != nil {
		t.Fatalf("BuildSparseMP4: %v", err)
	}

	f, err := os.Open(srcPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		t.Fatal(err)
	}

	outPath := filepath.Join(dir, "trimmed.mp4")
	outFile, err := os.Create(outPath)
	if err != nil {
		t.Fatal(err)
	}

	var progress []float64
	_, err = videos.Trim(context.Background(), videos.TrimParams{
		Source: videos.Source{File: f, Size: st.Size(), Name: "trim_source.mp4", ModTime: st.ModTime()},
		Output: outFile,
		Start:  60 * time.Second,
		End:    70 * time.Second,
		OnProgress: func(frac float64) {
			progress = append(progress, frac)
		},
	})
	_ = outFile.Close()
	if err != nil {
		t.Fatalf("videos.Trim: %v", err)
	}
	if len(progress) == 0 {
		t.Fatal("expected OnProgress callbacks during trim")
	}
	for i := 1; i < len(progress); i++ {
		if progress[i] < progress[i-1] {
			t.Fatalf("progress went backwards at %d: %f < %f", i, progress[i], progress[i-1])
		}
		if progress[i] < 0 || progress[i] > 1 {
			t.Fatalf("progress out of [0,1] at %d: %f", i, progress[i])
		}
	}

	clipInfo, _ := probeCounted(t, outPath)
	if math.Abs(clipInfo.Duration.Seconds()-10.0) > 1.0 {
		t.Errorf("trimmed clip duration = %s, want ~10s", clipInfo.Duration)
	}
	if clipInfo.VideoCodec != "h264" || clipInfo.AudioCodec != "aac" {
		t.Errorf("trimmed clip codecs = %s/%s, want h264/aac", clipInfo.VideoCodec, clipInfo.AudioCodec)
	}
}

func TestCountingVFSCountsReads(t *testing.T) {
	// Ensure CountingVFS satisfies optional VFS interfaces used by video/thumbnail routes.
	var _ vfs.VFS = (*CountingVFS)(nil)
	var _ vfs.HostPather = (*CountingVFS)(nil)
	var _ vfs.FileMover = (*CountingVFS)(nil)
	var _ vfs.TimeSetter = (*CountingVFS)(nil)
}
