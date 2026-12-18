// cspell:ignore ftyp mvhd tkhd trak mdia mdhd hdlr minf vmhd smhd dinf dref stbl stsd stts stss stsc stsz mdat vide soun

package videoperf

import (
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"time"
)

const (
	// DefaultLargeFileSize is the default >= 2 GiB logical size for large
	// synthetic sparse video fixtures (2 GiB + 1 MiB).
	DefaultLargeFileSize int64 = (2 << 30) + (1 << 20)

	// DefaultLargeDuration is the default 1-hour timeline for large sparse MP4
	// fixtures (~4.9 Mbps at 24 fps, realistic for a >= 2 GiB recording).
	DefaultLargeDuration = time.Hour

	// DefaultVideoSampleBytes is the default per-frame payload size (25 KiB at
	// 24 fps = 600 KiB/s, so a 10s trim streams ~6 MiB of real payload while
	// keeping the sparse source file under ~2 MiB on disk).
	DefaultVideoSampleBytes = 25600

	// defaultAudioSampleBytes is the per-AAC-frame payload size (512 bytes *
	// 47 frames/s ≈ 24 KiB/s).
	defaultAudioSampleBytes = 512

	mp4VideoFPS       = 24
	mp4VideoTimescale = 24000
	mp4VideoDelta     = 1000
	mp4AudioTimescale = 48000
	mp4AudioDelta     = 1024
	mp4AudioPerSec    = 47

	tsPacketSize      = 188
	tsSyncByte        = 0x47
	tsClockRate       = 90000
	tsTimestampWrap   = int64(1) << 33
	tsTailRegionBytes = (4 << 20) + (64 << 10)
)

// SparseMP4Options configures BuildSparseMP4.
type SparseMP4Options struct {
	// LogicalSize is the minimum logical file size in bytes. Defaults to
	// DefaultLargeFileSize (2 GiB + 1 MiB).
	LogicalSize int64
	// Duration is the container timeline duration. Defaults to
	// DefaultLargeDuration (1 hour). Must be at least 2 seconds.
	Duration time.Duration
	// MoovAtEnd places the moov box after the >= 2 GiB sparse mdat box instead
	// of before it (faststart).
	MoovAtEnd bool
	// VideoSampleBytes is the constant size of each video frame in stsz.
	// Defaults to DefaultVideoSampleBytes.
	VideoSampleBytes int
}

// SparseFixtureInfo describes a generated sparse video file on disk.
type SparseFixtureInfo struct {
	Path           string
	LogicalSize    int64
	AllocatedBytes int64
	MoovOffset     int64
	MoovSize       int64
}

