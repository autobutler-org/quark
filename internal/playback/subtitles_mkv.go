package playback

// cspell:ignore ebml vint vobsub dvbsub bzlib WEBVTT webvtt HDMV

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"io"
	"strings"
)

// Matroska element IDs used to list and extract subtitle tracks.
const (
	ebmlIDInfo                = 0x1549A966
	ebmlIDTimestampScale      = 0x2AD7B1
	ebmlIDTracks              = 0x1654AE6B
	ebmlIDTrackEntry          = 0xAE
	ebmlIDTrackNumber         = 0xD7
	ebmlIDTrackType           = 0x83
	ebmlIDFlagDefault         = 0x88
	ebmlIDFlagForced          = 0x55AA
	ebmlIDFlagHearingImpaired = 0x55AB
	ebmlIDDefaultDuration     = 0x23E383
	ebmlIDTrackName           = 0x536E
	ebmlIDLanguage            = 0x22B59C
	ebmlIDLanguageBCP47       = 0x22B59D
	ebmlIDCodecID             = 0x86
	ebmlIDCodecPrivate        = 0x63A2
	ebmlIDContentEncodings    = 0x6D80
	ebmlIDContentEncoding     = 0x6240
	ebmlIDContentEncodingType = 0x5033
	ebmlIDContentCompression  = 0x5034
	ebmlIDContentCompAlgo     = 0x4254
	ebmlIDContentCompSettings = 0x4255
	ebmlIDTimestamp           = 0xE7
	ebmlIDBlockGroup          = 0xA0
	ebmlIDBlock               = 0xA1
	ebmlIDBlockDuration       = 0x9B
	ebmlIDSimpleBlock         = 0xA3
	ebmlIDCues                = 0x1C53BB6B
	ebmlIDAttachments         = 0x1941A469
	ebmlIDTags                = 0x1254C367

	matroskaTrackTypeSubtitle = 0x11

	// maxTracksElementBytes bounds a Matroska Tracks element (including
	// CodecPrivate style headers for ASS tracks).
	maxTracksElementBytes = 2 << 20
	// maxInfoElementBytes bounds a Matroska Info element.
	maxInfoElementBytes = 64 << 10
	// maxMKVTrackEntries bounds total TrackEntry elements parsed in Tracks.
	maxMKVTrackEntries = 512
	// maxCompSettingsBytes bounds header-stripping prefix bytes.
	maxCompSettingsBytes = 1024
)

const (
	mkvCompNone           = -1
	mkvCompZlib           = 0
	mkvCompHeaderStripped = 3
)

// mkvSubtitleTrack holds the metadata needed both to list and to extract one
// Matroska/WebM subtitle track.
type mkvSubtitleTrack struct {
	EmbeddedSubtitle
	trackNumber       uint64
	codecID           string
	defaultDurationNs uint64
	assFormatFields   int
	compAlgo          int
	compSettings      []byte
}

