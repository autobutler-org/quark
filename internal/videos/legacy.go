// cspell:ignore hdrl avih strl strh strf odml dmlh IDIT ICRD vids auds FILETIME wmav wmapro wmalossless msmpeg dvvideo cinepak msvideo DIVX XVID FMP dvsd CVID MSVC WMVA WVC mulaw alaw adpcm BITMAPINFOHEADER WAVEFORMATEX MJPG mjpeg

package videos

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"path/filepath"
	"strings"
	"time"
)

// The containers old home videos came in: ASF (.wmv, .asf) from Windows
// Movie Maker and early cameras, and AVI from camcorders and DV capture.
// sprocket reads neither, so a listing had no length for them and Photos
// sorted them by the day they were copied in (#6089). Their headers are
// simple, fixed-layout records, so this file reads the length, picture size
// and recorded date straight out of them. It decodes nothing: the picture
// stays the client's to play, and the box gains no codec (#2378).

// LegacyHeader is what an ASF or AVI file's headers say about it.
type LegacyHeader struct {
	Duration time.Duration
	Width    int
	Height   int
	// VideoCodec and AudioCodec use ffprobe's names, as VideoInfo does, and
	// are empty for a codec this file does not name.
	VideoCodec string
	AudioCodec string
	Framerate  float64
	// Bitrate is the file's maximum bitrate in bits per second, zero when
	// the headers give none.
	Bitrate int64
	// RecordedAt is when the headers say the video was made, zero when they
	// say nothing believable: an ASF file's creation date, or an AVI file's
	// IDIT (the camera's date) or else its INFO creation date. An ASF date is
	// UTC; an AVI date has no time zone, so it is read in the Quark's own,
	// as an EXIF date is.
	RecordedAt time.Time
}

// info is the header as ProbeSource would report it.
func (h LegacyHeader) info() *VideoInfo {
	return &VideoInfo{
		Duration:   h.Duration,
		Width:      h.Width,
		Height:     h.Height,
		VideoCodec: h.VideoCodec,
		AudioCodec: h.AudioCodec,
		Bitrate:    h.Bitrate,
		Framerate:  h.Framerate,
	}
}

// IsLegacyContainer reports whether name is an ASF or AVI file by its
// extension, the containers ReadLegacyHeader reads.
func IsLegacyContainer(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".wmv", ".asf", ".avi":
		return true
	}
	return false
}

// ReadLegacyHeader reads the headers of the ASF or AVI file r of size bytes,
// picked by name's extension. It reads only the header records it needs, a
// few hundred bytes each, however large the file or its header claims to
// be. A file whose headers do not parse is ErrNotAVideo, and a failed read
// is that read's error.
func ReadLegacyHeader(r io.ReaderAt, size int64, name string) (LegacyHeader, error) {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".wmv", ".asf":
		return readASF(r, size)
	case ".avi":
		return readAVI(r, size)
	}
	return LegacyHeader{}, fmt.Errorf("%w: %s is not an ASF or AVI file", ErrNotAVideo, name)
}

// ProbeHeaders reports on src as ProbeSource does, and for an ASF or AVI
// file, which ProbeSource refuses, from its headers alone. It is for the
// photo library, which lists a video's length and size; anything that goes
// on to cut or convert the video calls ProbeSource, whose refusal is the
// answer it needs.
func ProbeHeaders(ctx context.Context, src Source) (*VideoInfo, error) {
	if !IsLegacyContainer(src.Name) {
		return ProbeSource(ctx, src)
	}
	header, err := ReadLegacyHeader(src.File, src.Size, src.Name)
	if err != nil {
		return nil, fmt.Errorf("probe %s: %w", src.Name, err)
	}
	return header.info(), nil
}

// legacyMaxRecords bounds the header records walked in one file, so a
// header of empty records cannot keep a walk going.
const legacyMaxRecords = 1024

