// cspell:ignore subformat adpcm

package videos_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// wavSpec describes a WAV file wavBytes builds.
type wavSpec struct {
	format     uint16
	channels   int
	sampleRate int
	bits       int
	frames     int
	// extensible writes a 40-byte WAVE_FORMAT_EXTENSIBLE fmt chunk naming
	// format as its subformat.
	extensible bool
	// before is a chunk written ahead of fmt, as some recorders add one.
	before string
	// dataSize, when set, is the size the data chunk claims instead of its
	// own: 0 for a recorder that never wrote it back.
	dataSize *uint32
}

// voiceMemo is what the web app records (#4930): 16-bit mono PCM at 16 kHz,
// here two seconds of it.
var voiceMemo = wavSpec{format: 1, channels: 1, sampleRate: 16000, bits: 16, frames: 32000}

// wavBytes builds the WAV file spec describes. Frame i of channel c holds
// sample bytes that encode i, so a test can tell which frames a clip kept.
func wavBytes(spec wavSpec) []byte {
	blockAlign := spec.channels * spec.bits / 8
	data := make([]byte, spec.frames*blockAlign)
	for i := range spec.frames {
		for b := range blockAlign {
			data[i*blockAlign+b] = byte(i >> (8 * (b % 4)))
		}
	}
	fmtChunk := binary.LittleEndian.AppendUint16(nil, spec.format)
	if spec.extensible {
		fmtChunk = binary.LittleEndian.AppendUint16(nil, 0xFFFE)
	}
	fmtChunk = binary.LittleEndian.AppendUint16(fmtChunk, uint16(spec.channels))
	fmtChunk = binary.LittleEndian.AppendUint32(fmtChunk, uint32(spec.sampleRate))
	fmtChunk = binary.LittleEndian.AppendUint32(fmtChunk, uint32(spec.sampleRate*blockAlign))
	fmtChunk = binary.LittleEndian.AppendUint16(fmtChunk, uint16(blockAlign))
	fmtChunk = binary.LittleEndian.AppendUint16(fmtChunk, uint16(spec.bits))
	if spec.extensible {
		fmtChunk = binary.LittleEndian.AppendUint16(fmtChunk, 22)
		fmtChunk = binary.LittleEndian.AppendUint16(fmtChunk, uint16(spec.bits))
		fmtChunk = binary.LittleEndian.AppendUint32(fmtChunk, 0)
		guid := make([]byte, 16)
		binary.LittleEndian.PutUint16(guid, spec.format)
		fmtChunk = append(fmtChunk, guid...)
	}

	var body bytes.Buffer
	body.WriteString("WAVE")
	chunk := func(id string, size uint32, payload []byte) {
		body.WriteString(id)
		_ = binary.Write(&body, binary.LittleEndian, size)
		body.Write(payload)
		if len(payload)%2 == 1 {
			body.WriteByte(0)
		}
	}
	if spec.before != "" {
		chunk("LIST", uint32(len(spec.before)), []byte(spec.before))
	}
	chunk("fmt ", uint32(len(fmtChunk)), fmtChunk)
	dataSize := uint32(len(data))
	if spec.dataSize != nil {
		dataSize = *spec.dataSize
	}
	chunk("data", dataSize, data)

	var out bytes.Buffer
	out.WriteString("RIFF")
	_ = binary.Write(&out, binary.LittleEndian, uint32(body.Len()))
	out.Write(body.Bytes())
	return out.Bytes()
}

// wavSource is a Source over b named name.
func wavSource(t *testing.T, name string, b []byte) videos.Source {
	t.Helper()
	fsys := vfstest.NewMemVFS("files")
	if err := fsys.Write(context.Background(), name, bytes.NewReader(b), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	src, err := videos.OpenSource(context.Background(), videos.OpenSourceParams{FS: fsys, Path: name})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = src.Close() })
	return src
}

