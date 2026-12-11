// cspell:words mpvd SEFH SEFT ftyp

package photoutil

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MotionVideoMissing is the [MotionVideoInfo] reason for a photo whose
// metadata says it carries a video that is not in the file: an app that edited
// or shared the photo kept the note and dropped the video.
const MotionVideoMissing = "missing"

// ErrMotionVideoMissing is returned by [FindMotionVideo] for a photo that
// says it carries a video where no video is found.
var ErrMotionVideoMissing = errors.New("the photo names an embedded video that is not in the file")

// ErrNoMotionVideo is returned by [OpenMotionVideo] for a photo with no video
// embedded in it.
var ErrNoMotionVideo = errors.New("the photo has no embedded video")

// MotionVideo locates the video embedded in a motion photo, the kind an
// Android phone writes into the same file as the still. Both are in bytes;
// the zero value is a photo with none.
type MotionVideo struct {
	Offset int64
	Length int64
}

// MotionVideoInfo describes a motion photo's embedded video for the viewer.
type MotionVideoInfo struct {
	// Size is the video's length in bytes, zero when Reason is
	// [MotionVideoMissing].
	Size int64 `json:"size"`
	// DurationMs is the video's length in milliseconds.
	DurationMs int64 `json:"durationMs,omitempty"`
	// VideoCodec is the video's codec under ffprobe's name, such as "h264" or
	// "hevc", for a client to say what its player could not play.
	VideoCodec string `json:"videoCodec,omitempty"`
	// Reason is empty for a video the device read, and otherwise why it
	// cannot be played: "missing", or a videoutil.Reason ("damaged",
	// "unsupported_format").
	Reason string `json:"reason,omitempty" enums:"missing,damaged,unsupported_format"`
}

// Bounds on what the detector reads. None of them is a size a file declares:
// a file that asks for more is treated as holding no video.
const (
	// maxMotionSegments bounds the JPEG segments and ISO BMFF boxes walked.
	maxMotionSegments = 256
	// maxXMPBytes is the most a JPEG segment holds, which bounds an XMP packet.
	maxXMPBytes = 1 << 16
	// maxSEFDirBytes bounds the directory of a Samsung trailer.
	maxSEFDirBytes = 1 << 16
	// maxSEFNameBytes bounds the name of one entry in that trailer.
	maxSEFNameBytes = 64
)

// xmpSignature opens the JPEG APP1 segment that holds the XMP packet.
const xmpSignature = "http://ns.adobe.com/xap/1.0/\x00"

// sefMotionName names the trailer entry a Samsung phone keeps the video in.
const sefMotionName = "MotionPhoto_Data"

var (
	// microVideoOffsetPattern reads the older camera note: the video's
	// distance from the end of the file, as an attribute or an element.
	microVideoOffsetPattern = regexp.MustCompile(`MicroVideoOffset(?:\s*=\s*["']|>)(\d+)`)
	// motionPhotoPattern reads the flag both camera notes set on a photo that
	// carries a video.
	motionPhotoPattern = regexp.MustCompile(`(?:MotionPhoto|MicroVideo)(?:\s*=\s*["']|>)1`)
	// containerItemPattern picks out each entry of the newer note's list of
	// what follows the still in the file.
	containerItemPattern = regexp.MustCompile(`<[A-Za-z]+:Item\b[^>]*>`)
	itemMimePattern      = regexp.MustCompile(`:Mime\s*=\s*["']([^"']+)["']`)
	itemLengthPattern    = regexp.MustCompile(`:Length\s*=\s*["'](\d+)["']`)
)