// BuildSparseMP4 writes a valid ISO BMFF MP4 file at dstPath whose logical size
// is at least opts.LogicalSize (default >= 2 GiB) while allocating only a few
// MiB of physical disk blocks via a sparse mdat hole. Codec descriptions (ftyp
// and video/audio stsd) and seed media bytes are extracted from corpusMP4Path
// (for example internal/videos/testdata/h264-gop12.mp4).
//
// Both faststart (ftyp + moov + mdat) and moov-at-end (ftyp + mdat + moov)
// layouts use a 64-bit largesize mdat header and 64-bit co64 chunk offset
// tables, with the final chunk placed past 2 GiB so 64-bit offsets are
// genuinely exercised.
func BuildSparseMP4(dstPath, corpusMP4Path string, opts SparseMP4Options) (SparseFixtureInfo, error) {
	if opts.LogicalSize <= 0 {
		opts.LogicalSize = DefaultLargeFileSize
	}
	if opts.Duration <= 0 {
		opts.Duration = DefaultLargeDuration
	}
	seconds := int(opts.Duration / time.Second)
	if seconds < 2 {
		return SparseFixtureInfo{}, fmt.Errorf("sparse MP4 duration must be >= 2s, got %s", opts.Duration)
	}
	videoSampleBytes := opts.VideoSampleBytes
	if videoSampleBytes <= 0 {
		videoSampleBytes = DefaultVideoSampleBytes
	}

	corpusData, err := os.ReadFile(corpusMP4Path)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("read corpus MP4 %s: %w", corpusMP4Path, err)
	}
	template, err := extractMP4Template(corpusData)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("parse corpus MP4 %s: %w", corpusMP4Path, err)
	}

	videoChunkBytes := mp4VideoFPS * videoSampleBytes
	audioChunkBytes := mp4AudioPerSec * defaultAudioSampleBytes
	oneSecBytes := int64(videoChunkBytes + audioChunkBytes)

	// Build moov once with placeholder 0 co64 offsets to learn its exact size
	// and the byte positions of both co64 tables (co64 width is fixed at 8B).
	moov, vidCo64Off, audCo64Off := buildSparseMoov(template, seconds, uint32(videoSampleBytes))
	const mdatHdrSize int64 = 16

	ftypLen := int64(len(template.ftypBox))
	moovLen := int64(len(moov))

	// Ensure mdat holds at least the front chunk, a sparse middle, and a tail
	// chunk, and that the total file size is >= opts.LogicalSize.
	minMdatPayload := 2*oneSecBytes + 4096
	targetMdatPayload := opts.LogicalSize - ftypLen - moovLen - mdatHdrSize
	if targetMdatPayload < minMdatPayload {
		targetMdatPayload = minMdatPayload
	}
	mdatBoxSize := mdatHdrSize + targetMdatPayload

	var moovOffset, mdatOffset int64
	if opts.MoovAtEnd {
		mdatOffset = ftypLen
		moovOffset = mdatOffset + mdatBoxSize
	} else {
		moovOffset = ftypLen
		mdatOffset = moovOffset + moovLen
	}

	mdatPayloadStart := mdatOffset + mdatHdrSize
	frontVidOff := mdatPayloadStart
	frontAudOff := frontVidOff + int64(videoChunkBytes)

	// Place a second real 1-second chunk at the end of mdat (> 2 GiB) so the
	// last chunk entry in co64 genuinely exercises 64-bit offsets above 2 GiB.
	tailVidOff := mdatPayloadStart + targetMdatPayload - oneSecBytes
	tailAudOff := tailVidOff + int64(videoChunkBytes)

	for i := range seconds {
		vOff, aOff := frontVidOff, frontAudOff
		if i == seconds-1 {
			vOff, aOff = tailVidOff, tailAudOff
		}
		binary.BigEndian.PutUint64(moov[vidCo64Off+i*8:], uint64(vOff))
		binary.BigEndian.PutUint64(moov[audCo64Off+i*8:], uint64(aOff))
	}

	// Build reusable 1-second payload chunk seeded with the corpus mdat bytes.
	oneSecBuf := make([]byte, oneSecBytes)
	if len(template.mdatSeed) > 0 {
		for off := 0; off < len(oneSecBuf); off += len(template.mdatSeed) {
			copy(oneSecBuf[off:], template.mdatSeed)
		}
	}

	var mdatHdr [mdatHdrSize]byte
	binary.BigEndian.PutUint32(mdatHdr[0:4], 1) // largesize marker
	copy(mdatHdr[4:8], "mdat")
	binary.BigEndian.PutUint64(mdatHdr[8:16], uint64(mdatBoxSize))

	totalSize := ftypLen + moovLen + mdatBoxSize

	f, err := os.Create(dstPath)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("create sparse MP4 %s: %w", dstPath, err)
	}
	defer f.Close()

	writeAt := func(off int64, data []byte) error {
		n, wErr := f.WriteAt(data, off)
		if wErr != nil {
			return wErr
		}
		if n != len(data) {
			return fmt.Errorf("short write at %d: %d/%d", off, n, len(data))
		}
		return nil
	}

	if err := writeAt(0, template.ftypBox); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write ftyp: %w", err)
	}
	if err := writeAt(mdatOffset, mdatHdr[:]); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write mdat header: %w", err)
	}
	if err := writeAt(frontVidOff, oneSecBuf); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write front mdat chunk: %w", err)
	}
	if err := writeAt(tailVidOff, oneSecBuf); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write tail mdat chunk: %w", err)
	}
	if err := writeAt(moovOffset, moov); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write moov: %w", err)
	}
	if err := f.Truncate(totalSize); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("truncate sparse MP4: %w", err)
	}
	if err := f.Close(); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("close sparse MP4: %w", err)
	}

	alloc, err := AllocatedBytes(dstPath)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("stat allocated bytes: %w", err)
	}
	return SparseFixtureInfo{
		Path:           dstPath,
		LogicalSize:    totalSize,
		AllocatedBytes: alloc,
		MoovOffset:     moovOffset,
		MoovSize:       moovLen,
	}, nil
}