// earliestRecording is the first date believed as a recording date: older
// than consumer digital video, it is a zeroed or garbled field.
var earliestRecording = time.Date(1985, time.January, 1, 0, 0, 0, 0, time.UTC)

// believableDate returns t when it could be a recording date, and the zero
// time otherwise: before consumer digital video, or more than a day ahead of
// now.
func believableDate(t time.Time) time.Time {
	if t.Before(earliestRecording) || t.After(time.Now().Add(24*time.Hour)) {
		return time.Time{}
	}
	return t.UTC()
}

// ASF is a Header Object holding a count of objects, each a GUID and a
// 64-bit size. The File Properties Object carries the length and the
// creation date; each Stream Properties Object carries one stream's type
// and, for video, its picture size and codec.

const (
	// asfHeaderSize is the Header Object's GUID, size, object count and two
	// reserved bytes.
	asfHeaderSize = 30
	// asfObjectHeaderSize is an object's GUID and size.
	asfObjectHeaderSize = 24
	// asfFilePropertiesSize is the File Properties Object's payload.
	asfFilePropertiesSize = 80
	// asfStreamPropertiesRead bounds what is read of a Stream Properties
	// Object's payload: its fixed fields and the start of its type-specific
	// data, where the picture size and codec are.
	asfStreamPropertiesRead = 128
	// fileTimeUnixOffset is 1970-01-01 in FILETIME's 100 ns ticks since
	// 1601-01-01.
	fileTimeUnixOffset = 116444736000000000
)

// ASF GUIDs, stored as the file stores them: the first three fields little
// endian.
var (
	asfHeaderObject = []byte{0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C}
	// 8CABDCA1-A947-11CF-8EE4-00C00C205365
	asfFileProperties = []byte{0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11, 0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65}
	// B7DC0791-A9B7-11CF-8EE6-00C00C205365
	asfStreamProperties = []byte{0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11, 0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65}
	// BC19EFC0-5B4D-11CF-A8FD-00805F5C442B
	asfVideoMedia = []byte{0xC0, 0xEF, 0x19, 0xBC, 0x4D, 0x5B, 0xCF, 0x11, 0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B}
	// F8699E40-5B4D-11CF-A8FD-00805F5C442B
	asfAudioMedia = []byte{0x40, 0x9E, 0x69, 0xF8, 0x4D, 0x5B, 0xCF, 0x11, 0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B}
)

// readASF reads the Header Object of the ASF file r of size bytes.
func readASF(r io.ReaderAt, size int64) (LegacyHeader, error) {
	var head [asfHeaderSize]byte
	if err := readFull(r, head[:], 0); err != nil {
		return LegacyHeader{}, err
	}
	if !bytes.Equal(head[:16], asfHeaderObject) {
		return LegacyHeader{}, fmt.Errorf("%w: not an ASF file", ErrNotAVideo)
	}
	headerSize := binary.LittleEndian.Uint64(head[16:24])
	if headerSize < asfHeaderSize || headerSize > uint64(size) {
		return LegacyHeader{}, fmt.Errorf("%w: ASF header size %d outside a %d-byte file", ErrNotAVideo, headerSize, size)
	}
	end := int64(headerSize)
	count := min(binary.LittleEndian.Uint32(head[24:28]), legacyMaxRecords)

	var header LegacyHeader
	sawFileProperties := false
	pos := int64(asfHeaderSize)
	for range count {
		if end-pos < asfObjectHeaderSize {
			break
		}
		var obj [asfObjectHeaderSize]byte
		if err := readFull(r, obj[:], pos); err != nil {
			return LegacyHeader{}, err
		}
		objSize := binary.LittleEndian.Uint64(obj[16:24])
		if objSize < asfObjectHeaderSize || objSize > uint64(end-pos) {
			return LegacyHeader{}, fmt.Errorf("%w: ASF object of %d bytes at %d overruns the header", ErrNotAVideo, objSize, pos)
		}
		payload := int64(objSize) - asfObjectHeaderSize
		switch {
		case bytes.Equal(obj[:16], asfFileProperties):
			if payload < asfFilePropertiesSize {
				return LegacyHeader{}, fmt.Errorf("%w: ASF file properties cut short", ErrNotAVideo)
			}
			var p [asfFilePropertiesSize]byte
			if err := readFull(r, p[:], pos+asfObjectHeaderSize); err != nil {
				return LegacyHeader{}, err
			}
			readASFFileProperties(p[:], &header)
			sawFileProperties = true
		case bytes.Equal(obj[:16], asfStreamProperties):
			p := make([]byte, min(payload, asfStreamPropertiesRead))
			if err := readFull(r, p, pos+asfObjectHeaderSize); err != nil {
				return LegacyHeader{}, err
			}
			readASFStreamProperties(p, &header)
		}
		pos += int64(objSize)
	}
	if !sawFileProperties {
		return LegacyHeader{}, fmt.Errorf("%w: ASF header has no file properties", ErrNotAVideo)
	}
	return header, nil
}

