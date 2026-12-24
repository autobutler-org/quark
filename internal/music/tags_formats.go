package music

// cspell:ignore chpl Synchronised Brainz

import (
	"bytes"
	"encoding/binary"
	"github.com/dhowden/tag"
	"io"
	"math"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
)

// ASF header objects this package reads.
var (
	asfFileProperties      = []byte{0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11, 0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65}
	asfContentDescription  = []byte{0x33, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C}
	asfExtendedDescription = []byte{0x40, 0xA4, 0xD0, 0xD2, 0x07, 0xE3, 0xD2, 0x11, 0x97, 0xF0, 0x00, 0xA0, 0xC9, 0x5E, 0xA8, 0x50}
)

// ASF descriptor value types.
const (
	asfFrontCover = 3 // the WM/Picture type of a front cover

	asfString = 0
	asfBytes  = 1
	asfDWord  = 3
	asfQWord  = 4
	asfWord   = 5
)

// readASF reads a WMA file's header object, which holds every tag and the
// duration and is held to MaxTagBytes, into memory and walks its objects.
func readASF(src io.ReaderAt, size int64) (parsed, error) {
	head := make([]byte, 30)
	if err := readFull(src, 0, head); err != nil {
		return parsed{}, ErrMalformed
	}
	n := binary.LittleEndian.Uint64(head[16:24])
	if n < 30 || n > MaxTagBytes {
		return parsed{}, ErrTagTooLarge
	}
	header, err := readRegion(src, size, 0, int64(n))
	if err != nil {
		return parsed{}, err
	}
	var found parsed
	var classical classicalRaw
	var hasClassical bool
	for b, count := header[30:], 0; len(b) >= 24 && count < maxBoxes; count++ {
		objLen := binary.LittleEndian.Uint64(b[16:24])
		if objLen < 24 || objLen > uint64(len(b)) {
			return parsed{}, ErrTagTooLarge
		}
		obj := b[:objLen]
		switch {
		case bytes.Equal(obj[:16], asfFileProperties):
			found.tags.Duration, found.tags.DurationExact = asfDuration(obj)
		case bytes.Equal(obj[:16], asfContentDescription):
			if err := asfContentTags(obj[24:], &found.tags); err != nil {
				return parsed{}, err
			}
		case bytes.Equal(obj[:16], asfExtendedDescription):
			if err := asfExtendedTags(obj[24:], &found, &classical); err != nil {
				return parsed{}, err
			}
			hasClassical = true
		}
		b = b[objLen:]
	}
	if hasClassical {
		classical.applyTo(&found.tags)
	}
	return found, nil
}

// asfDuration is the File Properties play duration (100 ns units) less the
// preroll (ms). A broadcast file's durations are not valid.
func asfDuration(obj []byte) (time.Duration, bool) {
	if len(obj) < 104 || binary.LittleEndian.Uint32(obj[88:92])&1 != 0 {
		return 0, false
	}
	play := binary.LittleEndian.Uint64(obj[64:72])
	preroll := binary.LittleEndian.Uint64(obj[80:88])
	if play > math.MaxInt64/100 || preroll > math.MaxInt64/uint64(time.Millisecond) {
		return 0, false
	}
	d := time.Duration(play)*100 - time.Duration(preroll)*time.Millisecond
	return d, d > 0
}

// asfContentTags reads the Content Description object: five lengths, then
// title, author, copyright, description and rating as UTF-16LE.
func asfContentTags(b []byte, t *Tags) error {
	if len(b) < 10 {
		return ErrMalformed
	}
	fields := make([][]byte, 5)
	rest := b[10:]
	for i := range fields {
		l := int(binary.LittleEndian.Uint16(b[2*i:]))
		if l > len(rest) {
			return ErrTagTooLarge
		}
		fields[i], rest = rest[:l], rest[l:]
	}
	t.Title, t.Artist = utf16Text(fields[0]), utf16Text(fields[1])
	return nil
}