// matroskaSubtitleTracks locates Tracks (and Info when wantInfo is set),
// following SeekHead when metadata sits after clusters, and parses every
// subtitle TrackEntry.
func (r *containerReader) matroskaSubtitleTracks(wantInfo bool) (tracks []mkvSubtitleTrack, timestampScale uint64, segment ebmlElement, ok bool, err error) {
	timestampScale = 1_000_000
	segment, ok, err = r.matroskaSegment()
	if !ok || err != nil {
		return nil, timestampScale, ebmlElement{}, false, err
	}
	end := segment.start + segment.size
	var tracksEl, infoEl ebmlElement
	var hasTracks, hasInfo bool
	seekPos := map[uint32]int64{}
	var targets []uint32
	if wantInfo {
		targets = []uint32{ebmlIDTracks, ebmlIDInfo}
	} else {
		targets = []uint32{ebmlIDTracks}
	}

	for off := segment.start; off < end; {
		e, err := r.element(off, end)
		if err != nil {
			return nil, timestampScale, segment, false, err
		}
		switch e.id {
		case ebmlIDTracks:
			if !hasTracks {
				tracksEl, hasTracks = e, true
			}
		case ebmlIDInfo:
			if wantInfo && !hasInfo {
				infoEl, hasInfo = e, true
			}
		case ebmlIDSeekHead:
			if len(seekPos) < len(targets) {
				found, err := r.seekElements(e, segment, targets...)
				if err != nil {
					return nil, timestampScale, segment, false, err
				}
				for id, pos := range found {
					if _, seen := seekPos[id]; !seen {
						seekPos[id] = pos
					}
				}
			}
		case ebmlIDCluster:
			// Stop scanning forward once clusters begin; rely on SeekHead for
			// metadata located after the clusters.
			off = end
			continue
		}
		if hasTracks && (!wantInfo || hasInfo) {
			break
		}
		if e.unknown {
			break
		}
		off = e.start + e.size
	}

	if !hasTracks {
		if pos, found := seekPos[ebmlIDTracks]; found {
			e, err := r.element(pos, end)
			if err != nil {
				return nil, timestampScale, segment, false, err
			}
			if e.id != ebmlIDTracks {
				return nil, timestampScale, segment, false, r.invalid("seek head points past tracks")
			}
			tracksEl, hasTracks = e, true
		}
	}
	if wantInfo && !hasInfo {
		if pos, found := seekPos[ebmlIDInfo]; found {
			e, err := r.element(pos, end)
			if err != nil {
				return nil, timestampScale, segment, false, err
			}
			if e.id != ebmlIDInfo {
				return nil, timestampScale, segment, false, r.invalid("seek head points past info")
			}
			infoEl, hasInfo = e, true
		}
	}
	if !hasTracks {
		return nil, timestampScale, segment, false, nil
	}
	if wantInfo && hasInfo {
		scale, err := r.matroskaTimestampScale(infoEl)
		if err != nil {
			return nil, timestampScale, segment, false, err
		}
		timestampScale = scale
	}
	tracks, err = r.matroskaParseTracks(tracksEl)
	if err != nil {
		return nil, timestampScale, segment, false, err
	}
	return tracks, timestampScale, segment, true, nil
}

// matroskaTimestampScale reads TimestampScale from an Info element, defaulting
// to 1_000_000 ns (1 ms) when absent.
func (r *containerReader) matroskaTimestampScale(infoEl ebmlElement) (uint64, error) {
	b, err := r.body(infoEl, maxInfoElementBytes)
	if err != nil {
		return 0, err
	}
	scale := uint64(1_000_000)
	err = r.children(b, func(id uint32, body []byte) error {
		if id == ebmlIDTimestampScale {
			v, ok := ebmlUint(body)
			if !ok || v == 0 {
				return r.invalid("invalid timestamp scale")
			}
			scale = v
		}
		return nil
	})
	return scale, err
}

// matroskaParseTracks reads every subtitle TrackEntry inside a Tracks element.
func (r *containerReader) matroskaParseTracks(tracksEl ebmlElement) ([]mkvSubtitleTrack, error) {
	b, err := r.body(tracksEl, maxTracksElementBytes)
	if err != nil {
		return nil, err
	}
	var tracks []mkvSubtitleTrack
	entries := 0
	err = r.children(b, func(id uint32, body []byte) error {
		if id != ebmlIDTrackEntry {
			return nil
		}
		entries++
		if entries > maxMKVTrackEntries {
			return r.invalid("too many tracks")
		}
		if len(tracks) >= maxSubtitleTracks {
			return nil
		}
		t, ok, err := r.matroskaTrackEntry(body, len(tracks)+1)
		if err != nil {
			return err
		}
		if ok {
			tracks = append(tracks, t)
		}
		return nil
	})
	return tracks, err
}

