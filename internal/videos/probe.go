// cspell:ignore apco apcs apcn apch prores sowt ulaw mulaw alaw

// Package videos owns video probing, keyframes, trimming, transcoding, and HTTP routes.
package videos

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/sprocket/pkg/sprocket"
	"image"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// VideoInfo is what Probe reports about a video file.
type VideoInfo struct {
	Duration time.Duration
	Width    int
	Height   int
	// VideoCodec and AudioCodec use ffprobe's names ("h264", "ac3", "flac"),
	// which is what the API has always returned.
	VideoCodec string
	AudioCodec string
	Bitrate    int64
	Framerate  float64
	// Rotation is in degrees (0, 90, 180, 270) counterclockwise, ffprobe's
	// display-matrix convention: a phone's portrait video reports 270.
	Rotation int
}

// Format is a video container Remux writes, named by its file extension
// without the dot, such as "mp4" or "mkv".
type Format string

var (
	// ErrCannotTrim is returned by Trim for a source it cannot cut on the
	// device: an MPEG-TS file, or a fragmented MP4.
	ErrCannotTrim = errors.New("this video's container can't be trimmed")
	// ErrFragmented is returned by Trim, beside ErrCannotTrim, for an MP4 or
	// MOV written in fragments, which sprocket does not cut.
	ErrFragmented = errors.New("this video is fragmented")
	// ErrNotAVideo is returned for a file that does not parse as a video.
	ErrNotAVideo = errors.New("not a readable video")
	// ErrStartPastEnd is returned by TrimFile for a start at or past the end of
	// the video.
	ErrStartPastEnd = errors.New("start is at or past the end of the video")
	// ErrNoFreeName is returned by PlaceUnderFreeName when every name it tried
	// was taken.
	ErrNoFreeName = errors.New("no free name for the new file")
	// ErrCannotConvert is returned by Remux for a source it cannot write into
	// the format asked for: a codec the format cannot hold, or a source the
	// device cannot write from, such as a fragmented MP4. sprocket's reason
	// follows it in the message.
	ErrCannotConvert = errors.New("this video can't be converted")
)

// ErrNoDecoder is returned by Keyframe for a video whose codec the device has
// no decoder for, which is every one but AV1 and VP8, and for a frame over the
// decoder's size cap. The file is fine; the device just cannot picture it.
var ErrNoDecoder = errors.New("this video's codec can't be decoded on the device")

// Reason is why a video the user has can't be read or cut, as a code a
// client turns into its own sentence. ReasonOf is the one place an error
// becomes a Reason, so every handler that refuses a video names the same
// cause for it (#3423).
type Reason string

const (
	// ReasonNone is an error that is not about the file: a failed read, a
	// canceled request.
	ReasonNone Reason = ""
	// ReasonUnsupportedFormat is a file the device does not read as a video:
	// a container it does not parse, or not a video at all.
	ReasonUnsupportedFormat Reason = "unsupported_format"
	// ReasonDamaged is a video whose headers are malformed or cut short.
	ReasonDamaged Reason = "damaged"
	// ReasonFragmented is an MP4 or MOV written in fragments, which can't be
	// trimmed.
	ReasonFragmented Reason = "fragmented"
	// ReasonCannotTrim is a video in a container Trim does not cut, such as
	// MPEG-TS, or whose codecs don't fit the clip's container.
	ReasonCannotTrim Reason = "cannot_trim"
)

// ReasonOf names the cause of err, an error from this package, or
// ReasonNone when err is not about the file itself.
func ReasonOf(err error) Reason {
	switch {
	case err == nil:
		return ReasonNone
	case errors.Is(err, sprocket.ErrCorrupt):
		return ReasonDamaged
	case errors.Is(err, ErrFragmented):
		return ReasonFragmented
	case errors.Is(err, ErrCannotTrim):
		return ReasonCannotTrim
	case errors.Is(err, ErrNotAVideo):
		return ReasonUnsupportedFormat
	}
	return ReasonNone
}

