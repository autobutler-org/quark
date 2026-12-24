// cspell:ignore tkhd faststart mvhd mdhd hdlr vide stbl stsd stts stss stsc stsz stco mdat avcC ftyp moov trak mdia minf

package videos

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
)

func TestCanBakeRotation(t *testing.T) {
	supported := []string{
		"testdata/h264-aac.mp4",
		"testdata/h264-aac-faststart.mp4",
		"testdata/rotate-90.mp4",
		"testdata/rotate-180.mp4",
		"testdata/rotate-270.mp4",
		"testdata/hevc-aac-8bit.mov",
		"testdata/fragmented.mp4",
		"testdata/no-audio.mp4",
	}
	for _, f := range supported {
		t.Run("supported/"+filepath.Base(f), func(t *testing.T) {
			src := openFixture(t, f)
			if !CanBakeRotation(src) {
				t.Errorf("CanBakeRotation(%s) = false, want true", f)
			}
		})
	}

	unsupported := []string{
		"testdata/h264-aac.mkv",
		"testdata/vp8-vorbis.webm",
		"testdata/h264-aac.ts",
	}
	for _, f := range unsupported {
		t.Run("unsupported/"+filepath.Base(f), func(t *testing.T) {
			src := openFixture(t, f)
			if CanBakeRotation(src) {
				t.Errorf("CanBakeRotation(%s) = true, want false", f)
			}
		})
	}
}

func TestRotateStreamQuarterTurns(t *testing.T) {
	cases := []struct {
		fixture string
		deltaCW int
		// wantCCW is ProbeSource's ffprobe-convention counterclockwise degrees.
		wantCCW int
	}{
		{"testdata/h264-aac.mp4", 90, 270},
		{"testdata/h264-aac.mp4", 180, 180},
		{"testdata/h264-aac.mp4", 270, 90},
		{"testdata/h264-aac-faststart.mp4", 90, 270},
		{"testdata/rotate-90.mp4", 90, 180},
		{"testdata/rotate-90.mp4", 270, 0},
		{"testdata/rotate-180.mp4", 180, 0},
		{"testdata/rotate-270.mp4", 90, 0},
		{"testdata/hevc-aac-8bit.mov", 90, 270},
		{"testdata/fragmented.mp4", 90, 270},
	}

	for _, tc := range cases {
		t.Run(filepath.Base(tc.fixture), func(t *testing.T) {
			src := openFixture(t, tc.fixture)
			origInfo, err := ProbeSource(context.Background(), src)
			if err != nil {
				t.Fatal(err)
			}

			outPath := filepath.Join(t.TempDir(), filepath.Base(tc.fixture))
			outFile := create(t, outPath)
			var lastProgress float64
			var progressCalls int
			err = RotateStream(context.Background(), src, outFile, tc.deltaCW, func(f float64) {
				if f < lastProgress || f > 1 {
					t.Errorf("non-monotonic or out-of-range progress: %v after %v", f, lastProgress)
				}
				lastProgress = f
				progressCalls++
			})
			if err != nil {
				t.Fatalf("RotateStream: %v", err)
			}
			if err := outFile.Close(); err != nil {
				t.Fatal(err)
			}
			if progressCalls == 0 || lastProgress != 1 {
				t.Errorf("progress calls=%d last=%v, want >0 and 1", progressCalls, lastProgress)
			}

			stat, err := os.Stat(outPath)
			if err != nil {
				t.Fatal(err)
			}
			if stat.Size() != src.Size {
				t.Fatalf("rotated size = %d, want %d (identical box sizes)", stat.Size(), src.Size)
			}

			gotInfo, err := Probe(context.Background(), outPath)
			if err != nil {
				t.Fatalf("Probe rotated: %v", err)
			}
			if gotInfo.Rotation != tc.wantCCW {
				t.Errorf("Rotation = %d, want %d", gotInfo.Rotation, tc.wantCCW)
			}
			if gotInfo.Duration != origInfo.Duration || gotInfo.Width != origInfo.Width || gotInfo.Height != origInfo.Height || gotInfo.VideoCodec != origInfo.VideoCodec || gotInfo.AudioCodec != origInfo.AudioCodec {
				t.Errorf("metadata drifted: got %+v, orig %+v", gotInfo, origInfo)
			}
		})
	}
}