// readASFFileProperties reads the length, bitrate and creation date out of
// a File Properties Object's payload p.
func readASFFileProperties(p []byte, header *LegacyHeader) {
	created := binary.LittleEndian.Uint64(p[24:32])
	playDuration := binary.LittleEndian.Uint64(p[40:48])
	preroll := binary.LittleEndian.Uint64(p[56:64])
	flags := binary.LittleEndian.Uint32(p[64:68])
	maxBitrate := binary.LittleEndian.Uint32(p[76:80])

	// A broadcast (live) file's durations are not yet known.
	const broadcast = 0x1
	if flags&broadcast == 0 {
		// Play Duration is in 100 ns ticks and includes the preroll, which
		// is in milliseconds. Both are capped well inside time.Duration, so
		// a garbled field cannot overflow it.
		const maxTicks = uint64(1<<62) / 100
		ticks := min(playDuration, maxTicks)
		prerollTicks := min(preroll, maxTicks/10000) * 10000
		if ticks > prerollTicks {
			header.Duration = time.Duration(ticks-prerollTicks) * 100
		}
	}
	header.Bitrate = int64(maxBitrate)
	if created > fileTimeUnixOffset {
		ticks := created - fileTimeUnixOffset
		header.RecordedAt = believableDate(time.Unix(int64(ticks/10_000_000), int64(ticks%10_000_000)*100))
	}
}

// readASFStreamProperties reads the first video stream's picture size and
// codec, and the first audio stream's codec, out of a Stream Properties
// Object's payload p, as much of it as was read.
func readASFStreamProperties(p []byte, header *LegacyHeader) {
	// Stream type, error correction type, time offset, the two lengths,
	// flags and a reserved field come before the type-specific data.
	const typeSpecific = 54
	if len(p) < typeSpecific {
		return
	}
	data := p[typeSpecific:]
	switch {
	case bytes.Equal(p[:16], asfVideoMedia):
		if header.Width != 0 || len(data) < 8 {
			return
		}
		header.Width = int(binary.LittleEndian.Uint32(data[0:4]))
		header.Height = int(binary.LittleEndian.Uint32(data[4:8]))
		// Encoded width and height, a reserved byte and the format data's
		// size, then a BITMAPINFOHEADER whose compression field is the
		// codec's FourCC.
		const bitmapInfo = 11
		if len(data) >= bitmapInfo+20 {
			header.VideoCodec = fourCCCodec(data[bitmapInfo+16 : bitmapInfo+20])
		}
	case bytes.Equal(p[:16], asfAudioMedia):
		if header.AudioCodec == "" {
			header.AudioCodec = waveFormatCodec(data)
		}
	}
}

// AVI is a RIFF file: chunks of a four-character id and a 32-bit size,
// padded to an even length, and LIST chunks holding more of them. The hdrl
// list holds the main header (avih) and a strl list per stream, each with a
// stream header (strh) and format (strf).