// asfExtendedTags reads the Extended Content Description object's named
// descriptors, WM/Picture among them.
func asfExtendedTags(b []byte, found *parsed, classical *classicalRaw) error {
	if len(b) < 2 {
		return ErrMalformed
	}
	count := int(binary.LittleEndian.Uint16(b))
	b = b[2:]
	zeroBasedTrack := -1
	for range count {
		if len(b) < 2 {
			return ErrMalformed
		}
		nameLen := int(binary.LittleEndian.Uint16(b))
		if 2+nameLen+4 > len(b) {
			return ErrTagTooLarge
		}
		name := utf16Text(b[2 : 2+nameLen])
		b = b[2+nameLen:]
		kind := binary.LittleEndian.Uint16(b)
		valueLen := int(binary.LittleEndian.Uint16(b[2:]))
		if 4+valueLen > len(b) {
			return ErrTagTooLarge
		}
		value := b[4 : 4+valueLen]
		b = b[4+valueLen:]
		t := &found.tags
		switch name {
		case "WM/AlbumTitle":
			t.Album = asfText(kind, value)
		case "WM/AlbumArtist":
			t.AlbumArtist = asfText(kind, value)
		case "WM/Genre":
			t.Genre = asfText(kind, value)
		case "WM/Year":
			t.Year = clampYear(leadingInt(asfText(kind, value)))
		case "WM/TrackNumber":
			t.TrackNo = clampCount(leadingInt(asfText(kind, value)))
		case "WM/Track":
			zeroBasedTrack = leadingInt(asfText(kind, value))
		case "WM/PartOfSet":
			t.DiscNo = clampCount(leadingInt(asfText(kind, value)))
		case "WM/Composer":
			classical.addComposers(asfText(kind, value))
		case "WM/ComposerSortOrder":
			classical.setComposerSort(asfText(kind, value))
		case "WM/Work":
			classical.setWork(asfText(kind, value))
		case "WM/ContentGroupDescription":
			classical.setGrouping(asfText(kind, value))
		case "WM/MovementName":
			classical.setMovementName(asfText(kind, value))
		case "WM/MovementNumber":
			classical.setMovementNumber(asfText(kind, value))
		case "WM/MovementTotal":
			classical.setMovementTotal(asfText(kind, value))
		case "WM/Conductor":
			classical.addConductors(asfText(kind, value))
		case "WM/Ensemble":
			classical.addEnsembles(asfText(kind, value))
		case "WM/Performer":
			classical.addPerformerEntry(asfText(kind, value))
		case "MusicBrainz/Work Id":
			classical.setMBWorkID(asfText(kind, value))
		case "MusicBrainz/Track Id":
			classical.setMBRecordingID(asfText(kind, value))
		case "WM/Lyrics":
			if kind == asfString && len(value) > 0 && len(value) <= MaxLyricsBytes {
				found.lyrics.asfTexts = append(found.lyrics.asfTexts, value)
			}
		case "WM/Lyrics_Synchronised":
			if kind == asfBytes && len(value) > 0 && len(value) <= MaxLyricsBytes {
				found.lyrics.asfSynced = append(found.lyrics.asfSynced, value)
			}
		case "WM/Picture":
			if kind != asfBytes {
				break
			}
			p, front, err := asfPicture(value)
			if err != nil {
				return err
			}
			if p != nil && (found.picture == nil || front) {
				found.picture = p
			}
		}
	}
	if found.tags.TrackNo == 0 && zeroBasedTrack >= 0 {
		found.tags.TrackNo = clampCount(zeroBasedTrack + 1)
	}
	return nil
}

// asfText renders a descriptor value as text, whatever its type.
func asfText(kind uint16, v []byte) string {
	switch {
	case kind == asfString:
		return utf16Text(v)
	case kind == asfDWord && len(v) >= 4:
		return strconv.FormatUint(uint64(binary.LittleEndian.Uint32(v)), 10)
	case kind == asfQWord && len(v) >= 8:
		return strconv.FormatUint(binary.LittleEndian.Uint64(v), 10)
	case kind == asfWord && len(v) >= 2:
		return strconv.FormatUint(uint64(binary.LittleEndian.Uint16(v)), 10)
	}
	return ""
}

