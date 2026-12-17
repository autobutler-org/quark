package playback

// cspell:ignore WEBVTT vobsub dvbsub wvtt

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"
)

// ErrInvalidSubtitles is returned when a container's embedded subtitle
// metadata or track data cannot be read within the reader's bounds.
var ErrInvalidSubtitles = errors.New("invalid embedded subtitles")

// ErrTrackNotFound is returned when the requested 1-based embedded subtitle
// track does not exist in the video file.
var ErrTrackNotFound = errors.New("subtitle track not found")

// ErrTrackUnavailable is returned when the requested embedded subtitle track
// cannot be extracted as text (for example, image-based PGS or VobSub).
var ErrTrackUnavailable = errors.New("subtitle track is not available as text")

// EmbeddedSubtitle describes one subtitle track stored inside a video file.
type EmbeddedSubtitle struct {
	Track           int
	Language        string
	Label           string
	Codec           string
	Default         bool
	Forced          bool
	HearingImpaired bool
	Unavailable     bool
}

// EmbeddedSubtitleReader lists and extracts subtitle tracks carried inside a
// video file.
//
// ContainerSubtitles is the implementation today: bounded pure-Go readers
// over MP4 and Matroska/WebM files in this package. It stands in for the
// track inventory sprocket does not give yet (autobutler-org/sprocket#55).
// Once sprocket exposes subtitle tracks and the pin in go.mod moves, an
// implementation over sprocket replaces ContainerSubtitles in NewRouter, and
// nothing that calls this interface changes.
type EmbeddedSubtitleReader interface {
	// ListEmbeddedSubtitles returns every subtitle track carried by the
	// video in src, size bytes long, in container order. Image-based or
	// unsupported tracks are included with Unavailable set. A file that
	// carries none, or is not a container the reader knows, gives an empty
	// list. One that cannot be read within the reader's bounds is
	// ErrInvalidSubtitles; any other error is the file failing to read.
	ListEmbeddedSubtitles(src io.ReaderAt, size int64) ([]EmbeddedSubtitle, error)

	// WriteEmbeddedSubtitle extracts 1-based track from src (size bytes
	// long) and streams it to dst as UTF-8 WebVTT without buffering the
	// video or the track. Returns ErrTrackNotFound when track is out of
	// range or the file is not a known container, ErrTrackUnavailable when
	// the track is image-based or unsupported, and ErrInvalidSubtitles when
	// container structures fail bounds checks.
	WriteEmbeddedSubtitle(ctx context.Context, dst io.Writer, src io.ReaderAt, size int64, track int) error
}

// ContainerSubtitles reads and extracts subtitle tracks stored inside MP4 and
// Matroska/WebM files with no external program: tx3g/text/wvtt tracks in MP4
// and UTF-8/ASCII/ASS/SSA/WebVTT tracks in Matroska/WebM, while listing
// image-based tracks (PGS, VobSub, DVB) as unavailable.
//
// Listing reads only container headers and track tables (bounded to
// maxEmbeddedReadBytes); extraction streams cues directly to the writer
// without buffering the video or the full subtitle stream.
type ContainerSubtitles struct{}

const (
	// maxSubtitleTracks bounds how many subtitle tracks one video may list.
	maxSubtitleTracks = 128
	// maxSubtitleLabelBytes bounds one track's title once trimmed.
	maxSubtitleLabelBytes = 256
	// maxSubtitleSamples bounds an MP4 subtitle track's sample table entries.
	maxSubtitleSamples = 100_000
	// maxSubtitleCues bounds how many WebVTT cues one extraction emits.
	maxSubtitleCues = 50_000
	// maxSubtitleSampleBytes bounds one subtitle sample or block payload.
	maxSubtitleSampleBytes = 64 << 10
	// maxSubtitleOutputBytes bounds the total WebVTT bytes written for one
	// extracted track, matching the client's 8 MiB subtitle limit.
	maxSubtitleOutputBytes = 8 << 20
	// maxSubtitleExtractReadBytes bounds total bytes read from the video
	// during one subtitle track extraction (headers plus matching blocks).
	maxSubtitleExtractReadBytes = 64 << 20
	// maxSubtitleExtractElements bounds boxes/elements visited during a full
	// movie extraction (covers multi-hour high-frame-rate Matroska files).
	maxSubtitleExtractElements = 4_000_000
	// maxSubtitleMs is the latest a subtitle cue may end (240 hours).
	maxSubtitleMs = 240 * 3600 * 1000
	// defaultCueDurationMs is used only when a Matroska block carries no
	// BlockDuration and the track declares no DefaultDuration.
	defaultCueDurationMs = 3_000
)

