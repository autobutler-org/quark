// cspell:ignore mulaw alaw ADPCM subformat

package videos

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
	"path/filepath"
	"strings"
	"time"
)

// A WAV file is a RIFF header, a "fmt " chunk saying how the samples are
// laid out, and a "data" chunk of fixed-size sample frames. Every frame is
// the same size, so a time is a byte offset and a trim is a new header in
// front of a slice of the data chunk: no decoding, and the slice is copied
// straight from the source (#4930). The web app's voice memos are WAV, since
// a browser's own recordings are streamed WebM that cannot be cut.

// wavFormat codes this package cuts: the sample formats whose frames are all
// the same size and whose byte rate is the sample rate times the frame size.
// A compressed format (ADPCM and the like) is ErrCannotTrim.
const (
	wavFormatPCM        = 0x0001
	wavFormatFloat      = 0x0003
	wavFormatALaw       = 0x0006
	wavFormatMuLaw      = 0x0007
	wavFormatExtensible = 0xFFFE
)

const (
	// wavHeaderSize is "RIFF", its size, and "WAVE".
	wavHeaderSize = 12
	// wavChunkHeaderSize is a chunk's id and size.
	wavChunkHeaderSize = 8
	// wavMaxFmtSize bounds the fmt chunk read whole: 40 bytes for the
	// extensible layout, with room for an encoder's padding. A larger one is
	// not a format this package reads.
	wavMaxFmtSize = 256
	// wavMaxChunks bounds the chunks walked before the data chunk, so a file
	// of tiny chunks cannot keep the walk going.
	wavMaxChunks = 1024
)

// wavLayout is what the headers of a WAV file say.
type wavLayout struct {
	// fmtChunk is the fmt chunk's payload, copied into a clip unchanged.
	fmtChunk []byte
	// format is the sample format: the subformat of an extensible file.
	format     uint16
	channels   int
	sampleRate int
	bits       int
	// blockAlign is the size of one sample frame, every channel's sample.
	blockAlign int64
	// dataOffset and dataSize place the data chunk's payload in the file,
	// cut to whole frames and to the bytes the file has.
	dataOffset, dataSize int64
}

// byteRate is the data bytes in one second of audio.
func (l wavLayout) byteRate() int64 { return int64(l.sampleRate) * l.blockAlign }

// duration is how long the audio plays.
func (l wavLayout) duration() time.Duration { return l.at(l.dataSize) }

// at is the time a byte offset into the data chunk plays at.
func (l wavLayout) at(offset int64) time.Duration {
	return time.Duration(float64(offset) / float64(l.byteRate()) * float64(time.Second))
}

// offset is the byte offset into the data chunk of the frame playing at t,
// or the end of the data for a t past it.
func (l wavLayout) offset(t time.Duration) int64 {
	frames := int64(t.Seconds() * float64(l.sampleRate))
	return min(max(frames, 0)*l.blockAlign, l.dataSize)
}

// codec is ffprobe's name for the sample format, as VideoInfo reports codecs.
func (l wavLayout) codec() string {
	switch l.format {
	case wavFormatPCM:
		if l.bits == 8 {
			return "pcm_u8"
		}
		return fmt.Sprintf("pcm_s%dle", l.bits)
	case wavFormatFloat:
		return fmt.Sprintf("pcm_f%dle", l.bits)
	case wavFormatALaw:
		return "pcm_alaw"
	case wavFormatMuLaw:
		return "pcm_mulaw"
	}
	return ""
}

// isWAV reports whether name is a WAV file by its extension, which is how
// every source here is routed to its container.
func isWAV(name string) bool {
	return strings.EqualFold(filepath.Ext(name), ".wav")
}

// readWAV reads the headers of the WAV file r of size bytes. A file that is
// not a RIFF WAVE, or has no fmt or data chunk, is ErrNotAVideo, and one
// whose samples are compressed is ErrCannotTrim. A failed read is that
// read's error. It reads the headers only.
func readWAV(r io.ReaderAt, size int64) (wavLayout, error) {
	var head [wavHeaderSize]byte
	if err := readFull(r, head[:], 0); err != nil {
		return wavLayout{}, err
	}
	if string(head[0:4]) != "RIFF" || string(head[8:12]) != "WAVE" {
		return wavLayout{}, fmt.Errorf("%w: not a RIFF WAVE file", ErrNotAVideo)
	}
	var layout wavLayout
	pos := int64(wavHeaderSize)
	for range wavMaxChunks {
		if pos+wavChunkHeaderSize > size {
			break
		}
		var chunk [wavChunkHeaderSize]byte
		if err := readFull(r, chunk[:], pos); err != nil {
			return wavLayout{}, err
		}
		id := string(chunk[0:4])
		chunkSize := int64(binary.LittleEndian.Uint32(chunk[4:8]))
		payload := pos + wavChunkHeaderSize
		switch id {
		case "fmt ":
			if chunkSize < 16 || chunkSize > wavMaxFmtSize || payload+chunkSize > size {
				return wavLayout{}, fmt.Errorf("%w: fmt chunk of %d bytes", ErrNotAVideo, chunkSize)
			}
			layout.fmtChunk = make([]byte, chunkSize)
			if err := readFull(r, layout.fmtChunk, payload); err != nil {
				return wavLayout{}, err
			}
		case "data":
			if layout.fmtChunk == nil {
				return wavLayout{}, fmt.Errorf("%w: data before fmt", ErrNotAVideo)
			}
			// A recorder that never went back to write the size leaves 0 or
			// 0xFFFFFFFF; either way the data runs to the end of the file.
			if chunkSize == 0 || payload+chunkSize > size {
				chunkSize = size - payload
			}
			layout.dataOffset, layout.dataSize = payload, chunkSize
			return layout.parseFmt()
		}
		// Chunks are padded to an even size.
		pos = payload + chunkSize + chunkSize%2
	}
	return wavLayout{}, fmt.Errorf("%w: no data chunk", ErrNotAVideo)
}