// FindMotionVideo looks in the photo r, size bytes long and named relPath,
// for a video embedded beside the still. It reads the photo's headers and
// trailer only, a few kilobytes whatever the file's size, and changes
// nothing.
//
// Three layouts are read: the offset an Android camera notes in a JPEG's XMP
// (the video's distance from the end of the file, or the length of each part
// following the still), the box an Android camera appends to a HEIC, and the
// trailer a Samsung camera appends to either. Wherever one points has to
// start like an MP4 to count.
//
// A photo with no video is the zero MotionVideo and a nil error. One whose
// XMP names a video that is not where it says is [ErrMotionVideoMissing]. Any
// other error is a failed read.
func FindMotionVideo(r io.ReaderAt, size int64, relPath string) (MotionVideo, error) {
	if !canHaveLiveVideo(relPath) {
		return MotionVideo{}, nil
	}
	head := make([]byte, 12)
	if n, err := r.ReadAt(head, 0); err != nil && n < len(head) {
		if errors.Is(err, io.EOF) {
			return MotionVideo{}, nil
		}
		return MotionVideo{}, fmt.Errorf("read photo header: %w", err)
	}

	claimed := false
	switch {
	case head[0] == 0xFF && head[1] == 0xD8:
		xmp, err := jpegXMP(r, size)
		if err != nil {
			return MotionVideo{}, err
		}
		for _, noted := range xmpVideos(xmp, size) {
			if video, ok, err := mp4At(r, noted.Offset, noted.Length, size); err != nil || ok {
				return video, err
			}
		}
		claimed = motionPhotoPattern.Match(xmp)
	case string(head[4:8]) == "ftyp":
		if video, ok, err := heicMotionBox(r, size); err != nil || ok {
			return video, err
		}
	}
	if video, ok, err := sefMotionVideo(r, size); err != nil || ok {
		return video, err
	}
	if claimed {
		return MotionVideo{}, ErrMotionVideoMissing
	}
	return MotionVideo{}, nil
}

// OpenMotionVideoParams names a motion photo and how to reach it.
type OpenMotionVideoParams struct {
	// Ctx bounds the VFS calls.
	Ctx context.Context
	// Registry holds one namespace per device.
	Registry vfs.Registry
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the photo's path relative to its files directory.
	RelPath string
}

// OpenMotionVideoResult is a motion photo's embedded video, open for reading.
type OpenMotionVideoResult struct {
	// Video reads the embedded video alone, from its first byte to its last,
	// at any offset. Closing it closes the photo it reads out of.
	Video vfs.File
	// Size is the video's length in bytes.
	Size int64
	// Name is a file name for the video: the photo's, ending in .mp4.
	Name string
	// ModTime is the photo's modification time.
	ModTime time.Time
}