// asfPicture reads a WM/Picture value: picture type, data length, MIME type
// and description as NUL-terminated UTF-16LE, then the data.
func asfPicture(v []byte) (*picture, bool, error) {
	if len(v) < 5 {
		return nil, false, ErrMalformed
	}
	front := v[0] == asfFrontCover
	dataLen := uint64(binary.LittleEndian.Uint32(v[1:5]))
	rest := v[5:]
	var mime string
	for i := range 2 { // the MIME type, then the description
		end := utf16Terminator(rest)
		if end < 0 {
			return nil, false, ErrMalformed
		}
		if i == 0 {
			mime = utf16Text(rest[:end])
		}
		rest = rest[end+2:]
	}
	if dataLen > uint64(len(rest)) {
		return nil, false, ErrTagTooLarge
	}
	if dataLen == 0 {
		return nil, false, nil
	}
	return newPicture(mime, rest[:dataLen]), front, nil
}

// utf16Terminator is the offset of the first aligned UTF-16 NUL in b, or -1.
func utf16Terminator(b []byte) int {
	for i := 0; i+1 < len(b); i += 2 {
		if b[i] == 0 && b[i+1] == 0 {
			return i
		}
	}
	return -1
}

// utf16Text decodes UTF-16LE, dropping an odd trailing byte.
func utf16Text(b []byte) string {
	if len(b) > 8*maxTextBytes {
		b = b[:8*maxTextBytes]
	}
	u := make([]uint16, len(b)/2)
	for i := range u {
		u[i] = binary.LittleEndian.Uint16(b[2*i:])
	}
	return cleanText(strings.ToValidUTF8(string(utf16.Decode(u)), ""))
}

// FLAC metadata block types this package looks inside.
const (
	flacStreamInfo    = 0
	flacVorbisComment = 4
	flacPicture       = 6
)

// readFLAC walks the metadata blocks after "fLaC", checks every length the
// library would trust, reads the duration from STREAMINFO, and then lets the
// library parse exactly the blocks it walked.
func readFLAC(src io.ReaderAt, size int64) (parsed, error) {
	var dur time.Duration
	var exact bool
	var classical classicalRaw
	var hasClassical bool
	off := int64(4)
	hdr := make([]byte, 4)
	for blocks := 0; ; blocks++ {
		if blocks == maxBoxes || off-4 > MaxTagBytes {
			return parsed{}, ErrTagTooLarge
		}
		if err := readFull(src, off, hdr); err != nil {
			return parsed{}, ErrMalformed
		}
		last := hdr[0]&0x80 != 0
		body := off + 4
		n := int64(hdr[1])<<16 | int64(hdr[2])<<8 | int64(hdr[3])
		if n > size-body {
			return parsed{}, ErrTagTooLarge
		}
		switch hdr[0] & 0x7F {
		case flacStreamInfo:
			if n >= 34 {
				info := make([]byte, 34)
				if err := readFull(src, body, info); err == nil {
					dur, exact = streamInfoDuration(info)
				}
			}
		case flacVorbisComment:
			raw, err := checkAndReadVorbisComment(io.NewSectionReader(src, body, n), n)
			if err != nil {
				return parsed{}, err
			}
			if !hasClassical {
				classical, hasClassical = raw, true
			}
		case flacPicture:
			if err := checkPictureBlock(io.NewSectionReader(src, body, n), n); err != nil {
				return parsed{}, err
			}
		}
		off = body + n
		if last {
			break
		}
	}
	if off-4 > MaxTagBytes {
		return parsed{}, ErrTagTooLarge
	}
	found, err := libraryTags(src, 0, off, tag.ReadFLACTags)
	if err != nil {
		return parsed{}, err
	}
	if hasClassical {
		classical.applyTo(&found.tags)
	}
	found.tags.Duration, found.tags.DurationExact = dur, exact
	return found, nil
}

// streamInfoDuration is the total sample count over the sample rate, both in
// the 34-byte STREAMINFO block. A count of 0 means the encoder did not know.
func streamInfoDuration(info []byte) (time.Duration, bool) {
	rate := uint64(info[10])<<12 | uint64(info[11])<<4 | uint64(info[12])>>4
	samples := uint64(info[13]&0x0F)<<32 | uint64(binary.BigEndian.Uint32(info[14:18]))
	return samplesDuration(samples, rate)
}