// BuildSparseMPEGTS writes a valid MPEG-TS file at dstPath with logical size
// >= logicalSize (default DefaultLargeFileSize) while keeping physical disk
// usage small (~4.1 MiB) via a sparse hole across the middle.
//
// Front packets come from corpusTSPath (for example
// internal/videos/testdata/h264-aac.ts) so sprocket's front scan reads real
// PAT/PMT, H.264 SPS/PPS, and AAC ADTS headers. The final ~4.06 MiB is filled
// with valid 188-byte MPEG-TS null packets (PID 0x1FFF) followed by tail PES
// packets with timestamps shifted forward by 1 hour so sprocket's 4 MiB tail
// scan stays in sync and computes a realistic long duration without reading the
// sparse middle.
func BuildSparseMPEGTS(dstPath, corpusTSPath string, logicalSize int64) (SparseFixtureInfo, error) {
	if logicalSize <= 0 {
		logicalSize = DefaultLargeFileSize
	}
	corpus, err := os.ReadFile(corpusTSPath)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("read corpus TS %s: %w", corpusTSPath, err)
	}
	if len(corpus) < tsPacketSize*3 || len(corpus)%tsPacketSize != 0 {
		return SparseFixtureInfo{}, fmt.Errorf("corpus TS %s length %d is not a valid 188-byte packet stream", corpusTSPath, len(corpus))
	}

	// Repeat the corpus once at the front with timestamps shifted +2.5s so
	// sprocket's front scan observes >= 2s of DTS span (rateSpan) and stops
	// immediately after ~60 KiB instead of scanning into the sparse middle.
	frontSecond := make([]byte, len(corpus))
	copy(frontSecond, corpus)
	shiftTSPacketTimestamps(frontSecond, (2*tsClockRate)+(tsClockRate/2))
	frontPackets := make([]byte, 0, len(corpus)*2)
	frontPackets = append(frontPackets, corpus...)
	frontPackets = append(frontPackets, frontSecond...)

	// Align total size up to a 188-byte packet boundary.
	totalSize := ((logicalSize + tsPacketSize - 1) / tsPacketSize) * tsPacketSize
	minSize := int64(len(frontPackets)) + tsTailRegionBytes + int64(len(corpus))
	if totalSize < minSize {
		totalSize = ((minSize + tsPacketSize - 1) / tsPacketSize) * tsPacketSize
	}

	// Shift tail packet PES timestamps forward by 1 hour so the probed duration
	// reflects a large recording.
	tailPackets := make([]byte, len(corpus))
	copy(tailPackets, corpus)
	shiftTSPacketTimestamps(tailPackets, int64(DefaultLargeDuration/time.Second)*tsClockRate)

	tailEnd := totalSize - int64(len(tailPackets))
	tailFillStart := totalSize - tsTailRegionBytes
	// Align tailFillStart down to a 188-byte packet boundary.
	tailFillStart -= tailFillStart % tsPacketSize
	if tailFillStart < int64(len(frontPackets)) {
		tailFillStart = int64(len(frontPackets))
	}

	// Prepare a reusable 64 KiB-ish buffer of 188-byte MPEG-TS null packets
	// (PID 0x1FFF, payload only, 0xFF stuffing).
	const nullBufPackets = 256
	nullBuf := make([]byte, nullBufPackets*tsPacketSize)
	for i := range nullBufPackets {
		p := nullBuf[i*tsPacketSize : (i+1)*tsPacketSize]
		p[0] = tsSyncByte
		p[1] = 0x1f
		p[2] = 0xff
		p[3] = 0x10
		for j := 4; j < tsPacketSize; j++ {
			p[j] = 0xff
		}
	}

	f, err := os.Create(dstPath)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("create sparse TS %s: %w", dstPath, err)
	}
	defer f.Close()

	if _, err := f.WriteAt(frontPackets, 0); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write TS head packets: %w", err)
	}

	// Write null packets over the tail scan window [tailFillStart, tailEnd),
	// leaving [len(corpus), tailFillStart) as a sparse hole.
	for off := tailFillStart; off < tailEnd; {
		chunk := min(int64(len(nullBuf)), tailEnd-off)
		// Keep writes aligned to 188-byte packets.
		chunk -= chunk % tsPacketSize
		if chunk == 0 {
			break
		}
		if _, err := f.WriteAt(nullBuf[:chunk], off); err != nil {
			return SparseFixtureInfo{}, fmt.Errorf("write TS tail null packets at %d: %w", off, err)
		}
		off += chunk
	}

	if _, err := f.WriteAt(tailPackets, tailEnd); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("write TS tail PES packets: %w", err)
	}
	if err := f.Truncate(totalSize); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("truncate sparse TS: %w", err)
	}
	if err := f.Close(); err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("close sparse TS: %w", err)
	}

	alloc, err := AllocatedBytes(dstPath)
	if err != nil {
		return SparseFixtureInfo{}, fmt.Errorf("stat allocated bytes: %w", err)
	}
	return SparseFixtureInfo{
		Path:           dstPath,
		LogicalSize:    totalSize,
		AllocatedBytes: alloc,
	}, nil
}