// Formats returns every Format Remux writes, in the order clients list them.
func Formats() []Format {
	formats := make([]Format, 0, len(formatSpecs))
	for _, spec := range formatSpecs {
		formats = append(formats, Format(spec.container))
	}
	return formats
}

// Valid reports whether f is a Format Remux writes.
func (f Format) Valid() bool {
	_, ok := lookupFormat(f)
	return ok
}

// Label is f's display name, such as "MP4" or "WebM", and "" for a Format
// that is not Valid.
func (f Format) Label() string {
	spec, _ := lookupFormat(f)
	return spec.label
}

// Source is a video to read: its bytes, read at any offset, its size, and its
// name, whose extension names its container. OpenSource opens one in a VFS
// namespace; a test or a caller holding a host file builds one from an
// *os.File.
type Source struct {
	File    vfs.File
	Size    int64
	Name    string
	ModTime time.Time
}

// Close closes the Source's file.
func (s Source) Close() error {
	return s.File.Close()
}

// OpenSourceParams names a video in a namespace.
type OpenSourceParams struct {
	FS   vfs.VFS
	Path string
}

// OpenSource opens the video at Path in FS. Its errors are the VFS's: a missing
// path is vfs.ErrNotFound, one escaping the namespace vfs.ErrPermissionDenied,
// and a folder vfs.ErrIsDirectory. The caller closes the Source.
func OpenSource(ctx context.Context, params OpenSourceParams) (Source, error) {
	info, err := params.FS.Stat(ctx, params.Path)
	if err != nil {
		return Source{}, err
	}
	if info.IsDir {
		return Source{}, vfs.ErrIsDirectory
	}
	f, err := params.FS.Open(ctx, params.Path)
	if err != nil {
		return Source{}, err
	}
	return Source{File: f, Size: info.Size, Name: path.Base(info.Path), ModTime: info.ModTime}, nil
}