// OpenMotionVideo opens the video embedded in the photo at RelPath, found
// again in the file itself rather than taken from what was recorded about it,
// so a file replaced since is never read at a stale offset. Nothing is
// copied: the result reads the video's bytes out of the photo.
//
// A missing photo is [storageutil.ErrPathNotFound], a relPath that escapes
// its files directory [ErrInvalidRelPath], a photo with no video
// [ErrNoMotionVideo], and one naming a video that is not there
// [ErrMotionVideoMissing]. The caller closes Video.
func OpenMotionVideo(params OpenMotionVideoParams) (OpenMotionVideoResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return OpenMotionVideoResult{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	}
	if accessutil.Canonical(params.RelPath) == "" {
		return OpenMotionVideoResult{}, ErrInvalidRelPath
	}
	fi, err := fsys.Stat(params.Ctx, params.RelPath)
	if err == nil && fi.IsDir {
		err = vfs.ErrNotFound
	}
	var f vfs.File
	if err == nil {
		f, err = fsys.Open(params.Ctx, params.RelPath)
	}
	switch {
	case errors.Is(err, vfs.ErrNotFound):
		return OpenMotionVideoResult{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	case errors.Is(err, vfs.ErrPermissionDenied):
		return OpenMotionVideoResult{}, ErrInvalidRelPath
	case err != nil:
		return OpenMotionVideoResult{}, err
	}
	video, err := FindMotionVideo(f, fi.Size, params.RelPath)
	if err == nil && video.Length == 0 {
		err = ErrNoMotionVideo
	}
	if err != nil {
		_ = f.Close()
		return OpenMotionVideoResult{}, err
	}
	name := path.Base(params.RelPath)
	return OpenMotionVideoResult{
		Video:   motionVideoFile{SectionReader: io.NewSectionReader(f, video.Offset, video.Length), photo: f},
		Size:    video.Length,
		Name:    strings.TrimSuffix(name, path.Ext(name)) + ".mp4",
		ModTime: fi.ModTime,
	}, nil
}

// motionVideoFile reads a motion photo's video out of the photo. It is a
// vfs.File, so the video path probes and serves it as it does a video file.
type motionVideoFile struct {
	*io.SectionReader
	photo io.Closer
}

// Close closes the photo the video is read out of.
func (f motionVideoFile) Close() error {
	return f.photo.Close()
}

// describeMotionVideo reports on the video embedded in the open photo f for
// [Metadata], probing it the way a video file is probed. A photo with no
// video is nil. A read that failed is an error, and the photo is then
// described without its video.
func describeMotionVideo(ctx context.Context, f vfs.File, size int64, relPath string) (*MotionVideoInfo, error) {
	video, err := FindMotionVideo(f, size, relPath)
	switch {
	case errors.Is(err, ErrMotionVideoMissing):
		return &MotionVideoInfo{Reason: MotionVideoMissing}, nil
	case err != nil:
		return nil, err
	case video.Length == 0:
		return nil, nil
	}
	info := &MotionVideoInfo{Size: video.Length}
	probed, err := videoutil.ProbeSource(ctx, videoutil.Source{
		// The photo stays the caller's to close.
		File: motionVideoFile{SectionReader: io.NewSectionReader(f, video.Offset, video.Length), photo: io.NopCloser(nil)},
		Size: video.Length,
		Name: path.Base(relPath) + ".mp4",
	})
	if err != nil {
		reason := videoutil.ReasonOf(err)
		if reason == videoutil.ReasonNone {
			return nil, err
		}
		info.Reason = string(reason)
		return info, nil
	}
	info.DurationMs = probed.Duration.Milliseconds()
	info.VideoCodec = probed.VideoCodec
	return info, nil
}

// readMotionVideoBytes is what photo_hashes records about the photo source:
// the size of its embedded video, 0 when it has none or names one that is
// missing. The second result is false when source could not be looked at, and
// nothing should be recorded.
func readMotionVideoBytes(source io.ReadSeeker, relPath string) (int64, bool) {
	r, ok := source.(io.ReaderAt)
	if !ok {
		return 0, false
	}
	size, err := source.Seek(0, io.SeekEnd)
	if err != nil {
		return 0, false
	}
	video, err := FindMotionVideo(r, size, relPath)
	if err != nil && !errors.Is(err, ErrMotionVideoMissing) {
		return 0, false
	}
	return video.Length, true
}

// readFullAt reads len(buf) bytes at offset, reporting false for a range that
// runs past the end of the file.
func readFullAt(r io.ReaderAt, buf []byte, offset, size int64) (bool, error) {
	if offset < 0 || offset+int64(len(buf)) > size {
		return false, nil
	}
	if n, err := r.ReadAt(buf, offset); n < len(buf) {
		if err == nil || errors.Is(err, io.EOF) {
			return false, nil
		}
		return false, fmt.Errorf("read photo: %w", err)
	}
	return true, nil
}

// mp4At reports the video at offset, length bytes long, when those bytes are
// inside the file and start with an MP4's file type box.
func mp4At(r io.ReaderAt, offset, length, size int64) (MotionVideo, bool, error) {
	if offset <= 0 || length < 8 || offset+length > size {
		return MotionVideo{}, false, nil
	}
	head := make([]byte, 8)
	ok, err := readFullAt(r, head, offset, size)
	if err != nil || !ok || string(head[4:8]) != "ftyp" {
		return MotionVideo{}, false, err
	}
	return MotionVideo{Offset: offset, Length: length}, true, nil
}

// jpegXMP returns the XMP packet of a JPEG, or nil when it has none, walking
// the segments ahead of the image data.
func jpegXMP(r io.ReaderAt, size int64) ([]byte, error) {
	offset := int64(2)
	header := make([]byte, 4)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header, offset, size)
		if err != nil || !ok {
			return nil, err
		}
		marker := header[1]
		// Start of scan: the image data follows, and no metadata after it.
		if header[0] != 0xFF || marker == 0xDA || marker == 0xD9 {
			return nil, nil
		}
		length := int64(binary.BigEndian.Uint16(header[2:4]))
		if length < 2 {
			return nil, nil
		}
		if marker == 0xE1 && length-2 > int64(len(xmpSignature)) && length-2 <= maxXMPBytes {
			payload := make([]byte, length-2)
			ok, err := readFullAt(r, payload, offset+4, size)
			if err != nil || !ok {
				return nil, err
			}
			if bytes.HasPrefix(payload, []byte(xmpSignature)) {
				return payload[len(xmpSignature):], nil
			}
		}
		offset += 2 + length
	}
	return nil, nil
}