// shiftTSPacketTimestamps advances PES PTS and DTS fields in 188-byte TS
// packets by deltaTicks on the 90 kHz 33-bit clock.
func shiftTSPacketTimestamps(buf []byte, deltaTicks int64) {
	for off := 0; off+tsPacketSize <= len(buf); off += tsPacketSize {
		pkt := buf[off : off+tsPacketSize]
		if pkt[0] != tsSyncByte {
			continue
		}
		start := pkt[1]&0x40 != 0
		pid := binary.BigEndian.Uint16(pkt[1:3]) & 0x1fff
		if !start || pid == 0 || pid == 0x1fff {
			continue
		}
		afc := (pkt[3] >> 4) & 0x03
		if afc&0x01 == 0 {
			continue
		}
		payloadOff := 4
		if afc&0x02 != 0 {
			adaptLen := int(pkt[4])
			payloadOff = 5 + adaptLen
			if payloadOff >= tsPacketSize {
				continue
			}
		}
		pes := pkt[payloadOff:]
		if len(pes) < 14 || pes[0] != 0 || pes[1] != 0 || pes[2] != 1 {
			continue
		}
		if pes[6]&0xc0 != 0x80 {
			continue
		}
		ptsDtsFlags := pes[7] >> 6
		hdrLen := int(pes[8])
		if 9+hdrLen > len(pes) {
			continue
		}
		if (ptsDtsFlags == 0x02 || ptsDtsFlags == 0x03) && hdrLen >= 5 {
			shiftFiveByteTS(pes[9:14], deltaTicks)
		}
		if ptsDtsFlags == 0x03 && hdrLen >= 10 {
			shiftFiveByteTS(pes[14:19], deltaTicks)
		}
	}
}