// matroskaTrackEntry parses one TrackEntry, returning ok=true when it is a
// subtitle track (TrackType == 0x11).
func (r *containerReader) matroskaTrackEntry(b []byte, index int) (mkvSubtitleTrack, bool, error) {
	var (
		trackNum       uint64
		trackType      uint64
		flagDefault    = true // Matroska spec default is 1.
		flagForced     bool
		flagHI         bool
		defaultDurNs   uint64
		name           string
		lang           string
		hasLang        bool
		langBCP47      string
		codecID        string
		codecPrivate   []byte
		compAlgo       = mkvCompNone
		compSettings   []byte
		unsupportedEnc bool
		encCount       int
	)
	err := r.children(b, func(id uint32, body []byte) error {
		switch id {
		case ebmlIDTrackNumber:
			if v, ok := ebmlUint(body); ok {
				trackNum = v
			}
		case ebmlIDTrackType:
			if v, ok := ebmlUint(body); ok {
				trackType = v
			}
		case ebmlIDFlagDefault:
			if v, ok := ebmlUint(body); ok {
				flagDefault = v != 0
			}
		case ebmlIDFlagForced:
			if v, ok := ebmlUint(body); ok {
				flagForced = v != 0
			}
		case ebmlIDFlagHearingImpaired:
			if v, ok := ebmlUint(body); ok {
				flagHI = v != 0
			}
		case ebmlIDDefaultDuration:
			if v, ok := ebmlUint(body); ok {
				defaultDurNs = v
			}
		case ebmlIDTrackName:
			name = clipSubtitleLabel(string(body))
		case ebmlIDLanguage:
			lang = string(bytes.TrimRight(body, "\x00"))
			hasLang = true
		case ebmlIDLanguageBCP47:
			langBCP47 = string(bytes.TrimRight(body, "\x00"))
		case ebmlIDCodecID:
			codecID = strings.TrimSpace(string(bytes.TrimRight(body, "\x00")))
		case ebmlIDCodecPrivate:
			codecPrivate = body
		case ebmlIDContentEncodings:
			return r.matroskaContentEncodings(body, &compAlgo, &compSettings, &unsupportedEnc, &encCount)
		}
		return nil
	})
	if err != nil {
		return mkvSubtitleTrack{}, false, err
	}
	if trackType != matroskaTrackTypeSubtitle || trackNum == 0 {
		return mkvSubtitleTrack{}, false, nil
	}
	codec, unavailable := classifyMKVSubtitleCodec(codecID)
	if unsupportedEnc || encCount > 1 {
		unavailable = true
	}
	// LanguageBCP47 takes precedence over Language; per Matroska spec, when
	// neither element is written, Language defaults to "eng".
	var normalizedLang string
	switch {
	case langBCP47 != "":
		normalizedLang = containerLanguageTag(langBCP47)
	case hasLang:
		normalizedLang = containerLanguageTag(lang)
	default:
		normalizedLang = "en"
	}
	return mkvSubtitleTrack{
		EmbeddedSubtitle: EmbeddedSubtitle{
			Track:           index,
			Language:        normalizedLang,
			Label:           name,
			Codec:           codec,
			Default:         flagDefault,
			Forced:          flagForced,
			HearingImpaired: flagHI,
			Unavailable:     unavailable,
		},
		trackNumber:       trackNum,
		codecID:           codecID,
		defaultDurationNs: defaultDurNs,
		assFormatFields:   parseAssFormatFieldCount(codecPrivate),
		compAlgo:          compAlgo,
		compSettings:      compSettings,
	}, true, nil
}

// matroskaContentEncodings reads ContentEncodings on a subtitle track.
// Encryption or any compression other than zlib (0) or header stripping (3)
// marks the track unavailable.
func (r *containerReader) matroskaContentEncodings(b []byte, compAlgo *int, compSettings *[]byte, unsupported *bool, count *int) error {
	return r.children(b, func(id uint32, encBody []byte) error {
		if id != ebmlIDContentEncoding {
			return nil
		}
		*count++
		encType := uint64(0)
		algo := uint64(0) // Matroska spec default ContentCompAlgo is 0 (zlib).
		hasComp := false
		var settings []byte
		err := r.children(encBody, func(id uint32, body []byte) error {
			switch id {
			case ebmlIDContentEncodingType:
				if v, ok := ebmlUint(body); ok {
					encType = v
				}
			case ebmlIDContentCompression:
				hasComp = true
				return r.children(body, func(id uint32, cBody []byte) error {
					switch id {
					case ebmlIDContentCompAlgo:
						if v, ok := ebmlUint(cBody); ok {
							algo = v
						}
					case ebmlIDContentCompSettings:
						if len(cBody) > maxCompSettingsBytes {
							*unsupported = true
							return nil
						}
						settings = append([]byte(nil), cBody...)
					}
					return nil
				})
			}
			return nil
		})
		if err != nil {
			return err
		}
		if encType != 0 {
			*unsupported = true
			return nil
		}
		if hasComp {
			switch algo {
			case mkvCompZlib:
				*compAlgo = mkvCompZlib
			case mkvCompHeaderStripped:
				*compAlgo = mkvCompHeaderStripped
				*compSettings = settings
			default:
				*unsupported = true
			}
		}
		return nil
	})
}