// Probe reports on the video at the host path filePath, as ProbeSource does.
// It is for the thumbnail generator, which holds a host path as Keyframe
// does; everything reading a user's video opens it with OpenSource and calls
// ProbeSource.
func Probe(ctx context.Context, filePath string) (*VideoInfo, error) {
	f, err := os.Open(filePath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	stat, err := f.Stat()
	if err != nil {
		return nil, err
	}
	return ProbeSource(ctx, Source{File: f, Size: stat.Size(), Name: filepath.Base(filePath), ModTime: stat.ModTime()})
}

// ProbeSource reports the duration, dimensions, codecs, bitrate, framerate,
// and rotation of src. It reads headers only. ctx is accepted for the callers'
// sake; a probe costs a few reads and cannot be interrupted. A file that does
// not parse as a video is ErrNotAVideo. A WAV recording, which sprocket does
// not read, reports its duration, sample format and bitrate (#4930).
func ProbeSource(_ context.Context, src Source) (*VideoInfo, error) {
	if isWAV(src.Name) {
		return probeWAV(src)
	}
	info, err := probe(src)
	if err != nil {
		return nil, err
	}
	return &VideoInfo{
		Duration:   info.Duration,
		Width:      info.Width,
		Height:     info.Height,
		VideoCodec: ffprobeCodecName(info.VideoCodec),
		AudioCodec: ffprobeCodecName(info.AudioCodec),
		Bitrate:    int64(info.Bitrate),
		Framerate:  info.FrameRate,
		Rotation:   counterclockwise(info.Rotation),
	}, nil
}

// Targets returns the Formats src can be remuxed into, in Formats order,
// leaving out its own format, which would only copy the file. A format is
// offered when sprocket.CanRemux allows it for the codecs and the container
// family, and a dry run of Remux then gets as far as writing the first byte.
// CanRemux speaks for the first video and audio codec alone, so the dry run is
// what refuses a fragmented MP4, another track the format cannot hold, or a
// laced Matroska block in the first cluster, ahead of a job that would fail.
// A file that does not parse as a video is ErrNotAVideo, and one that could
// not be read is that read's error.
func Targets(src Source) ([]Format, error) {
	targets, _, err := targetsWithInfo(src)
	return targets, err
}

func targetsWithInfo(src Source) ([]Format, sprocket.Info, error) {
	info, err := probe(src)
	if err != nil {
		return nil, sprocket.Info{}, err
	}
	own := formatOf(src.Name)
	targets := []Format{}
	for _, spec := range formatSpecs {
		if Format(spec.container) == own || !sprocket.CanRemux(info, spec.container) {
			continue
		}
		ok, err := writable(src, spec.container)
		if err != nil {
			return nil, sprocket.Info{}, err
		}
		if ok {
			targets = append(targets, Format(spec.container))
		}
	}
	return targets, info, nil
}

// TrimFormat is the Format Trim writes the source at path into: its own when
// Remux writes it, and MP4 otherwise.
func TrimFormat(path string) Format {
	if own := formatOf(path); own.Valid() {
		return own
	}
	return "mp4"
}

// TrimParams describes one Trim.
type TrimParams struct {
	Source Source
	// Output receives the clip. A failed trim may have written part of one,
	// so it goes somewhere nothing lists until it is complete: VFS.Write's
	// atomic write, which TrimFile uses.
	Output     io.Writer
	Start, End time.Duration
	// OnProgress, when non-nil, is called with the fraction of the source
	// written so far, in [0, 1], from the goroutine running Trim.
	OnProgress func(fraction float64)
}

// TrimResult is what a Trim produced.
type TrimResult struct {
	// Start is where the output is shown from on the source's timeline. It is
	// the requested start, with the frames back to the keyframe before it kept
	// but hidden, except where sprocket has nothing to hide them behind or
	// nothing to hide: a TS output, which shows them and reports the keyframe,
	// or a start before the first keyframe or past the last video frame, which
	// takes that keyframe.
	Start time.Duration
}

// Trim copies [Start, End) of Source into Output, in TrimFormat of its name,
// without re-encoding. It stops with ctx's error when ctx is done. The result
// reports where the output is shown from. A source it cannot cut returns
// ErrCannotTrim, and a fragmented one ErrFragmented as well. A WAV recording
// is cut by its samples into a WAV clip, with trimWAV (#4930).
func Trim(ctx context.Context, params TrimParams) (TrimResult, error) {
	src := params.Source
	w := &progressWriter{ctx: ctx, w: params.Output, total: src.Size, onProgress: params.OnProgress}
	if isWAV(src.Name) {
		return trimWAV(src, w, params.Start, params.End)
	}
	start, err := sprocket.Trim(src.File, src.Size, w, sprocket.Container(TrimFormat(src.Name)), params.Start, params.End)
	if errors.Is(err, sprocket.ErrUnsupportedContainer) && isFragmented(src) {
		return TrimResult{}, fmt.Errorf("%w: %w: %w", ErrCannotTrim, ErrFragmented, err)
	}
	if errors.Is(err, sprocket.ErrUnsupportedContainer) || errors.Is(err, sprocket.ErrIncompatible) {
		return TrimResult{}, fmt.Errorf("%w: %w", ErrCannotTrim, err)
	}
	if err != nil {
		return TrimResult{}, err
	}
	return TrimResult{Start: start}, nil
}

// TrimFileParams describes a trim of a video in a namespace into a new file
// beside it.
type TrimFileParams struct {
	FS vfs.VFS
	// Path is the source video's path in FS.
	Path string
	// Start must fall before the end of the video. An End at or past it keeps
	// the rest of the video.
	Start, End time.Duration
	// OnProgress, when non-nil, is called with how far through the clip the
	// write has got, in [0, 1], from the goroutine running the trim. It
	// estimates the clip's size as its share of the video's duration.
	OnProgress func(fraction float64)
}

// TrimFileResult is the clip a TrimFile wrote.
type TrimFileResult struct {
	// Path is the clip's path in FS.
	Path string
	// Start is TrimResult.Start.
	Start time.Duration
}

// TrimFile trims the video at Path into "<stem>_trimmed.<TrimFormat>" beside
// it, or the first numbered name after that nothing has. The clip is written
// through FS.Write, so it never exists under its name until it is whole, and
// with IfNoneMatch "*", so it never replaces a file. Besides OpenSource's
// errors it returns ErrNotAVideo, ErrStartPastEnd, ErrCannotTrim, and
// ErrNoFreeName.
func TrimFile(ctx context.Context, params TrimFileParams) (TrimFileResult, error) {
	src, err := OpenSource(ctx, OpenSourceParams{FS: params.FS, Path: params.Path})
	if err != nil {
		return TrimFileResult{}, err
	}
	defer src.Close()
	info, err := ProbeSource(ctx, src)
	if err != nil {
		return TrimFileResult{}, err
	}
	// The client picks End from its player's duration, which is not this
	// probe's and can land a millisecond past it.
	if params.Start >= info.Duration {
		return TrimFileResult{}, fmt.Errorf("%w: start %d ms, video %d ms",
			ErrStartPastEnd, params.Start.Milliseconds(), info.Duration.Milliseconds())
	}
	end := min(params.End, info.Duration)
	onProgress := params.OnProgress
	if onProgress != nil {
		// The trim reports bytes written against the whole source, and the
		// clip is about its share of it.
		share := float64(end-params.Start) / float64(info.Duration)
		onProgress = func(f float64) { params.OnProgress(min(f/share, 1)) }
	}

	var result TrimResult
	out, err := PlaceUnderFreeName(PlaceUnderFreeNameParams{
		Dir:  path.Dir(cleanPath(params.Path)),
		Name: trimmedName(src.Name),
		Place: func(p string) error {
			result, err = writeTrim(ctx, params.FS, p, TrimParams{Source: src, Start: params.Start, End: end, OnProgress: onProgress})
			return err
		},
	})
	if err != nil {
		return TrimFileResult{}, err
	}
	return TrimFileResult{Path: out, Start: result.Start}, nil
}

// RemuxParams describes one Remux.
type RemuxParams struct {
	// Source is the video to read.
	Source Source
	// Output receives the result. A failed remux may have written part of
	// one, so it goes somewhere nothing lists until it is complete.
	Output io.Writer
	Format Format
	// OnProgress, when non-nil, is called with the fraction of the source
	// written so far, in [0, 1], from the goroutine running Remux.
	OnProgress func(fraction float64)
}

// Remux copies Source's video and audio streams into Output as Format without
// re-encoding them. It stops with ctx's error when ctx is done. A source
// Format cannot hold, or one the device cannot write from, is ErrCannotConvert
// with sprocket's reason; Targets names the formats that fit.
func Remux(ctx context.Context, params RemuxParams) error {
	if !params.Format.Valid() {
		return fmt.Errorf("unknown remux format %q", params.Format)
	}
	src := params.Source
	w := &progressWriter{ctx: ctx, w: params.Output, total: src.Size, onProgress: params.OnProgress}
	err := sprocket.Remux(src.File, src.Size, w, sprocket.Container(params.Format))
	if errors.Is(err, sprocket.ErrUnsupportedContainer) || errors.Is(err, sprocket.ErrIncompatible) {
		return fmt.Errorf("%w to %s: %w", ErrCannotConvert, params.Format.Label(), err)
	}
	return err
}

// PlaceUnderFreeNameParams describes a new file landing in a folder.
type PlaceUnderFreeNameParams struct {
	// Dir is the folder's path in the namespace.
	Dir string
	// Name is the name the file would like: "clip.mp4".
	Name string
	// Place puts the file at a path, answering vfs.ErrConflict when something
	// is already there. It is called again for every name it is refused.
	Place func(path string) error
}

// PlaceUnderFreeName lands a new file under Name in Dir, or under the first of
// Name's numbered names ("clip_(1).mp4", "clip_(2).mp4", ...) that Place does
// not refuse with vfs.ErrConflict, and returns the path it landed at. The
// name is never checked ahead of Place, so a file appearing at it at any
// moment costs one more attempt rather than an overwrite. After
// maxFreeNameAttempts refusals it gives up with ErrNoFreeName.
func PlaceUnderFreeName(params PlaceUnderFreeNameParams) (string, error) {
	for n := range maxFreeNameAttempts {
		p := path.Join(params.Dir, storageutil.NumberedName(params.Name, n))
		err := params.Place(p)
		if !errors.Is(err, vfs.ErrConflict) {
			return p, err
		}
	}
	return "", fmt.Errorf("%w: %s", ErrNoFreeName, params.Name)
}

// KeyframeParams describes one Keyframe.
type KeyframeParams struct {
	// Source is the video to read.
	Source string
	// At is the time the keyframe is taken nearest to.
	At time.Duration
	// MaxDimension caps the longer side of the decoded frame in pixels.
	// Zero leaves the frame at its own size, and a frame already inside the
	// cap is left alone.
	MaxDimension int
}

// KeyframeResult is what a Keyframe decoded.

// Image is the keyframe the way up a player shows it: the rotation an MP4
// track carries is already applied. MaxDimension on the request caps its
// longer side; zero leaves it at its own size.

// Keyframe decodes the keyframe of Source nearest At, without running
// anything outside the process. It reads that one sample rather than the
// file, and holds one decoded frame. MaxDimension caps the longer side of
// that frame; zero leaves it at its own size. A time past the end takes the
// last keyframe. A codec with no decoder returns ErrNoDecoder.
func Keyframe(params KeyframeParams) (image.Image,

	error) {
	src, err := os.Open(params.Source)
	if err != nil {
		return nil, err
	}
	defer src.Close()
	stat, err := src.Stat()
	if err != nil {
		return nil, err
	}
	frame, err := sprocket.Thumbnail(src, stat.Size(), params.At, sprocket.ThumbnailOptions{
		MaxDimension: params.MaxDimension,
	})
	if errors.Is(err, sprocket.ErrUnsupportedCodec) {
		return nil, fmt.Errorf("%w: %w", ErrNoDecoder, err)
	}
	if err != nil {
		return nil, fmt.Errorf("keyframe of %s: %w", filepath.Base(params.Source), err)
	}
	return frame.Image, nil
}

// maxFreeNameAttempts bounds how many names PlaceUnderFreeName tries. Each
// taken name costs one attempt, since nothing checks a name ahead of writing
// it.
const maxFreeNameAttempts = 1000

// formatSpec is one Format: the sprocket container it names and its display
// label.
type formatSpec struct {
	container sprocket.Container
	label     string
}

// formatSpecs is the one table of formats Remux writes, and so the one the
// formats endpoint, the transcode job, and Trim read. Its order is the order
// clients list them. A container sprocket learns to write is one line here.
var formatSpecs = []formatSpec{
	{container: sprocket.MP4, label: "MP4"},
	{container: sprocket.MOV, label: "MOV"},
	{container: sprocket.MKV, label: "MKV"},
	{container: sprocket.WebM, label: "WebM"},
	{container: sprocket.M4V, label: "M4V"},
	{container: sprocket.ThreeGP, label: "3GP"},
	{container: sprocket.ThreeG2, label: "3G2"},
	{container: sprocket.TS, label: "TS"},
}

// ffprobeCodecNames maps the sprocket codec names that differ from ffprobe's
// to ffprobe's, which the metadata endpoint has always returned. sprocket
// reports a codec off its short list by its four-character sample entry code:
// each ProRes profile has its own, and so does each fixed-endian PCM.
var ffprobeCodecNames = map[string]string{
	"ac-3": "ac3",
	"ec-3": "eac3",
	"fLaC": "flac",
	"samr": "amr_nb",
	"sawb": "amr_wb",
	"apco": "prores",
	"apcs": "prores",
	"apcn": "prores",
	"apch": "prores",
	"ap4h": "prores",
	"ap4x": "prores",
	"sowt": "pcm_s16le",
	"twos": "pcm_s16be",
	"ulaw": "pcm_mulaw",
	"alaw": "pcm_alaw",
}

// progressWriter is the output of a Trim or Remux. It stops the write once
// ctx is done, since sprocket takes no context, and reports how far through
// the source the output has got: a remux writes about as many bytes as it
// reads.
type progressWriter struct {
	ctx        context.Context
	w          io.Writer
	total      int64
	written    int64
	onProgress func(float64)
}

func (p *progressWriter) Write(b []byte) (int, error) {
	if err := p.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := p.w.Write(b)
	p.written += int64(n)
	if p.onProgress != nil && p.total > 0 {
		p.onProgress(min(float64(p.written)/float64(p.total), 1))
	}
	return n, err
}

// errDryRunDone is what dryRunWriter answers the first write with: sprocket
// got as far as writing, so it accepts the source for that format.
var errDryRunDone = errors.New("dry run reached the first write")

// dryRunWriter is the output of writable's Remux. It refuses the first write,
// which stops the remux once sprocket has checked the source and before it
// copies any payload.
type dryRunWriter struct{}

func (dryRunWriter) Write([]byte) (int, error) {
	return 0, errDryRunDone
}

// readRecorder is a source file that remembers the first read of it that
// failed, other than at the end. sprocket reports a read that failed while it
// sniffed the container as ErrUnsupportedContainer, which would tell the user
// a file the disk could not read is not a video (#3427).
type readRecorder struct {
	vfs.File
	err error
}

func (r *readRecorder) Read(p []byte) (int, error) {
	n, err := r.File.Read(p)
	r.record(err)
	return n, err
}

func (r *readRecorder) ReadAt(p []byte, off int64) (int, error) {
	n, err := r.File.ReadAt(p, off)
	r.record(err)
	return n, err
}

func (r *readRecorder) record(err error) {
	if r.err == nil && err != nil && !errors.Is(err, io.EOF) {
		r.err = err
	}
}

// probe runs sprocket's Probe over src. A file it cannot parse is
// ErrNotAVideo, and one that could not be read is that read's error.
func probe(src Source) (sprocket.Info, error) {
	file := &readRecorder{File: src.File}
	info, err := sprocket.Probe(file, src.Size)
	if err != nil && file.err != nil {
		return sprocket.Info{}, fmt.Errorf("probe %s: %w", src.Name, file.err)
	}
	if err != nil {
		return sprocket.Info{}, fmt.Errorf("%w: probe %s: %w", ErrNotAVideo, src.Name, err)
	}
	return info, nil
}

// isFragmented reports whether src, which sprocket.Trim refused as an
// unsupported container, is an MP4-family file. sprocket probes one but does
// not cut it only when it is fragmented; an MPEG-TS or unparsable source is
// not this. It costs a probe, on the refused path only.
func isFragmented(src Source) bool {
	info, err := probe(src)
	return err == nil && info.Family == sprocket.ISOBMFF
}

// writable reports whether sprocket writes src into target, by running Remux
// into a dryRunWriter: every refusal sprocket can make from the headers and
// the first cluster comes before the first write, so this costs a header
// build and no payload. A refusal is false; a read that failed is that read's
// error, so a disk fault never reads as a format the video cannot take.
func writable(src Source, target sprocket.Container) (bool, error) {
	file := &readRecorder{File: src.File}
	err := sprocket.Remux(file, src.Size, dryRunWriter{}, target)
	switch {
	case err == nil, errors.Is(err, errDryRunDone):
		return true, nil
	case file.err != nil:
		return false, fmt.Errorf("remux %s: %w", src.Name, file.err)
	}
	return false, nil
}

// writeTrim runs one Trim into a new file at p in fsys. The clip streams into
// fsys.Write through a pipe, so it is never buffered and never visible at p
// until it is whole. A name already taken is vfs.ErrConflict, and Write
// refuses most before reading a byte, so trying the next name costs nothing.
func writeTrim(ctx context.Context, fsys vfs.VFS, p string, params TrimParams) (TrimResult, error) {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	var result TrimResult
	go func() {
		params.Output = pw
		var err error
		result, err = Trim(ctx, params)
		// A nil error ends the write with EOF; anything else fails it.
		_ = pw.CloseWithError(err)
		done <- err
	}()
	writeErr := fsys.Write(ctx, p, pr, vfs.WriteOptions{IfNoneMatch: "*"})
	// A Write that stopped reading early leaves the trim blocked on the pipe.
	_ = pr.CloseWithError(cmp.Or(writeErr, io.ErrClosedPipe))
	trimErr := <-done
	switch {
	case errors.Is(writeErr, vfs.ErrConflict):
		return TrimResult{}, writeErr
	case trimErr != nil:
		return TrimResult{}, trimErr
	case writeErr != nil:
		return TrimResult{}, writeErr
	}
	return result, nil
}

// audioExtensions are the audio files a clip keeps the extension of (#4930):
// an audio-only MP4's .m4a or .m4b, which Trim writes as MP4, the same
// container, and a .wav, which Trim cuts into a WAV. Each stays an audio
// file.
var audioExtensions = []string{".m4a", ".m4b", ".wav"}

// trimmedName is the name TrimFile wants for a clip of the video named name:
// "clip_trimmed.mov", "memo_trimmed.m4a", "memo_trimmed.wav", or
// "clip_trimmed.mp4" for a container Trim does not keep.
func trimmedName(name string) string {
	ext := filepath.Ext(name)
	stem := strings.TrimSuffix(name, ext)
	keep := slices.ContainsFunc(audioExtensions, func(audio string) bool { return strings.EqualFold(ext, audio) })
	if format := "." + string(TrimFormat(name)); !keep && !strings.EqualFold(ext, format) {
		ext = format
	}
	return stem + "_trimmed" + ext
}

// cleanPath is a namespace path in the form the VFS reports one: slashes,
// no leading slash, and "" for the root.
func cleanPath(p string) string {
	return strings.TrimPrefix(path.Clean("/"+filepath.ToSlash(p)), "/")
}

// lookupFormat finds f's row in formatSpecs.
func lookupFormat(f Format) (formatSpec, bool) {
	i := slices.IndexFunc(formatSpecs, func(spec formatSpec) bool { return Format(spec.container) == f })
	if i < 0 {
		return formatSpec{}, false
	}
	return formatSpecs[i], true
}

// formatOf is the Format path's extension names, which may not be Valid.
func formatOf(path string) Format {
	return Format(strings.ToLower(strings.TrimPrefix(filepath.Ext(path), ".")))
}

// ffprobeCodecName translates a sprocket codec name into ffprobe's.
func ffprobeCodecName(name string) string {
	if mapped, ok := ffprobeCodecNames[name]; ok {
		return mapped
	}
	return name
}

// counterclockwise turns sprocket's clockwise rotation into the
// counterclockwise degrees ffprobe's display matrix reports, normalized to
// [0, 360): a phone's portrait video is 90 in one and 270 in the other.
func counterclockwise(clockwise int) int {
	return (360 - clockwise%360) % 360
}
