package playback

// cspell:ignore trak traks tref tkhd mdia mdhd hdlr minf stbl stsd stts stsz stsc stco sbtl subt subp udta mvhd elng edts elst wvtt vttc vtte payl vobsub muxers subtitlehandler texthandler gpac fourcc webvtt

import (
	"context"
	"encoding/binary"
	"io"
	"math"
	"strings"
)

const (
	// maxStsdBytes bounds an MP4 stsd sample description box.
	maxStsdBytes = 64 << 10
	// maxElstEntries bounds an MP4 edit list box.
	maxElstEntries = 256
	// maxTrackNameBytes bounds an MP4 track name or elng box.
	maxTrackNameBytes = 1024
)

// mp4SubtitleTrack holds the parsed metadata and box locations for one
// subtitle track inside an MP4 file.
type mp4SubtitleTrack struct {
	EmbeddedSubtitle
	stbl         mp4Box
	sampleCodec  string // "tx3g", "text", "wvtt"
	timescale    uint64
	editOffsetMs int64
}

// mp4GenericHandlerNames are placeholder hdlr names written by muxers when no
// track title was supplied; they are ignored so the picker does not display
// technical handler names as track titles.
var mp4GenericHandlerNames = map[string]bool{
	"subtitlehandler":             true,
	"texthandler":                 true,
	"core media text":             true,
	"timed text media handler":    true,
	"gpac streaming text handler": true,
	"subtitle":                    true,
	"subtitles":                   true,
	"text":                        true,
}

// mp4ChapterTrackIDs collects every track ID named by any trak's tref/chap
// box so chapter tracks are never listed as subtitle tracks.
func (r *containerReader) mp4ChapterTrackIDs(traks []mp4Box) (map[uint32]bool, error) {
	ids := map[uint32]bool{}
	for _, trak := range traks {
		chap, ok, err := r.path(trak, "tref", "chap")
		if err != nil {
			return nil, err
		}
		if !ok {
			continue
		}
		n := min((chap.end-chap.start)/4, 64)
		if n <= 0 {
			continue
		}
		b, err := r.read(chap.start, n*4)
		if err != nil {
			return nil, err
		}
		for i := range n {
			id := binary.BigEndian.Uint32(b[i*4:])
			if id != 0 {
				ids[id] = true
			}
		}
	}
	return ids, nil
}

// mp4MovieTimescale returns the timescale in mvhd, or 0 when absent/invalid.
func (r *containerReader) mp4MovieTimescale(mvhd *mp4Box) (uint64, error) {
	if mvhd == nil {
		return 0, nil
	}
	if mvhd.end-mvhd.start < 16 {
		return 0, nil
	}
	b, err := r.read(mvhd.start, min(24, mvhd.end-mvhd.start))
	if err != nil {
		return 0, err
	}
	if b[0] == 1 {
		if len(b) < 24 {
			return 0, nil
		}
		return uint64(binary.BigEndian.Uint32(b[20:24])), nil
	}
	return uint64(binary.BigEndian.Uint32(b[12:16])), nil
}

// mp4EditOffsetMs reads a leading empty edit (media_time == -1) in
// trak/edts/elst, converting its segment_duration using movieScale.
func (r *containerReader) mp4EditOffsetMs(trak mp4Box, movieScale uint64) (int64, error) {
	if movieScale == 0 {
		return 0, nil
	}
	elst, ok, err := r.path(trak, "edts", "elst")
	if !ok || err != nil {
		return 0, err
	}
	if elst.end-elst.start < 8 {
		return 0, nil
	}
	head, err := r.read(elst.start, 8)
	if err != nil {
		return 0, err
	}
	version := head[0]
	count := binary.BigEndian.Uint32(head[4:8])
	if count == 0 || count > maxElstEntries {
		return 0, nil
	}
	entrySize := int64(12)
	if version == 1 {
		entrySize = 20
	}
	if elst.end-elst.start < 8+entrySize {
		return 0, nil
	}
	entry, err := r.read(elst.start+8, entrySize)
	if err != nil {
		return 0, err
	}
	var segDur uint64
	var mediaTime int64
	if version == 1 {
		segDur = binary.BigEndian.Uint64(entry[0:8])
		mediaTime = int64(binary.BigEndian.Uint64(entry[8:16]))
	} else {
		segDur = uint64(binary.BigEndian.Uint32(entry[0:4]))
		mediaTime = int64(int32(binary.BigEndian.Uint32(entry[4:8])))
	}
	if mediaTime != -1 {
		return 0, nil
	}
	ms, ok := subtitleUnitsToMs(segDur, movieScale)
	if !ok {
		return 0, nil
	}
	return ms, nil
}