func shiftFiveByteTS(b []byte, deltaTicks int64) {
	raw := int64((b[0]>>1)&0x07)<<30 |
		int64(binary.BigEndian.Uint16(b[1:3])>>1)<<15 |
		int64(binary.BigEndian.Uint16(b[3:5])>>1)
	next := (raw + deltaTicks) % tsTimestampWrap
	if next < 0 {
		next += tsTimestampWrap
	}
	prefix := b[0] & 0xf0
	b[0] = prefix | byte(((next>>30)&0x07)<<1) | 0x01
	v1 := uint16(((next>>15)&0x7fff)<<1) | 0x01
	v2 := uint16((next&0x7fff)<<1) | 0x01
	binary.BigEndian.PutUint16(b[1:3], v1)
	binary.BigEndian.PutUint16(b[3:5], v2)
}

type mp4Template struct {
	ftypBox   []byte
	videoStsd []byte // full stsd box (header + payload)
	audioStsd []byte // full stsd box (header + payload)
	width     uint32
	height    uint32
	mdatSeed  []byte
}

func extractMP4Template(data []byte) (mp4Template, error) {
	var tmpl mp4Template
	var moovBody []byte
	for off := 0; off+8 <= len(data); {
		size, hdr, typ, err := readBoxHeader(data[off:])
		if err != nil {
			return mp4Template{}, err
		}
		end := off + int(size)
		if end > len(data) {
			return mp4Template{}, errors.New("truncated top-level MP4 box")
		}
		switch typ {
		case "ftyp":
			tmpl.ftypBox = append([]byte(nil), data[off:end]...)
		case "moov":
			moovBody = data[off+hdr : end]
		case "mdat":
			payload := data[off+hdr : end]
			if len(payload) > 64<<10 {
				payload = payload[:64<<10]
			}
			tmpl.mdatSeed = append([]byte(nil), payload...)
		}
		off = end
	}
	if len(tmpl.ftypBox) == 0 || len(moovBody) == 0 {
		return mp4Template{}, errors.New("corpus MP4 missing ftyp or moov")
	}

	walkBoxes(moovBody, func(typ string, _ []byte, body []byte) {
		if typ != "trak" {
			return
		}
		var handler string
		var stsdBox []byte
		var w, h uint32
		walkBoxes(body, func(ct string, _ []byte, cb []byte) {
			switch ct {
			case "tkhd":
				if len(cb) >= 84 {
					ver := cb[0]
					dimOff := 76
					if ver == 1 {
						dimOff = 88
					}
					if len(cb) >= dimOff+8 {
						w = binary.BigEndian.Uint32(cb[dimOff:]) >> 16
						h = binary.BigEndian.Uint32(cb[dimOff+4:]) >> 16
					}
				}
			case "mdia":
				walkBoxes(cb, func(mt string, _ []byte, mb []byte) {
					switch mt {
					case "hdlr":
						if len(mb) >= 12 {
							handler = string(mb[8:12])
						}
					case "minf":
						walkBoxes(mb, func(nt string, _ []byte, nb []byte) {
							if nt == "stbl" {
								walkBoxes(nb, func(st string, full []byte, _ []byte) {
									if st == "stsd" {
										stsdBox = append([]byte(nil), full...)
									}
								})
							}
						})
					}
				})
			}
		})
		switch handler {
		case "vide":
			tmpl.videoStsd = stsdBox
			if w > 0 && h > 0 {
				tmpl.width, tmpl.height = w, h
			}
		case "soun":
			tmpl.audioStsd = stsdBox
		}
	})

	if len(tmpl.videoStsd) == 0 {
		return mp4Template{}, errors.New("corpus MP4 missing video stsd")
	}
	if tmpl.width == 0 || tmpl.height == 0 {
		tmpl.width, tmpl.height = 128, 72
	}
	return tmpl, nil
}

func readBoxHeader(b []byte) (size int64, hdr int, typ string, err error) {
	if len(b) < 8 {
		return 0, 0, "", errors.New("short MP4 box header")
	}
	s32 := binary.BigEndian.Uint32(b[0:4])
	typ = string(b[4:8])
	switch s32 {
	case 0:
		return int64(len(b)), 8, typ, nil
	case 1:
		if len(b) < 16 {
			return 0, 0, "", errors.New("short 64-bit MP4 box header")
		}
		return int64(binary.BigEndian.Uint64(b[8:16])), 16, typ, nil
	default:
		if int(s32) < 8 {
			return 0, 0, "", errors.New("invalid MP4 box size")
		}
		return int64(s32), 8, typ, nil
	}
}