// classifyMKVSubtitleCodec maps a Matroska CodecID to its normalized codec
// name and whether it is unavailable as text.
func classifyMKVSubtitleCodec(codecID string) (codec string, unavailable bool) {
	switch strings.ToUpper(codecID) {
	case "S_TEXT/UTF8", "S_TEXT/ASCII":
		return "srt", false
	case "S_TEXT/ASS", "S_ASS":
		return "ass", false
	case "S_TEXT/SSA", "S_SSA":
		return "ssa", false
	case "S_TEXT/WEBVTT":
		return "webvtt", false
	case "S_HDMV/PGS":
		return "pgs", true
	case "S_VOBSUB", "S_VOBSUB/ZLIB":
		return "vobsub", true
	case "S_DVBSUB":
		return "dvbsub", true
	default:
		name := strings.ToLower(strings.TrimPrefix(strings.ToUpper(codecID), "S_"))
		if name == "" {
			name = "unknown"
		}
		return name, true
	}
}

// parseAssFormatFieldCount reads the [Events] Format: line in an ASS/SSA
// CodecPrivate header to count fields in a Matroska block (ReadOrder replaces
// Start and End, so Matroska carries len(fields)-1 fields). Returns 9 when no
// [Events] Format: line is found.
func parseAssFormatFieldCount(codecPrivate []byte) int {
	if len(codecPrivate) == 0 {
		return 9
	}
	inEvents := false
	for _, raw := range strings.Split(strings.ReplaceAll(string(codecPrivate), "\r", ""), "\n") {
		line := strings.TrimSpace(raw)
		if strings.HasPrefix(line, "[") {
			inEvents = strings.EqualFold(line, "[events]")
			continue
		}
		if !inEvents {
			continue
		}
		if key, val, ok := strings.Cut(line, ":"); ok && strings.EqualFold(strings.TrimSpace(key), "format") {
			count := len(strings.Split(val, ","))
			// Standard ASS has 10 fields (Layer,Start,End,...,Text); in MKV
			// blocks Start & End are omitted and ReadOrder is prepended -> 9.
			if count >= 3 {
				return count - 1
			}
		}
	}
	return 9
}

// isMKVTopLevelID reports whether id is a Segment-level element ID that ends
// an unknown-size Cluster.
func isMKVTopLevelID(id uint32) bool {
	switch id {
	case ebmlIDSeekHead, ebmlIDInfo, ebmlIDCluster, ebmlIDTracks, ebmlIDCues, ebmlIDAttachments, ebmlIDChapters, ebmlIDTags:
		return true
	}
	return false
}

// matroskaExtractSubtitle walks the Segment's Clusters and streams every block
// belonging to 1-based subtitle track into dst as WebVTT. Non-matching blocks
// are skipped by reading only their short header without reading payload bytes.
func (r *containerReader) matroskaExtractSubtitle(ctx context.Context, dst io.Writer, track int) error {
	tracks, timestampScale, segment, ok, err := r.matroskaSubtitleTracks(true)
	if err != nil {
		return err
	}
	if !ok || track < 1 || track > len(tracks) {
		return ErrTrackNotFound
	}
	target := tracks[track-1]
	if target.Unavailable {
		return ErrTrackUnavailable
	}
	vtt := newVTTWriter(dst)
	if err := vtt.writeHeader(); err != nil {
		return err
	}
	segEnd := segment.start + segment.size
	for off := segment.start; off < segEnd; {
		if err := ctx.Err(); err != nil {
			return err
		}
		e, err := r.element(off, segEnd)
		if err != nil {
			return err
		}
		if e.id == ebmlIDCluster {
			nextOff, err := r.matroskaExtractCluster(ctx, e, target, timestampScale, vtt)
			if err != nil {
				return err
			}
			off = nextOff
			continue
		}
		if e.unknown {
			break
		}
		off = e.start + e.size
	}
	return vtt.flush()
}