// mp4SubtitleTracks inspects moov/trak boxes and lists every subtitle track in
// container order, excluding chapter tracks referenced by tref/chap.
func (r *containerReader) mp4SubtitleTracks() ([]mp4SubtitleTrack, error) {
	traks, _, mvhd, ok, err := r.moovChildren()
	if !ok || err != nil {
		return nil, err
	}
	chapterIDs, err := r.mp4ChapterTrackIDs(traks)
	if err != nil {
		return nil, err
	}
	movieScale, err := r.mp4MovieTimescale(mvhd)
	if err != nil {
		return nil, err
	}
	var tracks []mp4SubtitleTrack
	for _, trak := range traks {
		if len(tracks) >= maxSubtitleTracks {
			break
		}
		id, hasID, err := r.trackID(trak)
		if err != nil {
			return nil, err
		}
		if hasID && chapterIDs[id] {
			continue
		}
		track, ok, err := r.mp4ReadSubtitleTrak(trak, movieScale, len(tracks)+1)
		if err != nil {
			return nil, err
		}
		if ok {
			tracks = append(tracks, track)
		}
	}
	return tracks, nil
}

// mp4ReadSubtitleTrak parses one trak box if it is a subtitle track.
func (r *containerReader) mp4ReadSubtitleTrak(trak mp4Box, movieScale uint64, index int) (mp4SubtitleTrack, bool, error) {
	mdia, ok, err := r.child(trak, "mdia")
	if !ok || err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	hdlr, ok, err := r.child(mdia, "hdlr")
	if !ok || err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	if hdlr.end-hdlr.start < 12 {
		return mp4SubtitleTrack{}, false, r.invalid("hdlr too short")
	}
	handlerHead, err := r.read(hdlr.start, 12)
	if err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	handlerType := string(handlerHead[8:12])
	switch handlerType {
	case "sbtl", "subt", "text", "subp":
	default:
		return mp4SubtitleTrack{}, false, nil
	}
	stbl, ok, err := r.path(mdia, "minf", "stbl")
	if !ok || err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	entryName, forced, hasEntry, err := r.mp4SubtitleSampleEntry(stbl)
	if err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	if !hasEntry {
		return mp4SubtitleTrack{}, false, nil
	}
	codec, sampleCodec, unavailable, ok := classifyMP4SubtitleCodec(handlerType, entryName)
	if !ok {
		return mp4SubtitleTrack{}, false, nil
	}
	scale, lang, err := r.mp4MediaHeader(mdia)
	if err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	if elng, ok, err := r.mp4ExtendedLanguage(mdia); err != nil {
		return mp4SubtitleTrack{}, false, err
	} else if ok {
		lang = elng
	}
	label, err := r.mp4TrackLabel(trak, hdlr)
	if err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	editOffsetMs, err := r.mp4EditOffsetMs(trak, movieScale)
	if err != nil {
		return mp4SubtitleTrack{}, false, err
	}
	return mp4SubtitleTrack{
		EmbeddedSubtitle: EmbeddedSubtitle{
			Track:       index,
			Language:    lang,
			Label:       label,
			Codec:       codec,
			Forced:      forced,
			Unavailable: unavailable,
		},
		stbl:         stbl,
		sampleCodec:  sampleCodec,
		timescale:    scale,
		editOffsetMs: editOffsetMs,
	}, true, nil
}

// classifyMP4SubtitleCodec maps an MP4 handler type and stsd sample entry fourcc
// to a normalized codec name, internal extractor codec, and availability flag.
func classifyMP4SubtitleCodec(handlerType, entryName string) (codec, sampleCodec string, unavailable, ok bool) {
	switch entryName {
	case "tx3g", "text":
		return "mov_text", entryName, false, true
	case "wvtt":
		return "webvtt", "wvtt", false, true
	case "mp4s":
		if handlerType == "text" {
			return "", "", false, false
		}
		return "vobsub", "", true, true
	case "c608":
		return "cea608", "", true, true
	case "c708":
		return "cea708", "", true, true
	default:
		if handlerType == "text" {
			return "", "", false, false
		}
		return strings.ToLower(strings.TrimSpace(entryName)), "", true, true
	}
}