// ListEmbeddedSubtitles implements EmbeddedSubtitleReader.
func (ContainerSubtitles) ListEmbeddedSubtitles(src io.ReaderAt, size int64) ([]EmbeddedSubtitle, error) {
	r := newContainerReader(src, size, maxEmbeddedReadBytes, maxContainerElements, ErrInvalidSubtitles)
	kind, err := r.detectContainer()
	if err != nil || kind == containerUnknown {
		return []EmbeddedSubtitle{}, err
	}
	switch kind {
	case containerMKV:
		tracks, _, _, ok, err := r.matroskaSubtitleTracks(false)
		if err != nil || !ok {
			return []EmbeddedSubtitle{}, err
		}
		out := make([]EmbeddedSubtitle, len(tracks))
		for i, t := range tracks {
			out[i] = t.EmbeddedSubtitle
		}
		return out, nil
	case containerMP4:
		tracks, err := r.mp4SubtitleTracks()
		if err != nil {
			return nil, err
		}
		out := make([]EmbeddedSubtitle, len(tracks))
		for i, t := range tracks {
			out[i] = t.EmbeddedSubtitle
		}
		return out, nil
	default:
		return []EmbeddedSubtitle{}, nil
	}
}

// WriteEmbeddedSubtitle implements EmbeddedSubtitleReader.
func (ContainerSubtitles) WriteEmbeddedSubtitle(ctx context.Context, dst io.Writer, src io.ReaderAt, size int64, track int) error {
	if track <= 0 {
		return ErrTrackNotFound
	}
	r := newContainerReader(src, size, maxSubtitleExtractReadBytes, maxSubtitleExtractElements, ErrInvalidSubtitles)
	kind, err := r.detectContainer()
	if err != nil {
		return err
	}
	switch kind {
	case containerMKV:
		return r.matroskaExtractSubtitle(ctx, dst, track)
	case containerMP4:
		return r.mp4ExtractSubtitle(ctx, dst, track)
	default:
		return ErrTrackNotFound
	}
}

// vttWriter streams WebVTT cues to dst while enforcing maxSubtitleOutputBytes
// and maxSubtitleCues.
type vttWriter struct {
	w       *bufio.Writer
	written int64
	cues    int
	started bool
}

func newVTTWriter(dst io.Writer) *vttWriter {
	return &vttWriter{w: bufio.NewWriterSize(dst, 8<<10)}
}

func (v *vttWriter) writeHeader() error {
	if v.started {
		return nil
	}
	v.started = true
	return v.writeString("WEBVTT\n\n")
}

func (v *vttWriter) writeString(s string) error {
	if v.written+int64(len(s)) > maxSubtitleOutputBytes {
		return fmt.Errorf("%w: extracted subtitle exceeds output limit", ErrInvalidSubtitles)
	}
	n, err := v.w.WriteString(s)
	v.written += int64(n)
	return err
}

func (v *vttWriter) writeCue(startMs, endMs int64, rawText string) error {
	if !v.started {
		if err := v.writeHeader(); err != nil {
			return err
		}
	}
	if startMs < 0 || endMs <= startMs || endMs > maxSubtitleMs {
		return nil
	}
	text := cleanVTTCueText(rawText)
	if text == "" {
		return nil
	}
	if v.cues >= maxSubtitleCues {
		return fmt.Errorf("%w: too many subtitle cues", ErrInvalidSubtitles)
	}
	v.cues++
	line := formatVTTTimestamp(startMs) + " --> " + formatVTTTimestamp(endMs) + "\n" + text + "\n\n"
	return v.writeString(line)
}