// readMP4 finds the moov atom, checks the atoms holding the tags
// (moov/udta/meta/ilst), reads the duration from mvhd, and gives the library
// moov alone. moov itself may be large (an audiobook's sample tables), but the
// library seeks past everything except the tag atoms, and ilst is held to
// MaxTagBytes.
func readMP4(src io.ReaderAt, size int64) (parsed, error) {
	var moov *mp4Box
	err := walkMP4(src, 0, size, func(b mp4Box) error {
		if b.name == "moov" && moov == nil {
			moov = &b
		}
		return nil
	})
	if err != nil {
		return parsed{}, err
	}
	if moov == nil {
		return parsed{}, nil
	}
	var dur time.Duration
	var exact bool
	var chpl *mp4Box
	var classical classicalRaw
	var hasClassical bool
	err = walkMP4(src, moov.off+moov.hdr, moov.off+moov.n, func(b mp4Box) error {
		switch b.name {
		case "mvhd":
			dur, exact = mvhdDuration(src, b)
		case "udta":
			if chpl == nil {
				chpl = findMP4Box(src, b, "chpl")
			}
			raw, err := checkAndReadMP4Tags(src, b)
			if err != nil {
				return err
			}
			if !hasClassical {
				classical, hasClassical = raw, true
			}
		}
		return nil
	})
	if err != nil {
		return parsed{}, err
	}
	found, err := libraryTags(src, moov.off, moov.n, tag.ReadAtoms)
	if err != nil {
		return parsed{}, err
	}
	if hasClassical {
		classical.applyTo(&found.tags)
	}
	found.tags.Duration, found.tags.DurationExact = dur, exact
	found.chapters.chpl = chpl
	found.chapters.moov = moov
	return found, nil
}

// checkMP4Tags walks udta down to ilst, so every atom the library reads data
// from sits inside its parent, and holds ilst to MaxTagBytes.
func checkMP4Tags(src io.ReaderAt, udta mp4Box) error {
	_, err := checkAndReadMP4Tags(src, udta)
	return err
}

// walkMP4 calls fn for each atom between start and end, refusing an atom that
// claims to run past end.
func walkMP4(src io.ReaderAt, start, end int64, fn func(mp4Box) error) error {
	hdr := make([]byte, 16)
	for off, count := start, 0; off+8 <= end; count++ {
		if count == maxBoxes {
			return ErrMalformed
		}
		if readFull(src, off, hdr[:8]) != nil {
			return ErrMalformed
		}
		b := mp4Box{name: string(hdr[4:8]), off: off, hdr: 8, n: int64(binary.BigEndian.Uint32(hdr[:4]))}
		switch b.n {
		case 0: // runs to the end of its parent
			b.n = end - off
		case 1: // a 64-bit size follows the type
			if readFull(src, off+8, hdr[8:16]) != nil {
				return ErrMalformed
			}
			large := binary.BigEndian.Uint64(hdr[8:16])
			if large > math.MaxInt64 {
				return ErrTagTooLarge
			}
			b.n, b.hdr = int64(large), 16
		}
		if b.n < b.hdr || b.n > end-off {
			return ErrTagTooLarge
		}
		if err := fn(b); err != nil {
			return err
		}
		off += b.n
	}
	return nil
}

// mvhdDuration is the movie header's duration over its timescale.
func mvhdDuration(src io.ReaderAt, b mp4Box) (time.Duration, bool) {
	body := make([]byte, 32)
	if b.n-b.hdr < 20 || readFull(src, b.off+b.hdr, body[:min(int64(len(body)), b.n-b.hdr)]) != nil {
		return 0, false
	}
	var scale, units uint64
	if body[0] == 1 {
		if b.n-b.hdr < 32 {
			return 0, false
		}
		scale, units = uint64(binary.BigEndian.Uint32(body[20:24])), binary.BigEndian.Uint64(body[24:32])
	} else {
		scale, units = uint64(binary.BigEndian.Uint32(body[12:16])), uint64(binary.BigEndian.Uint32(body[16:20]))
		if units == math.MaxUint32 {
			return 0, false
		}
	}
	if units == math.MaxUint64 {
		return 0, false
	}
	return samplesDuration(units, scale)
}

// maxSyncScan is how far past the ID3v2 tag the first frame is looked for.
const maxSyncScan = 64 << 10

// maxADTSFrames is how many ADTS frames are averaged for the estimate.
const maxADTSFrames = 64