// xmpVideos returns where an XMP packet says the embedded video is, likeliest
// first. The newer note lists what follows the still, each part
// with its length and the last one ending the file, so a video starts its own
// length and every later part's ahead of the end. The older note gives the
// distance from the end outright, and its video runs to the end.
func xmpVideos(xmp []byte, size int64) []MotionVideo {
	var videos []MotionVideo
	items := containerItemPattern.FindAll(xmp, -1)
	fromEnd := int64(0)
	for i := len(items) - 1; i >= 0; i-- {
		length := int64(0)
		if m := itemLengthPattern.FindSubmatch(items[i]); m != nil {
			length, _ = strconv.ParseInt(string(m[1]), 10, 64)
		}
		fromEnd += length
		mime := itemMimePattern.FindSubmatch(items[i])
		if mime != nil && strings.HasPrefix(string(mime[1]), "video/") && length > 0 {
			videos = append(videos, MotionVideo{Offset: size - fromEnd, Length: length})
		}
	}
	if m := microVideoOffsetPattern.FindSubmatch(xmp); m != nil {
		if fromEnd, err := strconv.ParseInt(string(m[1]), 10, 64); err == nil && fromEnd > 0 {
			videos = append(videos, MotionVideo{Offset: size - fromEnd, Length: fromEnd})
		}
	}
	return videos
}

// heicMotionBox finds the top-level box an Android camera appends to a HEIC
// to hold its video.
func heicMotionBox(r io.ReaderAt, size int64) (MotionVideo, bool, error) {
	offset := int64(0)
	header := make([]byte, 16)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header[:8], offset, size)
		if err != nil || !ok {
			return MotionVideo{}, false, err
		}
		boxSize := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		switch boxSize {
		case 0:
			// The box runs to the end of the file.
			boxSize = size - offset
		case 1:
			ok, err := readFullAt(r, header[8:], offset+8, size)
			if err != nil || !ok {
				return MotionVideo{}, false, err
			}
			boxSize = int64(binary.BigEndian.Uint64(header[8:]))
			headerSize = 16
		}
		if boxSize < headerSize || offset+boxSize > size {
			return MotionVideo{}, false, nil
		}
		if string(header[4:8]) == "mpvd" {
			return mp4At(r, offset+headerSize, boxSize-headerSize, size)
		}
		offset += boxSize
	}
	return MotionVideo{}, false, nil
}

// sefMotionVideo finds the video in the trailer a Samsung camera appends to
// a photo. The trailer ends with a directory, itself followed by its length
// and the tag SEFT. Each directory entry gives its data's distance back from
// the directory and its size, and the data opens with the entry's name.
func sefMotionVideo(r io.ReaderAt, size int64) (MotionVideo, bool, error) {
	tail := make([]byte, 8)
	ok, err := readFullAt(r, tail, size-8, size)
	if err != nil || !ok || string(tail[4:]) != "SEFT" {
		return MotionVideo{}, false, err
	}
	dirLen := int64(binary.LittleEndian.Uint32(tail[:4]))
	if dirLen < 12 || dirLen > maxSEFDirBytes {
		return MotionVideo{}, false, nil
	}
	dirPos := size - 8 - dirLen
	dir := make([]byte, dirLen)
	ok, err = readFullAt(r, dir, dirPos, size)
	if err != nil || !ok || string(dir[:4]) != "SEFH" {
		return MotionVideo{}, false, err
	}
	count := int64(binary.LittleEndian.Uint32(dir[8:12]))
	for i := range count {
		entry := 12 + i*12
		if entry+12 > dirLen {
			break
		}
		back := int64(binary.LittleEndian.Uint32(dir[entry+4 : entry+8]))
		entrySize := int64(binary.LittleEndian.Uint32(dir[entry+8 : entry+12]))
		dataPos := dirPos - back
		head := make([]byte, 8)
		ok, err := readFullAt(r, head, dataPos, size)
		if err != nil {
			return MotionVideo{}, false, err
		}
		if !ok {
			continue
		}
		nameLen := int64(binary.LittleEndian.Uint32(head[4:]))
		if nameLen != int64(len(sefMotionName)) || nameLen > maxSEFNameBytes {
			continue
		}
		name := make([]byte, nameLen)
		ok, err = readFullAt(r, name, dataPos+8, size)
		if err != nil {
			return MotionVideo{}, false, err
		}
		if !ok || string(name) != sefMotionName {
			continue
		}
		return mp4At(r, dataPos+8+nameLen, entrySize-8-nameLen, dirPos)
	}
	return MotionVideo{}, false, nil
}