const (
	// riffChunkHeaderSize is a chunk's id and size.
	riffChunkHeaderSize = 8
	// aviMainHeaderSize is the avih payload.
	aviMainHeaderSize = 56
	// aviStreamHeaderRead is the part of strh read: up to its length field.
	aviStreamHeaderRead = 36
	// aviFormatRead is the part of strf read: a BITMAPINFOHEADER's fixed
	// fields, which cover a WAVEFORMATEX's too.
	aviFormatRead = 40
	// aviDateRead bounds a date string read from IDIT or ICRD.
	aviDateRead = 64
	// aviMaxDepth bounds how deep LIST chunks nest before the walk stops.
	aviMaxDepth = 4
)

// aviWalk is one AVI header walk: its source, and what it has found.
type aviWalk struct {
	r       io.ReaderAt
	records int

	usPerFrame  uint32
	totalFrames uint32
	grandFrames uint32
	width       uint32
	height      uint32
	maxBytes    uint32

	sawVideo  bool
	scale     uint32
	rate      uint32
	length    uint32
	formatW   int32
	formatH   int32
	videoCode string
	audioCode string

	// stream is the type of the strl being walked, "vids" or "auds".
	stream string

	idit, icrd time.Time
}

// readAVI reads the headers of the AVI file r of size bytes.
func readAVI(r io.ReaderAt, size int64) (LegacyHeader, error) {
	var head [12]byte
	if err := readFull(r, head[:], 0); err != nil {
		return LegacyHeader{}, err
	}
	if string(head[0:4]) != "RIFF" || string(head[8:12]) != "AVI " {
		return LegacyHeader{}, fmt.Errorf("%w: not a RIFF AVI file", ErrNotAVideo)
	}
	// A file cut short still has its headers, so the RIFF size is trusted
	// only as far as the file goes.
	end := min(int64(binary.LittleEndian.Uint32(head[4:8]))+riffChunkHeaderSize, size)
	w := &aviWalk{r: r}
	if err := w.walk(12, end, 0); err != nil {
		return LegacyHeader{}, err
	}
	if w.usPerFrame == 0 && !w.sawVideo {
		return LegacyHeader{}, fmt.Errorf("%w: AVI file has no main or video stream header", ErrNotAVideo)
	}
	return w.header(), nil
}

// walk reads the chunks from start to end, descending into the LIST chunks
// that hold headers.
func (w *aviWalk) walk(start, end int64, depth int) error {
	pos := start
	for end-pos >= riffChunkHeaderSize {
		w.records++
		if w.records > legacyMaxRecords {
			return nil
		}
		var chunk [riffChunkHeaderSize]byte
		if err := readFull(w.r, chunk[:], pos); err != nil {
			return err
		}
		id := string(chunk[0:4])
		n := int64(binary.LittleEndian.Uint32(chunk[4:8]))
		body := pos + riffChunkHeaderSize
		// A chunk that claims more than is left is cut to what is left.
		n = min(n, end-body)
		if err := w.chunk(id, body, n, depth); err != nil {
			return err
		}
		pos = body + n + n&1
	}
	return nil
}