func TestRotateStreamFourTurnsRestoresSHA256(t *testing.T) {
	origBytes, err := os.ReadFile("testdata/h264-aac.mp4")
	if err != nil {
		t.Fatal(err)
	}
	origSum := sha256.Sum256(origBytes)

	cur := "testdata/h264-aac.mp4"
	for i := range 4 {
		next := filepath.Join(t.TempDir(), "turn.mp4")
		src := openFixture(t, cur)
		f := create(t, next)
		if err := RotateStream(context.Background(), src, f, 90, nil); err != nil {
			t.Fatalf("turn %d: %v", i+1, err)
		}
		if err := f.Close(); err != nil {
			t.Fatal(err)
		}
		cur = next
	}

	finalBytes, err := os.ReadFile(cur)
	if err != nil {
		t.Fatal(err)
	}
	if got := sha256.Sum256(finalBytes); got != origSum {
		t.Fatalf("after 4x90° turns SHA-256 differs from original")
	}
}

func TestRotateStreamTkhdVersion1(t *testing.T) {
	// Build a minimal MP4 with a version-1 tkhd (64-bit timestamps/duration)
	// and confirm RotateStream patches the matrix at the v1 offset.
	srcPath := writeTkhdV1MP4(t)
	src := openFixture(t, srcPath)
	outPath := filepath.Join(t.TempDir(), "v1-rot.mp4")
	f := create(t, outPath)
	if err := RotateStream(context.Background(), src, f, 90, nil); err != nil {
		t.Fatalf("RotateStream v1: %v", err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	info, err := Probe(context.Background(), outPath)
	if err != nil {
		t.Fatalf("Probe v1 rotated: %v", err)
	}
	if info.Rotation != 270 {
		t.Errorf("v1 Rotation = %d, want 270", info.Rotation)
	}
}

func TestRotateStreamCanceled(t *testing.T) {
	src := openFixture(t, "testdata/h264-aac.mp4")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	err := RotateStream(ctx, src, io.Discard, 90, nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("RotateStream(canceled) = %v, want context.Canceled", err)
	}
}

func writeTkhdV1MP4(t *testing.T) string {
	t.Helper()
	// Start from writeNonBFrameMP4 and upgrade its tkhd box from v0 to v1.
	base := writeNonBFrameMP4(t, 24, 24)
	data, err := os.ReadFile(base)
	if err != nil {
		t.Fatal(err)
	}
	// Replace the tkhd v0 box (92 bytes total) with tkhd v1 (104 bytes total)
	// and adjust enclosing trak, moov, and stco chunk offset by +12.
	moovIdx := bytes.Index(data, []byte("moov")) - 4
	trakIdx := bytes.Index(data[moovIdx:], []byte("trak")) - 4 + moovIdx
	tkhdIdx := bytes.Index(data[trakIdx:], []byte("tkhd")) - 4 + trakIdx
	oldTkhdSize := int(binary.BigEndian.Uint32(data[tkhdIdx:]))
	oldBody := data[tkhdIdx+12 : tkhdIdx+oldTkhdSize] // past size(4)+type(4)+ver/flags(4)
	// v0 body: ctime(4) mtime(4) id(4) res(4) dur(4) + rest(60)
	// v1 body: ctime(8) mtime(8) id(4) res(4) dur(8) + rest(60)
	v1Body := make([]byte, 32+len(oldBody)-20)
	binary.BigEndian.PutUint32(v1Body[16:], binary.BigEndian.Uint32(oldBody[8:]))
	binary.BigEndian.PutUint64(v1Body[24:], uint64(binary.BigEndian.Uint32(oldBody[16:])))
	copy(v1Body[32:], oldBody[20:])
	newTkhd := mp4FullBox("tkhd", 1, 3, v1Body)
	delta := uint32(len(newTkhd) - oldTkhdSize)

	var out bytes.Buffer
	out.Write(data[:tkhdIdx])
	out.Write(newTkhd)
	out.Write(data[tkhdIdx+oldTkhdSize:])
	patched := out.Bytes()

	// Bump moov, trak, and stco entry by delta.
	binary.BigEndian.PutUint32(patched[moovIdx:], binary.BigEndian.Uint32(patched[moovIdx:])+delta)
	binary.BigEndian.PutUint32(patched[trakIdx:], binary.BigEndian.Uint32(patched[trakIdx:])+delta)
	stcoIdx := bytes.Index(patched[trakIdx:], []byte("stco")) - 4 + trakIdx
	stcoOff := stcoIdx + 16 // size(4)+type(4)+ver/flags(4)+count(4)
	binary.BigEndian.PutUint32(patched[stcoOff:], binary.BigEndian.Uint32(patched[stcoOff:])+delta)

	p := filepath.Join(t.TempDir(), "v1.mp4")
	if err := os.WriteFile(p, patched, 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}