// matroskaExtractCluster scans one Cluster's blocks, streaming cues for target
// and returning the file offset where the next Segment child begins.
func (r *containerReader) matroskaExtractCluster(
	ctx context.Context,
	cluster ebmlElement,
	target mkvSubtitleTrack,
	timestampScale uint64,
	vtt *vttWriter,
) (int64, error) {
	clusterEnd := cluster.start + cluster.size
	var clusterTs uint64
	for off := cluster.start; off < clusterEnd; {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		e, err := r.element(off, clusterEnd)
		if err != nil {
			return 0, err
		}
		if cluster.unknown && isMKVTopLevelID(e.id) {
			return off, nil
		}
		switch e.id {
		case ebmlIDTimestamp:
			b, err := r.body(e, 8)
			if err != nil {
				return 0, err
			}
			if v, ok := ebmlUint(b); ok {
				clusterTs = v
			}
		case ebmlIDSimpleBlock:
			if err := r.matroskaHandleBlock(e, clusterTs, 0, false, target, timestampScale, vtt); err != nil {
				return 0, err
			}
		case ebmlIDBlockGroup:
			if err := r.matroskaExtractBlockGroup(e, clusterTs, target, timestampScale, vtt); err != nil {
				return 0, err
			}
		}
		if e.unknown {
			return clusterEnd, nil
		}
		off = e.start + e.size
	}
	return clusterEnd, nil
}

// matroskaExtractBlockGroup inspects one BlockGroup, reading its Block payload
// only if its track number matches target.
func (r *containerReader) matroskaExtractBlockGroup(
	group ebmlElement,
	clusterTs uint64,
	target mkvSubtitleTrack,
	timestampScale uint64,
	vtt *vttWriter,
) error {
	if group.unknown {
		return nil
	}
	groupEnd := group.start + group.size
	var (
		hasMatch    bool
		blockEl     ebmlElement
		duration    uint64
		hasDuration bool
	)
	for off := group.start; off < groupEnd; {
		e, err := r.element(off, groupEnd)
		if err != nil {
			return err
		}
		switch e.id {
		case ebmlIDBlock:
			match, err := r.matroskaBlockMatchesTrack(e, target.trackNumber)
			if err != nil {
				return err
			}
			if !match {
				return nil
			}
			hasMatch = true
			blockEl = e
		case ebmlIDBlockDuration:
			b, err := r.body(e, 8)
			if err != nil {
				return err
			}
			if v, ok := ebmlUint(b); ok {
				duration, hasDuration = v, true
			}
		}
		if e.unknown {
			break
		}
		off = e.start + e.size
	}
	if !hasMatch {
		return nil
	}
	return r.matroskaHandleBlock(blockEl, clusterTs, duration, hasDuration, target, timestampScale, vtt)
}

// matroskaBlockMatchesTrack peeks only the track VINT at the start of a Block
// or SimpleBlock element so non-matching video/audio frames are skipped
// without reading their payload.
func (r *containerReader) matroskaBlockMatchesTrack(block ebmlElement, wantTrack uint64) (bool, error) {
	if block.unknown || block.size < 4 {
		return false, nil
	}
	peek, err := r.read(block.start, min(8, block.size))
	if err != nil {
		return false, err
	}
	trackNum, _, _, ok := ebmlVint(peek, 8, false)
	return ok && trackNum == wantTrack, nil
}