func walkBoxes(data []byte, fn func(typ string, full, body []byte)) {
	for off := 0; off+8 <= len(data); {
		size, hdr, typ, err := readBoxHeader(data[off:])
		if err != nil || size < int64(hdr) || off+int(size) > len(data) {
			return
		}
		end := off + int(size)
		fn(typ, data[off:end], data[off+hdr:end])
		off = end
	}
}

type mp4BoxBuilder struct {
	buf []byte
}

func (b *mp4BoxBuilder) open(typ string) int {
	start := len(b.buf)
	b.buf = append(b.buf, 0, 0, 0, 0)
	b.buf = append(b.buf, typ...)
	return start
}

func (b *mp4BoxBuilder) full(typ string, version uint8, flags uint32) int {
	start := b.open(typ)
	b.u32(uint32(version)<<24 | (flags & 0x00ffffff))
	return start
}

func (b *mp4BoxBuilder) close(start int) {
	binary.BigEndian.PutUint32(b.buf[start:], uint32(len(b.buf)-start))
}

func (b *mp4BoxBuilder) u16(v uint16) { b.buf = binary.BigEndian.AppendUint16(b.buf, v) }
func (b *mp4BoxBuilder) u32(v uint32) { b.buf = binary.BigEndian.AppendUint32(b.buf, v) }
func (b *mp4BoxBuilder) u64(v uint64) { b.buf = binary.BigEndian.AppendUint64(b.buf, v) }
func (b *mp4BoxBuilder) raw(p []byte) { b.buf = append(b.buf, p...) }
func (b *mp4BoxBuilder) zeros(n int)  { b.buf = append(b.buf, make([]byte, n)...) }

var mp4IdentityMatrix = [9]uint32{1 << 16, 0, 0, 0, 1 << 16, 0, 0, 0, 1 << 30}

func buildSparseMoov(tmpl mp4Template, seconds int, videoSampleSize uint32) (moov []byte, vidCo64Off, audCo64Off int) {
	var b mp4BoxBuilder
	movieDurationMs := uint64(seconds) * 1000

	moovStart := b.open("moov")

	// mvhd v1
	mvhd := b.full("mvhd", 1, 0)
	b.u64(0) // creation_time
	b.u64(0) // modification_time
	b.u32(1000)
	b.u64(movieDurationMs)
	b.u32(1 << 16) // rate 1.0
	b.u16(0x0100)  // volume
	b.zeros(10)
	for _, v := range mp4IdentityMatrix {
		b.u32(v)
	}
	b.zeros(24)
	nextTrackID := uint32(2)
	if len(tmpl.audioStsd) > 0 {
		nextTrackID = 3
	}
	b.u32(nextTrackID)
	b.close(mvhd)

	// Video track (ID 1)
	vidSamples := uint32(seconds * mp4VideoFPS)
	vidCo64Off = b.writeTrack(trackSpec{
		id:              1,
		handler:         "vide",
		movieDurationMs: movieDurationMs,
		timescale:       mp4VideoTimescale,
		mediaDuration:   uint64(vidSamples) * mp4VideoDelta,
		width:           tmpl.width,
		height:          tmpl.height,
		stsdBox:         tmpl.videoStsd,
		sampleCount:     vidSamples,
		sampleDelta:     mp4VideoDelta,
		samplesPerChunk: mp4VideoFPS,
		constSampleSize: videoSampleSize,
		chunkCount:      seconds,
		keyframeStride:  mp4VideoFPS,
	})

	// Audio track (ID 2), if corpus had one.
	if len(tmpl.audioStsd) > 0 {
		audSamples := uint32(seconds * mp4AudioPerSec)
		audCo64Off = b.writeTrack(trackSpec{
			id:              2,
			handler:         "soun",
			movieDurationMs: movieDurationMs,
			timescale:       mp4AudioTimescale,
			mediaDuration:   uint64(audSamples) * mp4AudioDelta,
			stsdBox:         tmpl.audioStsd,
			sampleCount:     audSamples,
			sampleDelta:     mp4AudioDelta,
			samplesPerChunk: mp4AudioPerSec,
			constSampleSize: defaultAudioSampleBytes,
			chunkCount:      seconds,
		})
	}

	b.close(moovStart)
	return b.buf, vidCo64Off, audCo64Off
}