var (
	mpeg1Bitrates = [3][16]int{ // layer I, II, III; kbit/s
		{0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448, 0},
		{0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0},
		{0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0},
	}
	mpeg2Bitrates = [3][16]int{ // MPEG-2 and 2.5
		{0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256, 0},
		{0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0},
		{0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0},
	}
	adtsSampleRates = [16]int{96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350}
)

// readMPEG reads an MP3 or a raw ADTS AAC file: the ID3v2 tag at the front,
// or failing that the ID3v1 tag at the end, and the duration from the first
// frame.
func readMPEG(src io.ReaderAt, size int64) (parsed, error) {
	var found parsed
	audioStart := int64(0)
	head := make([]byte, 10)
	if err := readFull(src, 0, head); err == nil && string(head[0:3]) == "ID3" {
		n := id3v2Len(head)
		if n > MaxTagBytes || n > size {
			return parsed{}, ErrTagTooLarge
		}
		var err error
		if found, err = libraryTags(src, 0, n, tag.ReadID3v2Tags); err != nil {
			return parsed{}, err
		}
		classical := readID3v2Classical(src, 0, n)
		classical.applyTo(&found.tags)
		audioStart = n
	}
	audioEnd := size
	if size-audioStart >= 128 {
		trailer := make([]byte, 3)
		if err := readFull(src, size-128, trailer); err == nil && string(trailer) == "TAG" {
			audioEnd = size - 128
			if audioStart == 0 {
				var err error
				if found, err = libraryTags(src, size-128, 128, tag.ReadID3v1Tags); err != nil {
					return parsed{}, err
				}
			}
		}
	}
	found.tags.Duration, found.tags.DurationExact = mpegDuration(src, audioStart, audioEnd)
	return found, nil
}

// id3v2Len is the whole length of the ID3v2 tag whose 10-byte header is h,
// header and footer included.
func id3v2Len(h []byte) int64 {
	n := int64(h[6]&0x7F)<<21 | int64(h[7]&0x7F)<<14 | int64(h[8]&0x7F)<<7 | int64(h[9]&0x7F)
	n += 10
	if h[5]&0x10 != 0 {
		n += 10
	}
	return n
}

// mpegDuration finds the first frame after start and reads the duration from
// it: exact from a Xing, Info or VBRI header, estimated from the bitrate
// otherwise, and estimated from the average frame for ADTS.
func mpegDuration(src io.ReaderAt, start, end int64) (dur time.Duration, exact bool) {
	window := min(end-start, maxSyncScan+2048)
	if window < 4 {
		return 0, false
	}
	buf := make([]byte, window)
	n, _ := src.ReadAt(buf, start)
	buf = buf[:n]
	for i := 0; i+4 <= len(buf) && i < maxSyncScan; i++ {
		if buf[i] != 0xFF || buf[i+1]&0xE0 != 0xE0 {
			continue
		}
		if buf[i+1]&0xF6 == 0xF0 {
			if d, ok := adtsDuration(src, start+int64(i), end); ok {
				return d, false
			}
			continue
		}
		h, ok := parseMPEGHeader(buf[i:])
		if !ok {
			continue
		}
		// A lone 0xFFE is common inside an ID3 picture or junk; insist the
		// next frame starts where this one says it ends, when it is in view.
		if next := i + h.frameLen; next+4 <= len(buf) {
			if _, ok := parseMPEGHeader(buf[next:]); !ok {
				continue
			}
		}
		if d, ok := vbrDuration(buf[i:], h); ok {
			return d, true
		}
		d, _ := estimateDuration(end-start-int64(i), float64(h.bitrate)/8)
		return d, false
	}
	return 0, false
}