// chunk reads one chunk of id whose payload is n bytes at off.
func (w *aviWalk) chunk(id string, off, n int64, depth int) error {
	switch id {
	case "LIST":
		if n < 4 || depth >= aviMaxDepth {
			return nil
		}
		var kind [4]byte
		if err := readFull(w.r, kind[:], off); err != nil {
			return err
		}
		switch string(kind[:]) {
		case "hdrl", "strl", "odml", "INFO":
			if string(kind[:]) == "strl" {
				w.stream = ""
			}
			return w.walk(off+4, off+n, depth+1)
		}
	case "avih":
		p, err := w.read(off, n, aviMainHeaderSize)
		if err != nil || len(p) < 40 {
			return err
		}
		w.usPerFrame = binary.LittleEndian.Uint32(p[0:4])
		w.maxBytes = binary.LittleEndian.Uint32(p[4:8])
		w.totalFrames = binary.LittleEndian.Uint32(p[16:20])
		w.width = binary.LittleEndian.Uint32(p[32:36])
		w.height = binary.LittleEndian.Uint32(p[36:40])
	case "strh":
		p, err := w.read(off, n, aviStreamHeaderRead)
		if err != nil || len(p) < aviStreamHeaderRead {
			return err
		}
		w.stream = string(p[0:4])
		if w.stream == "vids" && !w.sawVideo {
			w.sawVideo = true
			w.videoCode = fourCCCodec(p[4:8])
			w.scale = binary.LittleEndian.Uint32(p[20:24])
			w.rate = binary.LittleEndian.Uint32(p[24:28])
			w.length = binary.LittleEndian.Uint32(p[32:36])
		}
	case "strf":
		p, err := w.read(off, n, aviFormatRead)
		if err != nil {
			return err
		}
		switch w.stream {
		case "vids":
			if len(p) >= 20 && w.formatW == 0 {
				w.formatW = int32(binary.LittleEndian.Uint32(p[4:8]))
				w.formatH = int32(binary.LittleEndian.Uint32(p[8:12]))
				if code := fourCCCodec(p[16:20]); code != "" {
					w.videoCode = code
				}
			}
		case "auds":
			if w.audioCode == "" {
				w.audioCode = waveFormatCodec(p)
			}
		}
		w.stream = ""
	case "dmlh":
		p, err := w.read(off, n, 4)
		if err != nil || len(p) < 4 {
			return err
		}
		w.grandFrames = binary.LittleEndian.Uint32(p[0:4])
	case "IDIT", "ICRD":
		p, err := w.read(off, n, aviDateRead)
		if err != nil {
			return err
		}
		if id == "IDIT" {
			w.idit = parseAVIDate(p)
		} else {
			w.icrd = parseAVIDate(p)
		}
	}
	return nil
}

// read reads up to limit bytes of a chunk whose payload is n bytes at off.
func (w *aviWalk) read(off, n, limit int64) ([]byte, error) {
	p := make([]byte, min(n, limit))
	if err := readFull(w.r, p, off); err != nil {
		return nil, err
	}
	return p, nil
}

// header is what the walk found, as a LegacyHeader.
func (w *aviWalk) header() LegacyHeader {
	header := LegacyHeader{
		Width:      int(w.width),
		Height:     int(w.height),
		VideoCodec: w.videoCode,
		AudioCodec: w.audioCode,
		Bitrate:    int64(w.maxBytes) * 8,
	}
	if header.Width == 0 || header.Height == 0 {
		header.Width, header.Height = int(abs32(w.formatW)), int(abs32(w.formatH))
	}
	// The main header counts the frames of the first RIFF only; an OpenDML
	// file over a gigabyte says its whole length in dmlh, and the stream
	// header should say it too.
	frames := max(w.length, w.grandFrames, w.totalFrames)
	switch {
	case w.sawVideo && w.scale > 0 && w.rate > 0:
		header.Framerate = float64(w.rate) / float64(w.scale)
		header.Duration = clampDuration(float64(frames) * float64(w.scale) / float64(w.rate) * float64(time.Second))
	case w.usPerFrame > 0:
		header.Framerate = float64(time.Second/time.Microsecond) / float64(w.usPerFrame)
		header.Duration = clampDuration(float64(frames) * float64(w.usPerFrame) * float64(time.Microsecond))
	}
	header.RecordedAt = w.idit
	if header.RecordedAt.IsZero() {
		header.RecordedAt = w.icrd
	}
	return header
}

// maxLegacyDuration caps a length worked out from header fields, so garbled
// ones cannot overflow a time.Duration.
const maxLegacyDuration = time.Duration(1 << 62)