func TestProbeWAV(t *testing.T) {
	zero := uint32(0)
	cases := []struct {
		name      string
		spec      wavSpec
		wantCodec string
		wantDur   time.Duration
	}{
		{"a web voice memo", voiceMemo, "pcm_s16le", 2 * time.Second},
		{"stereo 8-bit", wavSpec{format: 1, channels: 2, sampleRate: 8000, bits: 8, frames: 4000}, "pcm_u8", 500 * time.Millisecond},
		{"float", wavSpec{format: 3, channels: 1, sampleRate: 48000, bits: 32, frames: 48000}, "pcm_f32le", time.Second},
		{"extensible 24-bit", wavSpec{format: 1, channels: 2, sampleRate: 44100, bits: 24, frames: 44100, extensible: true}, "pcm_s24le", time.Second},
		{"a chunk ahead of fmt", wavSpec{format: 1, channels: 1, sampleRate: 16000, bits: 16, frames: 16000, before: "odd"}, "pcm_s16le", time.Second},
		{"a data size never written back", wavSpec{format: 1, channels: 1, sampleRate: 16000, bits: 16, frames: 16000, dataSize: &zero}, "pcm_s16le", time.Second},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			info, err := videos.ProbeSource(context.Background(), wavSource(t, "memo.wav", wavBytes(c.spec)))
			if err != nil {
				t.Fatal(err)
			}
			if info.AudioCodec != c.wantCodec || info.Duration != c.wantDur || info.VideoCodec != "" {
				t.Fatalf("probe = %+v, want %s lasting %v", info, c.wantCodec, c.wantDur)
			}
		})
	}
}

func TestProbeWAVRefusals(t *testing.T) {
	memo := wavBytes(voiceMemo)
	adpcm := wavBytes(wavSpec{format: 2, channels: 1, sampleRate: 16000, bits: 4, frames: 0})
	cases := []struct {
		name   string
		file   []byte
		want   error
		reason videos.Reason
	}{
		{"not RIFF", []byte("this is a text file, not a recording"), videos.ErrNotAVideo, videos.ReasonUnsupportedFormat},
		{"headers cut short", memo[:20], videos.ErrNotAVideo, videos.ReasonUnsupportedFormat},
		{"no data chunk", memo[:36], videos.ErrNotAVideo, videos.ReasonUnsupportedFormat},
		{"compressed samples", adpcm, videos.ErrCannotTrim, videos.ReasonCannotTrim},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := videos.ProbeSource(context.Background(), wavSource(t, "memo.wav", c.file))
			if !errors.Is(err, c.want) || videos.ReasonOf(err) != c.reason {
				t.Fatalf("err = %v (reason %q), want %v (reason %q)", err, videos.ReasonOf(err), c.want, c.reason)
			}
		})
	}
}