// parseMPEGHeader decodes the four-byte frame header at the front of b.
func parseMPEGHeader(b []byte) (mpegHeader, bool) {
	if len(b) < 4 || b[0] != 0xFF || b[1]&0xE0 != 0xE0 {
		return mpegHeader{}, false
	}
	version := (b[1] >> 3) & 3 // 0: 2.5, 1: reserved, 2: 2, 3: 1
	layerBits := (b[1] >> 1) & 3
	bitrateIdx := b[2] >> 4
	rateIdx := (b[2] >> 2) & 3
	if version == 1 || layerBits == 0 || bitrateIdx == 0 || bitrateIdx == 15 || rateIdx == 3 {
		return mpegHeader{}, false
	}
	h := mpegHeader{mpeg1: version == 3, layer: 4 - int(layerBits), mono: b[3]>>6 == 3}
	rate := [3]int{44100, 48000, 32000}[rateIdx]
	table := &mpeg1Bitrates
	switch version {
	case 2:
		rate /= 2
		table = &mpeg2Bitrates
	case 0:
		rate /= 4
		table = &mpeg2Bitrates
	}
	h.sampleRate = rate
	h.bitrate = table[h.layer-1][bitrateIdx] * 1000
	pad := int(b[2]>>1) & 1
	switch {
	case h.layer == 1:
		h.samplesPerFrame = 384
		h.frameLen = (12*h.bitrate/rate + pad) * 4
	case h.layer == 3 && !h.mpeg1:
		h.samplesPerFrame = 576
		h.frameLen = 72*h.bitrate/rate + pad
	default:
		h.samplesPerFrame = 1152
		h.frameLen = 144*h.bitrate/rate + pad
	}
	return h, h.frameLen > 4
}

// vbrDuration reads the frame count from a Xing or Info header (layer III,
// after the side information) or a VBRI header (32 bytes in) in the frame at
// the front of b.
func vbrDuration(b []byte, h mpegHeader) (time.Duration, bool) {
	frames := uint32(0)
	if h.layer == 3 {
		side := 32
		switch {
		case h.mpeg1 && h.mono:
			side = 17
		case !h.mpeg1 && h.mono:
			side = 9
		case !h.mpeg1:
			side = 17
		}
		if x := b[min(4+side, len(b)):]; len(x) >= 12 && (string(x[:4]) == "Xing" || string(x[:4]) == "Info") {
			if binary.BigEndian.Uint32(x[4:8])&1 != 0 {
				frames = binary.BigEndian.Uint32(x[8:12])
			}
		}
	}
	if v := b[min(36, len(b)):]; frames == 0 && len(v) >= 18 && string(v[:4]) == "VBRI" {
		frames = binary.BigEndian.Uint32(v[14:18])
	}
	return samplesDuration(uint64(frames)*uint64(h.samplesPerFrame), uint64(h.sampleRate))
}

// adtsDuration estimates a raw AAC stream's length from the average size of
// its first frames. ADTS carries no total, so the result is approximate.
func adtsDuration(src io.ReaderAt, start, end int64) (time.Duration, bool) {
	var hdr [7]byte
	var bytes, samples int64
	rate := 0
	off := start
	for range maxADTSFrames {
		if off+7 > end || readFull(src, off, hdr[:]) != nil {
			break
		}
		if hdr[0] != 0xFF || hdr[1]&0xF6 != 0xF0 {
			break
		}
		r := adtsSampleRates[(hdr[2]>>2)&0x0F]
		frameLen := int64(hdr[3]&3)<<11 | int64(hdr[4])<<3 | int64(hdr[5]>>5)
		if r == 0 || frameLen < 7 || (rate != 0 && r != rate) {
			break
		}
		rate = r
		bytes += frameLen
		samples += 1024 * int64(hdr[6]&3+1)
		off += frameLen
	}
	if bytes == 0 {
		return 0, false
	}
	return estimateDuration(end-start, float64(bytes)/float64(samples)*float64(rate))
}

// oggMaxPage is the longest an Ogg page can be: a 27-byte header, 255
// segment sizes and 255 segments of 255 bytes.
const oggMaxPage = 27 + 255 + 255*255

var (
	vorbisIDPrefix      = []byte("\x01vorbis")
	vorbisCommentPrefix = []byte("\x03vorbis")
	opusHeadPrefix      = []byte("OpusHead")
	opusTagsPrefix      = []byte("OpusTags")
	oggFLACPrefix       = []byte{0x7F, 'F', 'L', 'A', 'C'}
)