// parseFmt reads the sample layout out of fmtChunk, and cuts dataSize to
// whole frames.
func (l wavLayout) parseFmt() (wavLayout, error) {
	f := l.fmtChunk
	l.format = binary.LittleEndian.Uint16(f[0:2])
	l.channels = int(binary.LittleEndian.Uint16(f[2:4]))
	l.sampleRate = int(binary.LittleEndian.Uint32(f[4:8]))
	l.blockAlign = int64(binary.LittleEndian.Uint16(f[12:14]))
	l.bits = int(binary.LittleEndian.Uint16(f[14:16]))
	// An extensible file names its real format in the first two bytes of
	// its subformat GUID, 24 bytes into the chunk.
	if l.format == wavFormatExtensible && len(f) >= 26 {
		l.format = binary.LittleEndian.Uint16(f[24:26])
	}
	switch l.format {
	case wavFormatPCM, wavFormatFloat, wavFormatALaw, wavFormatMuLaw:
	default:
		return wavLayout{}, fmt.Errorf("%w: WAV sample format 0x%04x", ErrCannotTrim, l.format)
	}
	if l.channels <= 0 || l.sampleRate <= 0 || l.bits <= 0 ||
		l.blockAlign != int64(l.channels*((l.bits+7)/8)) {
		return wavLayout{}, fmt.Errorf("%w: WAV of %d channels, %d Hz, %d bits, %d-byte frames",
			ErrNotAVideo, l.channels, l.sampleRate, l.bits, l.blockAlign)
	}
	l.dataSize -= l.dataSize % l.blockAlign
	return l, nil
}

// probeWAV reports on the WAV src as ProbeSource does: its duration, sample
// format and bitrate. It has no picture, so no dimensions or framerate.
func probeWAV(src Source) (*VideoInfo, error) {
	layout, err := readWAV(src.File, src.Size)
	if err != nil {
		return nil, fmt.Errorf("probe %s: %w", src.Name, err)
	}
	return &VideoInfo{
		Duration:   layout.duration(),
		AudioCodec: layout.codec(),
		Bitrate:    layout.byteRate() * 8,
	}, nil
}

// trimWAV writes the frames of the WAV src from start up to end into w as a
// WAV file of its own: a RIFF header, src's fmt chunk unchanged, and a data
// chunk copied straight from src. It never holds more than io.Copy's buffer.
// The clip starts on the frame playing at start, which TrimResult.Start
// reports; an end past the audio keeps the rest of it.
func trimWAV(src Source, w io.Writer, start, end time.Duration) (TrimResult, error) {
	layout, err := readWAV(src.File, src.Size)
	if err != nil {
		return TrimResult{}, fmt.Errorf("trim %s: %w", src.Name, err)
	}
	from, to := layout.offset(start), layout.offset(end)
	if from >= to {
		return TrimResult{}, fmt.Errorf("%w: start %d ms, audio %d ms",
			ErrStartPastEnd, start.Milliseconds(), layout.duration().Milliseconds())
	}
	fmtSize := int64(len(layout.fmtChunk))
	length := to - from
	// Chunks are padded to an even size: 8-bit mono can end on an odd byte.
	riffSize := 4 + wavChunkHeaderSize + fmtSize + fmtSize%2 + wavChunkHeaderSize + length + length%2
	if riffSize > math.MaxUint32 {
		return TrimResult{}, fmt.Errorf("%w: a clip of %d bytes is too long for a WAV file", ErrCannotTrim, length)
	}
	header := make([]byte, 0, wavHeaderSize+2*wavChunkHeaderSize+fmtSize+1)
	header = append(header, "RIFF"...)
	header = binary.LittleEndian.AppendUint32(header, uint32(riffSize))
	header = append(header, "WAVE"...)
	header = append(header, "fmt "...)
	header = binary.LittleEndian.AppendUint32(header, uint32(fmtSize))
	header = append(header, layout.fmtChunk...)
	if fmtSize%2 == 1 {
		header = append(header, 0)
	}
	header = append(header, "data"...)
	header = binary.LittleEndian.AppendUint32(header, uint32(length))
	if _, err := w.Write(header); err != nil {
		return TrimResult{}, err
	}
	if _, err := io.Copy(w, io.NewSectionReader(src.File, layout.dataOffset+from, length)); err != nil {
		return TrimResult{}, err
	}
	if length%2 == 1 {
		if _, err := w.Write([]byte{0}); err != nil {
			return TrimResult{}, err
		}
	}
	return TrimResult{Start: layout.at(from)}, nil
}

// readFull fills p from r at off. A file that ends first is ErrNotAVideo,
// since its headers are cut short; any other failure is the read's.
func readFull(r io.ReaderAt, p []byte, off int64) error {
	n, err := r.ReadAt(p, off)
	if n == len(p) {
		return nil
	}
	if err == nil || errors.Is(err, io.EOF) {
		return fmt.Errorf("%w: headers cut short", ErrNotAVideo)
	}
	return err
}