// matroskaHandleBlock decodes a Block or SimpleBlock for target and writes its
// WebVTT cue to vtt.
func (r *containerReader) matroskaHandleBlock(
	block ebmlElement,
	clusterTs uint64,
	blockDur uint64,
	hasDur bool,
	target mkvSubtitleTrack,
	timestampScale uint64,
	vtt *vttWriter,
) error {
	match, err := r.matroskaBlockMatchesTrack(block, target.trackNumber)
	if err != nil || !match {
		return err
	}
	if block.size > maxSubtitleSampleBytes+16 {
		return r.invalid("subtitle block too large")
	}
	raw, err := r.read(block.start, block.size)
	if err != nil {
		return err
	}
	_, trackLen, _, ok := ebmlVint(raw, 8, false)
	if !ok || len(raw) < trackLen+3 {
		return r.invalid("subtitle block too short")
	}
	relTime := int64(int16(binary.BigEndian.Uint16(raw[trackLen : trackLen+2])))
	flags := raw[trackLen+2]
	// Lacing (bits 1-2) is not expected on text subtitle blocks; skip laced
	// payloads cleanly rather than emitting garbled frames.
	if (flags>>1)&0x03 != 0 {
		return nil
	}
	payload := raw[trackLen+3:]
	payload, err = r.matroskaDecodePayload(payload, target)
	if err != nil {
		return err
	}
	startTicks := int64(clusterTs) + relTime
	if startTicks < 0 {
		return nil
	}
	startMs, ok := mkvTicksToMs(uint64(startTicks), timestampScale)
	if !ok {
		return nil
	}
	var durMs int64
	switch {
	case hasDur:
		durMs, ok = mkvTicksToMs(blockDur, timestampScale)
		if !ok {
			return nil
		}
	case target.defaultDurationNs > 0:
		durMs = int64(target.defaultDurationNs / 1_000_000)
	default:
		durMs = defaultCueDurationMs
	}
	if durMs <= 0 {
		return nil
	}
	text := formatMKVCueText(target, payload)
	if text == "" {
		return nil
	}
	return vtt.writeCue(startMs, startMs+durMs, text)
}

// matroskaDecodePayload applies ContentCompression decoding (zlib or header
// stripping) with strict output bounds.
func (r *containerReader) matroskaDecodePayload(payload []byte, target mkvSubtitleTrack) ([]byte, error) {
	switch target.compAlgo {
	case mkvCompNone:
		return payload, nil
	case mkvCompHeaderStripped:
		if len(target.compSettings)+len(payload) > maxSubtitleSampleBytes {
			return nil, r.invalid("decoded subtitle block too large")
		}
		out := make([]byte, 0, len(target.compSettings)+len(payload))
		out = append(out, target.compSettings...)
		out = append(out, payload...)
		return out, nil
	case mkvCompZlib:
		zr, err := zlib.NewReader(bytes.NewReader(payload))
		if err != nil {
			return nil, r.invalid("bad zlib subtitle block")
		}
		defer zr.Close()
		out, err := io.ReadAll(io.LimitReader(zr, maxSubtitleSampleBytes+1))
		if err != nil {
			return nil, r.invalid("corrupt zlib subtitle block")
		}
		if len(out) > maxSubtitleSampleBytes {
			return nil, r.invalid("decompressed subtitle block too large")
		}
		return out, nil
	default:
		return nil, ErrTrackUnavailable
	}
}

// formatMKVCueText converts one decoded Matroska block payload to cue text
// according to its CodecID.
func formatMKVCueText(target mkvSubtitleTrack, payload []byte) string {
	switch target.Codec {
	case "ass", "ssa":
		return cleanAssBlockText(string(payload), target.assFormatFields)
	default:
		return string(payload)
	}
}

// mkvTicksToMs converts Matroska ticks scaled by timestampScale (nanoseconds
// per tick) into milliseconds without uint64 overflow.
func mkvTicksToMs(ticks, timestampScale uint64) (int64, bool) {
	if timestampScale == 0 {
		return 0, false
	}
	// ms = ticks * timestampScale / 1_000_000
	const nsPerMs = 1_000_000
	qScale, rScale := timestampScale/nsPerMs, timestampScale%nsPerMs
	if qScale > 0 && ticks > maxSubtitleMs/qScale {
		return 0, false
	}
	ms := ticks * qScale
	// For the remainder part: ticks * rScale / 1_000_000.
	qTicks, rTicks := ticks/nsPerMs, ticks%nsPerMs
	if rScale > 0 && qTicks > maxSubtitleMs/rScale {
		return 0, false
	}
	ms += qTicks*rScale + (rTicks*rScale)/nsPerMs
	if ms > maxSubtitleMs {
		return 0, false
	}
	return int64(ms), true
}