// TestTrimWAVCutsWholeFrames checks the clip is a WAV of its own holding
// exactly the frames asked for: the header rewritten for its length, and the
// samples copied from the frame playing at the start.
func TestTrimWAVCutsWholeFrames(t *testing.T) {
	memo := wavBytes(voiceMemo)
	var clip bytes.Buffer
	result, err := videos.Trim(context.Background(), videos.TrimParams{
		Source: wavSource(t, "memo.wav", memo),
		Output: &clip,
		Start:  500 * time.Millisecond,
		End:    1500 * time.Millisecond,
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.Start != 500*time.Millisecond {
		t.Errorf("start = %v, want 500ms", result.Start)
	}
	got := clip.Bytes()
	const header = 44
	// 16 kHz mono 16-bit is 32000 bytes a second; the clip is one second
	// from frame 8000.
	if len(got) != header+32000 {
		t.Fatalf("clip is %d bytes, want %d", len(got), header+32000)
	}
	if string(got[0:4]) != "RIFF" || binary.LittleEndian.Uint32(got[4:8]) != uint32(len(got)-8) ||
		string(got[8:16]) != "WAVEfmt " || string(got[36:40]) != "data" ||
		binary.LittleEndian.Uint32(got[40:44]) != 32000 {
		t.Fatalf("clip header = % x", got[:header])
	}
	if !bytes.Equal(got[12:36], memo[12:36]) {
		t.Errorf("fmt chunk changed: % x, want % x", got[12:36], memo[12:36])
	}
	if !bytes.Equal(got[header:], memo[header+16000:header+48000]) {
		t.Error("the clip's samples are not frames 8000 to 24000 of the memo")
	}
	info, err := videos.ProbeSource(context.Background(), wavSource(t, "clip.wav", got))
	if err != nil || info.Duration != time.Second {
		t.Fatalf("clip probe = %+v, %v, want one second", info, err)
	}
}

// TestTrimWAVPadsAnOddDataChunk checks a clip of 8-bit mono, which can end on
// an odd byte, keeps the RIFF chunk padded to an even size.
func TestTrimWAVPadsAnOddDataChunk(t *testing.T) {
	var clip bytes.Buffer
	_, err := videos.Trim(context.Background(), videos.TrimParams{
		Source: wavSource(t, "beep.wav", wavBytes(wavSpec{format: 1, channels: 1, sampleRate: 1000, bits: 8, frames: 1000})),
		Output: &clip,
		Start:  0,
		End:    3 * time.Millisecond,
	})
	if err != nil {
		t.Fatal(err)
	}
	got := clip.Bytes()
	if len(got) != 44+3+1 || binary.LittleEndian.Uint32(got[40:44]) != 3 || binary.LittleEndian.Uint32(got[4:8]) != 40 {
		t.Fatalf("clip = % x, want a 3-byte data chunk and one pad byte", got)
	}
}

func TestTrimWAVStartPastEnd(t *testing.T) {
	_, err := videos.Trim(context.Background(), videos.TrimParams{
		Source: wavSource(t, "memo.wav", wavBytes(voiceMemo)),
		Output: io.Discard,
		Start:  3 * time.Second,
		End:    4 * time.Second,
	})
	if !errors.Is(err, videos.ErrStartPastEnd) {
		t.Fatalf("err = %v, want ErrStartPastEnd", err)
	}
}

// TestTrimWAVStopsWhenCanceled checks a canceled trim stops at its next
// write rather than copying the rest of the recording.
func TestTrimWAVStopsWhenCanceled(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err := videos.Trim(ctx, videos.TrimParams{
		Source: wavSource(t, "memo.wav", wavBytes(voiceMemo)),
		Output: io.Discard,
		Start:  0,
		End:    2 * time.Second,
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v, want context.Canceled", err)
	}
}

func TestTrimFileKeepsTheWAVExtension(t *testing.T) {
	fsys := vfstest.NewMemVFS("files")
	if err := fsys.Write(context.Background(), "memos/memo.wav", bytes.NewReader(wavBytes(voiceMemo)), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	var progress []float64
	result, err := videos.TrimFile(context.Background(), videos.TrimFileParams{
		FS: fsys, Path: "memos/memo.wav", Start: 250 * time.Millisecond, End: time.Hour,
		OnProgress: func(f float64) { progress = append(progress, f) },
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.Path != "memos/memo_trimmed.wav" || result.Start != 250*time.Millisecond {
		t.Fatalf("result = %+v, want memos/memo_trimmed.wav from 250ms", result)
	}
	if len(progress) == 0 || progress[len(progress)-1] != 1 {
		t.Errorf("progress = %v, want it to end at 1", progress)
	}
	clip, err := videos.OpenSource(context.Background(), videos.OpenSourceParams{FS: fsys, Path: result.Path})
	if err != nil {
		t.Fatal(err)
	}
	defer clip.Close()
	info, err := videos.ProbeSource(context.Background(), clip)
	if err != nil || info.Duration != 1750*time.Millisecond {
		t.Fatalf("clip probe = %+v, %v, want 1.75s", info, err)
	}
}