func (v *vttWriter) flush() error {
	if !v.started {
		if err := v.writeHeader(); err != nil {
			return err
		}
	}
	return v.w.Flush()
}

// formatVTTTimestamp formats milliseconds as HH:MM:SS.mmm for WebVTT.
func formatVTTTimestamp(ms int64) string {
	hours := ms / 3_600_000
	ms %= 3_600_000
	minutes := ms / 60_000
	ms %= 60_000
	seconds := ms / 1_000
	millis := ms % 1_000
	return fmt.Sprintf("%02d:%02d:%02d.%03d", hours, minutes, seconds, millis)
}

// cleanVTTCueText normalizes line breaks, strips NULs, escapes inline "-->"
// sequences and collapses blank lines so a single cue never splits into two
// WebVTT blocks.
func cleanVTTCueText(raw string) string {
	s := strings.ReplaceAll(raw, "\x00", "")
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	s = strings.ReplaceAll(s, "-->", "--&gt;")
	lines := strings.Split(s, "\n")
	out := make([]string, 0, len(lines))
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return strings.Join(out, "\n")
}

// cleanAssBlockText extracts plain cue text from one Matroska ASS/SSA block
// payload (ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text),
// stripping override tags and skipping vector drawing commands.
func cleanAssBlockText(raw string, formatFields int) string {
	commas := 8
	if formatFields > 1 {
		commas = formatFields - 1
	}
	rest := raw
	for range commas {
		idx := strings.IndexByte(rest, ',')
		if idx < 0 {
			return ""
		}
		rest = rest[idx+1:]
	}
	var b strings.Builder
	b.Grow(len(rest))
	drawing := false
	for i := 0; i < len(rest); {
		if rest[i] == '{' {
			end := strings.IndexByte(rest[i:], '}')
			if end >= 0 {
				tag := rest[i+1 : i+end]
				if isAssDrawingStart(tag) {
					drawing = true
				} else if strings.Contains(tag, `\p0`) {
					drawing = false
				}
				i += end + 1
				continue
			}
		}
		if drawing {
			i++
			continue
		}
		if rest[i] == '\\' && i+1 < len(rest) {
			switch rest[i+1] {
			case 'N', 'n':
				b.WriteByte('\n')
				i += 2
				continue
			case 'h':
				b.WriteByte(' ')
				i += 2
				continue
			}
		}
		b.WriteByte(rest[i])
		i++
	}
	return b.String()
}

// isAssDrawingStart reports whether an ASS override tag enables vector drawing
// (\p1 .. \p9), whose payload is path coordinates rather than readable text.
func isAssDrawingStart(tag string) bool {
	for i := 0; i+2 < len(tag); i++ {
		if tag[i] == '\\' && tag[i+1] == 'p' && tag[i+2] >= '1' && tag[i+2] <= '9' {
			return true
		}
	}
	return false
}

// clipSubtitleLabel trims whitespace and NUL bytes and clips a track label to
// maxSubtitleLabelBytes on a valid UTF-8 rune boundary.
func clipSubtitleLabel(s string) string {
	s = strings.TrimSpace(strings.TrimRight(s, "\x00"))
	if len(s) <= maxSubtitleLabelBytes {
		return s
	}
	cut := maxSubtitleLabelBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return strings.TrimSpace(s[:cut])
}

// subtitleUnitsToMs converts units at scale ticks per second to milliseconds,
// returning false when scale is 0 or the result exceeds maxSubtitleMs.
func subtitleUnitsToMs(units, scale uint64) (int64, bool) {
	if scale == 0 || units/scale > maxSubtitleMs/1000 {
		return 0, false
	}
	ms := units/scale*1000 + units%scale*1000/scale
	return int64(ms), ms <= maxSubtitleMs
}