// clampDuration converts ns nanoseconds to a Duration within
// [0, maxLegacyDuration].
func clampDuration(ns float64) time.Duration {
	if ns <= 0 {
		return 0
	}
	if ns >= float64(maxLegacyDuration) {
		return maxLegacyDuration
	}
	return time.Duration(ns)
}

// abs32 is v's magnitude: a BITMAPINFOHEADER's height is negative for a
// picture stored top down.
func abs32(v int32) int64 {
	if v < 0 {
		return -int64(v)
	}
	return int64(v)
}

// aviDateLayouts are the ways cameras and editors spell an IDIT or ICRD date:
// C's ctime, EXIF's, and ISO 8601's.
var aviDateLayouts = []string{
	time.ANSIC,
	"2006:01:02 15:04:05",
	"2006/01/02 15:04:05",
	"2006-01-02 15:04:05",
	"2006-01-02T15:04:05",
	"2006-01-02",
	"2006/01/02",
}

// parseAVIDate reads a date string out of p, which a camera ends with a
// newline, a NUL or both, and returns the zero time for one it cannot read or
// believe.
func parseAVIDate(p []byte) time.Time {
	if i := bytes.IndexByte(p, 0); i >= 0 {
		p = p[:i]
	}
	s := strings.Join(strings.Fields(string(p)), " ")
	for _, layout := range aviDateLayouts {
		// Spaces were collapsed, so ctime's padded day reads as one space.
		if t, err := time.ParseInLocation(strings.ReplaceAll(layout, "_2", "2"), s, time.Local); err == nil {
			return believableDate(t)
		}
	}
	return time.Time{}
}

// fourCCCodecs maps a video FourCC, upper-cased, to ffprobe's codec name.
var fourCCCodecs = map[string]string{
	"WMV1": "wmv1",
	"WMV2": "wmv2",
	"WMV3": "wmv3",
	"WMVA": "vc1",
	"WVC1": "vc1",
	"MP42": "msmpeg4v2",
	"MP43": "msmpeg4v3",
	"DIV3": "msmpeg4v3",
	"XVID": "mpeg4",
	"DIVX": "mpeg4",
	"DX50": "mpeg4",
	"FMP4": "mpeg4",
	"MP4V": "mpeg4",
	"MJPG": "mjpeg",
	"DVSD": "dvvideo",
	"H264": "h264",
	"X264": "h264",
	"AVC1": "h264",
	"MPG1": "mpeg1video",
	"MPG2": "mpeg2video",
	"CVID": "cinepak",
	"MSVC": "msvideo1",
}

// fourCCCodec is ffprobe's name for the FourCC b, or "" for one not listed.
func fourCCCodec(b []byte) string {
	return fourCCCodecs[strings.ToUpper(string(b))]
}

// waveFormatCodec is ffprobe's name for the codec of the WAVEFORMATEX that
// starts p, or "" for one not listed or too short to read.
func waveFormatCodec(p []byte) string {
	if len(p) < 2 {
		return ""
	}
	switch binary.LittleEndian.Uint16(p[0:2]) {
	case 0x0001:
		if len(p) < 16 {
			return ""
		}
		switch bits := binary.LittleEndian.Uint16(p[14:16]); {
		case bits == 8:
			return "pcm_u8"
		case bits > 8:
			return fmt.Sprintf("pcm_s%dle", bits)
		}
		return ""
	case 0x0002:
		return "adpcm_ms"
	case 0x0006:
		return "pcm_alaw"
	case 0x0007:
		return "pcm_mulaw"
	case 0x0011:
		return "adpcm_ima_wav"
	case 0x0050:
		return "mp2"
	case 0x0055:
		return "mp3"
	case 0x00FF, 0x1610:
		return "aac"
	case 0x0160:
		return "wmav1"
	case 0x0161:
		return "wmav2"
	case 0x0162:
		return "wmapro"
	case 0x0163:
		return "wmalossless"
	case 0x2000:
		return "ac3"
	}
	return ""
}