// readOgg reassembles packets from the first pages the way the tag library
// does, every logical stream at once, until it reaches the comment header the
// library will parse. That header is checked, and the library is then given
// only the pages read so far. The first packet of the first stream gives the
// sample rate; the last page of that stream gives the sample count.
func readOgg(src io.ReaderAt, size int64) (parsed, error) {
	var idPacket []byte
	var firstSerial uint32
	packets := map[uint32][]byte{}
	hdr := make([]byte, 27)
	segments := make([]byte, 255)
	body := make([]byte, 255*255)
	off := int64(0)
	comment := false
	var classical classicalRaw
	for !comment {
		if off > MaxTagBytes {
			return parsed{}, ErrTagTooLarge
		}
		if readFull(src, off, hdr) != nil || string(hdr[:4]) != "OggS" {
			break
		}
		serial := binary.LittleEndian.Uint32(hdr[14:18])
		if off == 0 {
			firstSerial = serial
		}
		seg := segments[:hdr[26]]
		if readFull(src, off+27, seg) != nil {
			break
		}
		bodyLen := 0
		for _, s := range seg {
			bodyLen += int(s)
		}
		data := body[:bodyLen]
		if readFull(src, off+27+int64(len(seg)), data) != nil {
			break
		}
		off += 27 + int64(len(seg)) + int64(bodyLen)
		pkt, ok := packets[serial]
		if hdr[5]&1 == 0 {
			pkt = nil
		} else if !ok {
			return parsed{}, ErrMalformed // the library refuses a continuation of nothing
		}
		p := 0
		for _, s := range seg {
			pkt = append(pkt, data[p:p+int(s)]...)
			p += int(s)
			if s == 255 {
				continue
			}
			if idPacket == nil && serial == firstSerial {
				idPacket = pkt[:min(len(pkt), 64):min(len(pkt), 64)]
			}
			if prefix := commentPrefix(pkt); prefix != nil {
				raw, err := checkAndReadVorbisComment(bytes.NewReader(pkt[len(prefix):]), int64(len(pkt)-len(prefix)))
				if err != nil {
					return parsed{}, err
				}
				classical = raw
				comment = true
				break
			}
			pkt = nil
		}
		packets[serial] = pkt
	}
	var found parsed
	if comment {
		var err error
		if found, err = libraryTags(src, 0, off, func(r io.ReadSeeker) (tag.Metadata, error) { return tag.ReadOGGTags(r) }); err != nil {
			return parsed{}, err
		}
		classical.applyTo(&found.tags)
	}
	found.tags.Duration, found.tags.DurationExact = oggDuration(src, size, firstSerial, idPacket)
	return found, nil
}

func commentPrefix(pkt []byte) []byte {
	for _, prefix := range [][]byte{vorbisCommentPrefix, opusTagsPrefix} {
		if bytes.HasPrefix(pkt, prefix) {
			return prefix
		}
	}
	return nil
}

// oggDuration is the granule position of the stream's last page, less Opus's
// pre-skip, over the rate its identification header names.
func oggDuration(src io.ReaderAt, size int64, serial uint32, id []byte) (time.Duration, bool) {
	var rate, skip uint64
	switch {
	case bytes.HasPrefix(id, vorbisIDPrefix) && len(id) >= 16:
		rate = uint64(binary.LittleEndian.Uint32(id[12:16]))
	case bytes.HasPrefix(id, opusHeadPrefix) && len(id) >= 12:
		rate, skip = 48000, uint64(binary.LittleEndian.Uint16(id[10:12]))
	case bytes.HasPrefix(id, oggFLACPrefix) && len(id) >= 17+34:
		rate = uint64(id[27])<<12 | uint64(id[28])<<4 | uint64(id[29])>>4
	}
	if rate == 0 {
		return 0, false
	}
	granule, ok := lastGranule(src, size, serial)
	if !ok || granule <= skip {
		return 0, false
	}
	return samplesDuration(granule-skip, rate)
}

// lastGranule finds the last page of the stream in the file's final
// oggMaxPage bytes, the furthest back a last page can start.
func lastGranule(src io.ReaderAt, size int64, serial uint32) (uint64, bool) {
	n := min(size, oggMaxPage)
	tail := make([]byte, n)
	if readFull(src, size-n, tail) != nil {
		return 0, false
	}
	for i := len(tail) - 27; i >= 0; i-- {
		if string(tail[i:i+4]) != "OggS" || tail[i+4] != 0 || binary.LittleEndian.Uint32(tail[i+14:i+18]) != serial {
			continue
		}
		if g := binary.LittleEndian.Uint64(tail[i+6 : i+14]); g != ^uint64(0) {
			return g, true
		}
	}
	return 0, false
}