type trackSpec struct {
	id              uint32
	handler         string
	movieDurationMs uint64
	timescale       uint32
	mediaDuration   uint64
	width           uint32
	height          uint32
	stsdBox         []byte
	sampleCount     uint32
	sampleDelta     uint32
	samplesPerChunk uint32
	constSampleSize uint32
	chunkCount      int
	keyframeStride  uint32
}

func (b *mp4BoxBuilder) writeTrack(s trackSpec) int {
	trak := b.open("trak")

	// tkhd v1 (flags = 3: enabled + in movie)
	tkhd := b.full("tkhd", 1, 3)
	b.u64(0)
	b.u64(0)
	b.u32(s.id)
	b.u32(0)
	b.u64(s.movieDurationMs)
	b.zeros(8)
	b.u16(0) // layer
	b.u16(0) // alternate_group
	if s.handler == "soun" {
		b.u16(0x0100)
	} else {
		b.u16(0)
	}
	b.u16(0)
	for _, v := range mp4IdentityMatrix {
		b.u32(v)
	}
	b.u32(s.width << 16)
	b.u32(s.height << 16)
	b.close(tkhd)

	mdia := b.open("mdia")

	mdhd := b.full("mdhd", 1, 0)
	b.u64(0)
	b.u64(0)
	b.u32(s.timescale)
	b.u64(s.mediaDuration)
	b.u16(0x55c4) // "und"
	b.u16(0)
	b.close(mdhd)

	hdlr := b.full("hdlr", 0, 0)
	b.u32(0)
	b.raw([]byte(s.handler))
	b.zeros(12)
	b.raw([]byte{0})
	b.close(hdlr)

	minf := b.open("minf")
	if s.handler == "soun" {
		smhd := b.full("smhd", 0, 0)
		b.zeros(4)
		b.close(smhd)
	} else {
		vmhd := b.full("vmhd", 0, 1)
		b.zeros(8)
		b.close(vmhd)
	}

	dinf := b.open("dinf")
	dref := b.full("dref", 0, 0)
	b.u32(1)
	urlBox := b.full("url ", 0, 1)
	b.close(urlBox)
	b.close(dref)
	b.close(dinf)

	stbl := b.open("stbl")
	b.raw(s.stsdBox)

	stts := b.full("stts", 0, 0)
	b.u32(1)
	b.u32(s.sampleCount)
	b.u32(s.sampleDelta)
	b.close(stts)

	if s.keyframeStride > 0 {
		stss := b.full("stss", 0, 0)
		syncCount := uint32(s.chunkCount)
		b.u32(syncCount)
		for i := range syncCount {
			b.u32(i*s.keyframeStride + 1)
		}
		b.close(stss)
	}

	stsc := b.full("stsc", 0, 0)
	b.u32(1)
	b.u32(1)
	b.u32(s.samplesPerChunk)
	b.u32(1)
	b.close(stsc)

	stsz := b.full("stsz", 0, 0)
	b.u32(s.constSampleSize)
	b.u32(s.sampleCount)
	b.close(stsz)

	co64 := b.full("co64", 0, 0)
	b.u32(uint32(s.chunkCount))
	co64EntriesOff := len(b.buf)
	b.zeros(s.chunkCount * 8)
	b.close(co64)

	b.close(stbl)
	b.close(minf)
	b.close(mdia)
	b.close(trak)

	return co64EntriesOff
}