// mp4SubtitleSampleEntry reads the first sample entry inside stbl/stsd and
// reports its 4-character type and whether tx3g marks all samples forced.
func (r *containerReader) mp4SubtitleSampleEntry(stbl mp4Box) (entryName string, forced, ok bool, err error) {
	stsd, found, err := r.child(stbl, "stsd")
	if !found || err != nil {
		return "", false, false, err
	}
	if stsd.end-stsd.start < 16 {
		return "", false, false, r.invalid("stsd too short")
	}
	head, err := r.read(stsd.start, 8)
	if err != nil {
		return "", false, false, err
	}
	if binary.BigEndian.Uint32(head[4:8]) == 0 {
		return "", false, false, nil
	}
	entryEnd := min(stsd.end, stsd.start+maxStsdBytes)
	var innerErr error
	err = r.eachBox(stsd.start+8, entryEnd, func(b mp4Box) bool {
		entryName = b.name
		ok = true
		if b.name == "tx3g" && b.end-b.start >= 12 {
			body, readErr := r.read(b.start, 12)
			if readErr != nil {
				innerErr = readErr
				return false
			}
			displayFlags := binary.BigEndian.Uint32(body[8:12])
			forced = displayFlags&0x40000000 != 0
		}
		return false
	})
	if err == nil {
		err = innerErr
	}
	return entryName, forced, ok && err == nil, err
}

// mp4MediaHeader reads timescale and the packed 3x5-bit ISO 639-2 language
// from mdia/mdhd.
func (r *containerReader) mp4MediaHeader(mdia mp4Box) (scale uint64, lang string, err error) {
	mdhd, ok, err := r.child(mdia, "mdhd")
	if !ok || err != nil {
		return 0, "", r.orInvalid(err, "track has no mdhd")
	}
	b, err := r.read(mdhd.start, min(36, mdhd.end-mdhd.start))
	if err != nil {
		return 0, "", err
	}
	if len(b) < 22 {
		return 0, "", r.invalid("mdhd too short")
	}
	var rawScale uint32
	var packed uint16
	if b[0] == 1 {
		if len(b) < 34 {
			return 0, "", r.invalid("mdhd too short")
		}
		rawScale = binary.BigEndian.Uint32(b[20:24])
		packed = binary.BigEndian.Uint16(b[32:34])
	} else {
		rawScale = binary.BigEndian.Uint32(b[12:16])
		packed = binary.BigEndian.Uint16(b[20:22])
	}
	if rawScale == 0 {
		return 0, "", r.invalid("zero timescale")
	}
	return uint64(rawScale), decodeMP4Language(packed), nil
}

// decodeMP4Language unpacks the 3x5-bit ISO 639-2/T language field in mdhd.
func decodeMP4Language(packed uint16) string {
	c1 := (packed >> 10) & 0x1F
	c2 := (packed >> 5) & 0x1F
	c3 := packed & 0x1F
	if c1 < 1 || c1 > 26 || c2 < 1 || c2 > 26 || c3 < 1 || c3 > 26 {
		return ""
	}
	raw := string([]byte{byte(c1 + 0x60), byte(c2 + 0x60), byte(c3 + 0x60)})
	return containerLanguageTag(raw)
}

// mp4ExtendedLanguage reads mdia/elng (BCP-47 extended language tag) when
// present.
func (r *containerReader) mp4ExtendedLanguage(mdia mp4Box) (string, bool, error) {
	elng, ok, err := r.child(mdia, "elng")
	if !ok || err != nil {
		return "", false, err
	}
	if elng.end-elng.start <= 4 {
		return "", false, nil
	}
	n := min(elng.end-elng.start-4, maxTrackNameBytes)
	b, err := r.read(elng.start+4, n)
	if err != nil {
		return "", false, err
	}
	tag := containerLanguageTag(string(b))
	return tag, tag != "", nil
}

// mp4TrackLabel reads a track's human title from trak/udta/name, falling back
// to the hdlr name when it is not a generic muxer placeholder.
func (r *containerReader) mp4TrackLabel(trak, hdlr mp4Box) (string, error) {
	if nameBox, ok, err := r.path(trak, "udta", "name"); err != nil {
		return "", err
	} else if ok && nameBox.end > nameBox.start {
		n := min(nameBox.end-nameBox.start, maxTrackNameBytes)
		b, err := r.read(nameBox.start, n)
		if err != nil {
			return "", err
		}
		if label := clipSubtitleLabel(string(b)); label != "" {
			return label, nil
		}
	}
	if hdlr.end-hdlr.start <= 24 {
		return "", nil
	}
	n := min(hdlr.end-hdlr.start-24, maxTrackNameBytes)
	b, err := r.read(hdlr.start+24, n)
	if err != nil {
		return "", err
	}
	// QuickTime writes a Pascal length byte before the hdlr string; ISO BMFF
	// writes a null-terminated C string.
	if len(b) > 1 && int(b[0]) == len(b)-1 && b[len(b)-1] != 0 {
		b = b[1:]
	}
	if idx := strings.IndexByte(string(b), 0); idx >= 0 {
		b = b[:idx]
	}
	label := clipSubtitleLabel(string(b))
	if mp4GenericHandlerNames[strings.ToLower(label)] {
		return "", nil
	}
	return label, nil
}