// readWAV walks the RIFF chunks: fmt gives the byte rate, data the length of
// the audio, LIST/INFO the tags, and an "id3 " chunk an ID3v2 tag, which wins
// over INFO field by field.
func readWAV(src io.ReaderAt, size int64) (parsed, error) {
	head := make([]byte, 8)
	if err := readFull(src, 4, head[:4]); err != nil {
		return parsed{}, ErrMalformed
	}
	// Streaming writers leave the RIFF size at 0 or 0xFFFFFFFF; trust only a
	// size that fits the file.
	end := 8 + int64(binary.LittleEndian.Uint32(head[:4]))
	if end < 12 || end > size {
		end = size
	}
	var info, id3 parsed
	var byteRate uint32
	dataLen := int64(-1)
	exact := true
	for off, count := int64(12), 0; off+8 <= end && count < maxBoxes; count++ {
		if readFull(src, off, head) != nil {
			break
		}
		id := string(head[:4])
		body := off + 8
		n := int64(binary.LittleEndian.Uint32(head[4:8]))
		if id == "data" && n > end-body {
			// Streamed writers leave the size at 0 or 0xFFFFFFFF.
			n, exact = end-body, false
		}
		if n > end-body {
			if id == "LIST" || id == "id3 " || id == "ID3 " {
				return parsed{}, ErrTagTooLarge
			}
			break
		}
		switch id {
		case "fmt ":
			if n >= 16 {
				fmtChunk := make([]byte, 16)
				if readFull(src, body, fmtChunk) == nil {
					byteRate = binary.LittleEndian.Uint32(fmtChunk[8:12])
				}
			}
		case "data":
			dataLen = n
		case "LIST":
			list, err := readRegion(src, size, body, n)
			if err != nil {
				return parsed{}, err
			}
			if len(list) >= 4 && string(list[:4]) == "INFO" {
				info.tags = mergeTags(info.tags, riffInfoTags(list[4:]))
			}
		case "id3 ", "ID3 ":
			if n < 10 {
				break
			}
			h := make([]byte, 10)
			if readFull(src, body, h) != nil || string(h[:3]) != "ID3" {
				break
			}
			if tagLen := id3v2Len(h); tagLen > n || tagLen > MaxTagBytes {
				return parsed{}, ErrTagTooLarge
			}
			var err error
			if id3, err = libraryTags(src, body, n, tag.ReadID3v2Tags); err != nil {
				return parsed{}, err
			}
			classical := readID3v2Classical(src, body, n)
			classical.applyTo(&id3.tags)
		}
		off = body + n + n&1
	}
	found := parsed{tags: mergeTags(info.tags, id3.tags), picture: id3.picture, lyrics: id3.lyrics}
	if dataLen > 0 && byteRate > 0 {
		var ok bool
		if found.tags.Duration, ok = samplesDuration(uint64(dataLen), uint64(byteRate)); ok {
			found.tags.DurationExact = exact
		}
	}
	return found, nil
}

// riffInfoTags reads the INFO subchunks a tagger writes: INAM title, IART
// artist, IPRD album, IGNR genre, ICRD date, and ITRK or IPRT track.
func riffInfoTags(b []byte) Tags {
	var t Tags
	for len(b) >= 8 {
		id := string(b[:4])
		n := int(binary.LittleEndian.Uint32(b[4:8]))
		b = b[8:]
		if n > len(b) {
			break
		}
		v := b[:n]
		switch id {
		case "INAM":
			t.Title = latin1OrUTF8(v)
		case "IART":
			t.Artist = latin1OrUTF8(v)
		case "IPRD":
			t.Album = latin1OrUTF8(v)
		case "IGNR":
			t.Genre = latin1OrUTF8(v)
		case "ICRD":
			t.Year = clampYear(leadingInt(latin1OrUTF8(v)))
		case "ITRK", "IPRT":
			t.TrackNo = clampCount(leadingInt(latin1OrUTF8(v)))
		}
		b = b[min(n+n&1, len(b)):]
	}
	return t
}