// mp4ExtractSubtitle streams the 1-based subtitle track from an MP4 file into
// dst as WebVTT.
func (r *containerReader) mp4ExtractSubtitle(ctx context.Context, dst io.Writer, track int) error {
	tracks, err := r.mp4SubtitleTracks()
	if err != nil {
		return err
	}
	if track < 1 || track > len(tracks) {
		return ErrTrackNotFound
	}
	target := tracks[track-1]
	if target.Unavailable {
		return ErrTrackUnavailable
	}
	tables, err := r.sampleTables(target.stbl, maxSubtitleSamples)
	if err != nil {
		return err
	}
	vtt := newVTTWriter(dst)
	if err := vtt.writeHeader(); err != nil {
		return err
	}
	if tables.sampleCount == 0 {
		return vtt.flush()
	}

	// Iterate samples lazily over stts (times) and stsc/stco (offsets) so we
	// do not materialize extra full-length slices.
	sttsIdx, sttsRem := 0, uint32(0)
	if len(tables.durations) > 0 {
		sttsRem = tables.durations[0][0]
	}
	var timeUnits uint64
	chunkRun := 0
	sampleIdx := 0

	for chunkIdx, chunkOff := range tables.chunks {
		if sampleIdx >= tables.sampleCount {
			break
		}
		for chunkRun+1 < len(tables.chunkRuns) && int64(tables.chunkRuns[chunkRun+1][0]) <= int64(chunkIdx+1) {
			chunkRun++
		}
		if chunkRun >= len(tables.chunkRuns) || int64(tables.chunkRuns[chunkRun][0]) > int64(chunkIdx+1) {
			return r.invalid("chunk has no samples-per-chunk entry")
		}
		if chunkOff > math.MaxInt64/2 {
			return r.invalid("chunk offset too large")
		}
		at := int64(chunkOff)
		perChunk := min(int(tables.chunkRuns[chunkRun][1]), tables.sampleCount-sampleIdx)
		for range perChunk {
			if err := ctx.Err(); err != nil {
				return err
			}
			for sttsRem == 0 && sttsIdx+1 < len(tables.durations) {
				sttsIdx++
				sttsRem = tables.durations[sttsIdx][0]
			}
			if sttsRem == 0 {
				return vtt.flush()
			}
			dur := uint64(tables.durations[sttsIdx][1])
			sttsRem--

			sampleStart := timeUnits
			timeUnits += dur
			sampleSize := int64(tables.size(sampleIdx))
			sampleIdx++

			if dur > 0 && sampleSize > 0 {
				startMs, okStart := subtitleUnitsToMs(sampleStart, target.timescale)
				endMs, okEnd := subtitleUnitsToMs(timeUnits, target.timescale)
				if okStart && okEnd {
					text, err := r.mp4SubtitleSampleText(target.sampleCodec, at, sampleSize)
					if err != nil {
						return err
					}
					if text != "" {
						if err := vtt.writeCue(startMs+target.editOffsetMs, endMs+target.editOffsetMs, text); err != nil {
							return err
						}
					}
				}
			}
			at += sampleSize
		}
	}
	return vtt.flush()
}

// mp4SubtitleSampleText reads one subtitle sample payload according to its
// stsd sample entry codec.
func (r *containerReader) mp4SubtitleSampleText(sampleCodec string, off, size int64) (string, error) {
	switch sampleCodec {
	case "tx3g", "text":
		return r.textSample(off, size, maxSubtitleSampleBytes)
	case "wvtt":
		return r.mp4WVTTText(off, size)
	default:
		return "", nil
	}
}

// mp4WVTTText reads one ISO BMFF WebVTT sample: one or more vttc cue boxes
// each carrying a payl box with UTF-8 cue text (vtte marks an empty cue).
func (r *containerReader) mp4WVTTText(off, size int64) (string, error) {
	if size <= 0 {
		return "", nil
	}
	if size > maxSubtitleSampleBytes {
		return "", r.invalid("wvtt sample too large")
	}
	var parts []string
	var innerErr error
	err := r.eachBox(off, off+size, func(b mp4Box) bool {
		if b.name != "vttc" {
			return true
		}
		payl, ok, childErr := r.child(b, "payl")
		if childErr != nil {
			innerErr = childErr
			return false
		}
		if !ok || payl.end <= payl.start {
			return true
		}
		text, readErr := r.read(payl.start, payl.end-payl.start)
		if readErr != nil {
			innerErr = readErr
			return false
		}
		if len(text) > 0 {
			parts = append(parts, string(text))
		}
		return true
	})
	if err == nil {
		err = innerErr
	}
	if err != nil {
		return "", err
	}
	return strings.Join(parts, "\n"), nil
}
