// cspell:ignore albm chpl dscp ebml EBML gnre hdlr ilst Lavf mdia mhdr mkvmerge muxers mvhd titl tmcd trak traks udta vint yrrc

package videos

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"math"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
	"github.com/autobutler-org/sprocket/pkg/sprocket"
)

const (
	// maxInspectReadBytes bounds how many bytes one container inspection reads
	// from src, matching internal/playback's embedded chapter/subtitle cap.
	maxInspectReadBytes = 4 << 20
	// maxInspectElements bounds how many boxes or EBML elements one inspection
	// visits so hostile files cannot spin a walk.
	maxInspectElements = 1 << 16
	// maxInspectTraks bounds how many MP4 trak boxes are examined.
	maxInspectTraks = 512
	// maxInspectMetaBytes bounds one MP4 meta/udta or Matroska Tags/Info block.
	maxInspectMetaBytes = 256 << 10
)

// InspectDeps holds optional container readers wired from internal/playback so
// internal/videos reuses the embedded subtitle (#5063) and chapter (#5061)
// readers without an import cycle.
type InspectDeps struct {
	ListSubtitles func(src io.ReaderAt, size int64) ([]transcodeutil.SubtitleTrack, error)
	CountChapters func(src io.ReaderAt, size int64) (int, error)
}

// TargetsAndInventory returns the writable target formats for src alongside
// the container inventory used to evaluate what each target would drop.
func TargetsAndInventory(src Source, deps InspectDeps) ([]Format, transcodeutil.SourceInventory, error) {
	formats, info, err := targetsWithInfo(src)
	if err != nil {
		return nil, transcodeutil.SourceInventory{}, err
	}
	return formats, inspectSource(src, info, deps), nil
}

// inspectSource gathers a SourceInventory for src from its sprocket probe
// result, embedded subtitle tracks (#5063), embedded chapters (#5061), and a
// bounded check for timecode tracks and user-visible metadata.
//
// Containers whose track/metadata layout is not inspected (such as MPEG-TS)
// return DetectionAvailable: false so callers say nothing rather than guessing.
func inspectSource(src Source, info sprocket.Info, deps InspectDeps) transcodeutil.SourceInventory {
	family := containerFamilyOf(info.Family)
	inv := transcodeutil.SourceInventory{
		Family:   family,
		HasVideo: info.VideoCodec != "",
		HasAudio: info.AudioCodec != "",
		Rotation: info.Rotation,
	}
	if family != transcodeutil.FamilyISOBMFF && family != transcodeutil.FamilyMatroska {
		return inv
	}
	inv.DetectionAvailable = true

	if deps.ListSubtitles != nil {
		if subs, err := deps.ListSubtitles(src.File, src.Size); err == nil {
			inv.Subtitles = subs
		}
	}

	if deps.CountChapters != nil {
		if count, err := deps.CountChapters(src.File, src.Size); err == nil {
			inv.ChapterCount = count
		}
	}

	r := &inspectReader{
		src:       src.File,
		size:      src.Size,
		budget:    maxInspectReadBytes,
		maxVisits: maxInspectElements,
	}
	switch family {
	case transcodeutil.FamilyISOBMFF:
		timecodes, hasMeta := r.inspectMP4()
		inv.TimecodeCount = timecodes
		inv.HasMetadata = hasMeta
	case transcodeutil.FamilyMatroska:
		inv.HasMetadata = r.inspectMKV()
	}
	return inv
}

func containerFamilyOf(family sprocket.Family) transcodeutil.ContainerFamily {
	switch family {
	case sprocket.ISOBMFF:
		return transcodeutil.FamilyISOBMFF
	case sprocket.Matroska:
		return transcodeutil.FamilyMatroska
	case sprocket.MPEGTS:
		return transcodeutil.FamilyMPEGTS
	default:
		return transcodeutil.FamilyUnknown
	}
}

type inspectReader struct {
	src       io.ReaderAt
	size      int64
	budget    int64
	visits    int
	maxVisits int
}

var errInspectBounds = errors.New("container inspection exceeded bounds")

func (r *inspectReader) visit() error {
	r.visits++
	if r.visits > r.maxVisits {
		return errInspectBounds
	}
	return nil
}

func (r *inspectReader) read(off, n int64) ([]byte, error) {
	if n < 0 || off < 0 || off > r.size || n > r.size-off || n > r.budget {
		return nil, errInspectBounds
	}
	r.budget -= n
	buf := make([]byte, n)
	got, err := r.src.ReadAt(buf, off)
	if got == len(buf) {
		return buf, nil
	}
	if err == nil || errors.Is(err, io.EOF) {
		return nil, errInspectBounds
	}
	return nil, err
}

type inspectBox struct {
	name       string
	start, end int64
}

func (r *inspectReader) eachBox(start, end int64, fn func(inspectBox) bool) error {
	for off := start; off+8 <= end; {
		if err := r.visit(); err != nil {
			return err
		}
		hdr, err := r.read(off, 8)
		if err != nil {
			return err
		}
		n, hdrLen := int64(binary.BigEndian.Uint32(hdr[:4])), int64(8)
		switch n {
		case 0:
			n = end - off
		case 1:
			large, err := r.read(off+8, 8)
			if err != nil {
				return err
			}
			size := binary.BigEndian.Uint64(large)
			if size > math.MaxInt64 {
				return errInspectBounds
			}
			n, hdrLen = int64(size), 16
		}
		if n < hdrLen || n > end-off {
			return errInspectBounds
		}
		if !fn(inspectBox{name: string(hdr[4:8]), start: off + hdrLen, end: off + n}) {
			return nil
		}
		off += n
	}
	return nil
}

func (r *inspectReader) childBox(parent inspectBox, name string) (inspectBox, bool, error) {
	var found inspectBox
	var ok bool
	err := r.eachBox(parent.start, parent.end, func(b inspectBox) bool {
		if b.name == name {
			found, ok = b, true
			return false
		}
		return true
	})
	return found, ok && err == nil, err
}

// inspectMP4 scans moov for QuickTime timecode (tmcd) tracks and user-visible
// metadata boxes (ignoring Nero chpl chapters and encoder-only ©too tags).
func (r *inspectReader) inspectMP4() (timecodes int, hasMetadata bool) {
	moov, ok, err := r.childBox(inspectBox{start: 0, end: r.size}, "moov")
	if err != nil || !ok {
		return 0, false
	}
	traks := 0
	_ = r.eachBox(moov.start, moov.end, func(b inspectBox) bool {
		switch b.name {
		case "trak":
			if traks >= maxInspectTraks {
				return true
			}
			traks++
			if r.mp4TrakHandler(b) == "tmcd" {
				timecodes++
			}
		case "meta":
			if !hasMetadata && r.mp4MetaHasUserEntries(b) {
				hasMetadata = true
			}
		case "udta":
			if !hasMetadata && r.mp4UdtaHasUserMetadata(b) {
				hasMetadata = true
			}
		}
		return true
	})
	return timecodes, hasMetadata
}

func (r *inspectReader) mp4TrakHandler(trak inspectBox) string {
	mdia, ok, err := r.childBox(trak, "mdia")
	if err != nil || !ok {
		return ""
	}
	hdlr, ok, err := r.childBox(mdia, "hdlr")
	if err != nil || !ok || hdlr.end-hdlr.start < 12 {
		return ""
	}
	head, err := r.read(hdlr.start, 12)
	if err != nil {
		return ""
	}
	return string(head[8:12])
}

// mp4UserUdtaAtoms are direct udta child boxes that carry user-facing metadata
// (as opposed to chpl chapters or technical muxer fields).
var mp4UserUdtaAtoms = map[string]bool{
	"covr": true,
	"loci": true,
	"titl": true,
	"dscp": true,
	"auth": true,
	"perf": true,
	"yrrc": true,
	"gnre": true,
	"albm": true,
	"cprt": true,
	"XMP_": true,
}

func (r *inspectReader) mp4UdtaHasUserMetadata(udta inspectBox) bool {
	if udta.end-udta.start > maxInspectMetaBytes {
		return false
	}
	found := false
	_ = r.eachBox(udta.start, udta.end, func(b inspectBox) bool {
		switch {
		case b.name == "chpl":
			// Chapters are already reported separately via ContainerChapters.
		case b.name == "meta":
			if r.mp4MetaHasUserEntries(b) {
				found = true
				return false
			}
		case b.name == "\xa9too":
			// Encoder tool tag written by muxers such as Lavf.
		case len(b.name) == 4 && b.name[0] == 0xa9 && b.end > b.start:
			found = true
			return false
		case mp4UserUdtaAtoms[b.name] && b.end > b.start:
			found = true
			return false
		}
		return true
	})
	return found
}

// mp4MetaHasUserEntries checks an ISO FullBox meta (4-byte version+flags) or a
// QuickTime bare meta box for non-empty user tags in ilst or keys.
func (r *inspectReader) mp4MetaHasUserEntries(meta inspectBox) bool {
	if meta.end-meta.start < 8 || meta.end-meta.start > maxInspectMetaBytes {
		return false
	}
	// ISO 14496-12 meta begins with 4 bytes of version+flags; QuickTime meta
	// sometimes starts immediately with a child box like hdlr/keys/ilst.
	start := meta.start
	if peek, err := r.read(meta.start, 8); err == nil {
		tag := string(peek[4:8])
		if tag != "hdlr" && tag != "keys" && tag != "ilst" && tag != "mhdr" {
			start += 4
		}
	}
	found := false
	_ = r.eachBox(start, meta.end, func(b inspectBox) bool {
		switch b.name {
		case "ilst":
			if r.mp4IlstHasUserItem(b) {
				found = true
				return false
			}
		case "keys":
			if b.end-b.start >= 8 {
				if hdr, err := r.read(b.start, 8); err == nil && binary.BigEndian.Uint32(hdr[4:8]) > 0 {
					found = true
					return false
				}
			}
		}
		return true
	})
	return found
}

func (r *inspectReader) mp4IlstHasUserItem(ilst inspectBox) bool {
	found := false
	_ = r.eachBox(ilst.start, ilst.end, func(b inspectBox) bool {
		if b.end <= b.start {
			return true
		}
		// Ignore encoder-only tool tags and free/padding boxes.
		if b.name == "\xa9too" || b.name == "free" || b.name == "skip" {
			return true
		}
		found = true
		return false
	})
	return found
}

// Matroska EBML element IDs for user metadata inspection.
const (
	mkvIDSegment     = 0x18538067
	mkvIDSeekHead    = 0x114D9B74
	mkvIDSeek        = 0x4DBB
	mkvIDSeekID      = 0x53AB
	mkvIDSeekPos     = 0x53AC
	mkvIDInfo        = 0x1549A966
	mkvIDTitle       = 0x7BA9
	mkvIDCluster     = 0x1F43B675
	mkvIDAttachments = 0x1941A469
	mkvIDTags        = 0x1254C367
	mkvIDTag         = 0x7373
	mkvIDSimpleTag   = 0x67C8
	mkvIDTagName     = 0x45A3
)

var mkvMagic = []byte{0x1A, 0x45, 0xDF, 0xA3}

type mkvElement struct {
	id         uint32
	start, end int64
}

func (r *inspectReader) mkvElementAt(off, limit int64) (mkvElement, error) {
	if err := r.visit(); err != nil {
		return mkvElement{}, err
	}
	id, nID, err := r.readVint(off, limit, true)
	if err != nil {
		return mkvElement{}, err
	}
	size, nSize, unknown, err := r.readVintSize(off+nID, limit)
	if err != nil {
		return mkvElement{}, err
	}
	dataStart := off + nID + nSize
	dataEnd := limit
	if !unknown {
		if size > limit-dataStart {
			return mkvElement{}, errInspectBounds
		}
		dataEnd = dataStart + size
	}
	return mkvElement{id: uint32(id), start: dataStart, end: dataEnd}, nil
}

func (r *inspectReader) readVint(off, limit int64, keepMarker bool) (uint64, int64, error) {
	if off >= limit {
		return 0, 0, errInspectBounds
	}
	first, err := r.read(off, 1)
	if err != nil {
		return 0, 0, err
	}
	b := first[0]
	if b == 0 {
		return 0, 0, errInspectBounds
	}
	length := int64(1)
	mask := byte(0x80)
	for length <= 8 && (b&mask) == 0 {
		mask >>= 1
		length++
	}
	if length > 4 && keepMarker {
		return 0, 0, errInspectBounds
	}
	if off+length > limit {
		return 0, 0, errInspectBounds
	}
	raw := first
	if length > 1 {
		rest, err := r.read(off+1, length-1)
		if err != nil {
			return 0, 0, err
		}
		raw = append(first, rest...)
	}
	val := uint64(raw[0])
	if !keepMarker {
		val = uint64(raw[0] &^ mask)
	}
	for i := int64(1); i < length; i++ {
		val = (val << 8) | uint64(raw[i])
	}
	return val, length, nil
}

func (r *inspectReader) readVintSize(off, limit int64) (int64, int64, bool, error) {
	val, length, err := r.readVint(off, limit, false)
	if err != nil {
		return 0, 0, false, err
	}
	allOnes := (uint64(1) << (7 * uint(length))) - 1
	if val == allOnes {
		return 0, length, true, nil
	}
	if val > math.MaxInt64 {
		return 0, 0, false, errInspectBounds
	}
	return int64(val), length, false, nil
}

// inspectMKV checks a Matroska/WebM file for user-visible metadata: a non-empty
// Info/Title, Attachments, or non-technical Tags entries.
func (r *inspectReader) inspectMKV() bool {
	if r.size < 8 {
		return false
	}
	head, err := r.read(0, 4)
	if err != nil || !bytes.Equal(head, mkvMagic) {
		return false
	}
	var seg mkvElement
	foundSeg := false
	for off := int64(0); off < r.size; {
		el, err := r.mkvElementAt(off, r.size)
		if err != nil {
			return false
		}
		if el.id == mkvIDSegment {
			seg, foundSeg = el, true
			break
		}
		if el.end <= off {
			return false
		}
		off = el.end
	}
	if !foundSeg {
		return false
	}

	seekPos := map[uint32]int64{}
	seenInfo, seenTags, seenAttachments := false, false, false

	for off := seg.start; off < seg.end; {
		el, err := r.mkvElementAt(off, seg.end)
		if err != nil {
			break
		}
		switch el.id {
		case mkvIDSeekHead:
			r.mkvReadSeekHead(el, seg, seekPos)
		case mkvIDInfo:
			seenInfo = true
			if r.mkvInfoHasTitle(el) {
				return true
			}
		case mkvIDAttachments:
			seenAttachments = true
			if el.end > el.start {
				return true
			}
		case mkvIDTags:
			seenTags = true
			if r.mkvTagsHasUserEntries(el) {
				return true
			}
		case mkvIDCluster:
			// Stop walking past the first cluster; check SeekHead targets next.
			off = seg.end
			continue
		}
		if el.end <= off {
			break
		}
		off = el.end
	}

	if !seenInfo {
		if pos, ok := seekPos[mkvIDInfo]; ok {
			if el, err := r.mkvElementAt(pos, seg.end); err == nil && el.id == mkvIDInfo && r.mkvInfoHasTitle(el) {
				return true
			}
		}
	}
	if !seenAttachments {
		if pos, ok := seekPos[mkvIDAttachments]; ok {
			if el, err := r.mkvElementAt(pos, seg.end); err == nil && el.id == mkvIDAttachments && el.end > el.start {
				return true
			}
		}
	}
	if !seenTags {
		if pos, ok := seekPos[mkvIDTags]; ok {
			if el, err := r.mkvElementAt(pos, seg.end); err == nil && el.id == mkvIDTags && r.mkvTagsHasUserEntries(el) {
				return true
			}
		}
	}
	return false
}

func (r *inspectReader) mkvReadSeekHead(el, seg mkvElement, out map[uint32]int64) {
	if el.end-el.start > maxInspectMetaBytes {
		return
	}
	for off := el.start; off < el.end; {
		seek, err := r.mkvElementAt(off, el.end)
		if err != nil || seek.end <= off {
			return
		}
		off = seek.end
		if seek.id != mkvIDSeek {
			continue
		}
		var targetID uint32
		var relPos int64
		var hasID, hasPos bool
		for sub := seek.start; sub < seek.end; {
			child, err := r.mkvElementAt(sub, seek.end)
			if err != nil || child.end <= sub {
				break
			}
			sub = child.end
			n := child.end - child.start
			switch child.id {
			case mkvIDSeekID:
				if n >= 1 && n <= 4 {
					if raw, err := r.read(child.start, n); err == nil {
						var v uint32
						for _, b := range raw {
							v = (v << 8) | uint32(b)
						}
						targetID, hasID = v, true
					}
				}
			case mkvIDSeekPos:
				if n >= 1 && n <= 8 {
					if raw, err := r.read(child.start, n); err == nil {
						var v uint64
						for _, b := range raw {
							v = (v << 8) | uint64(b)
						}
						if v <= math.MaxInt64 && seg.start <= math.MaxInt64-int64(v) {
							relPos, hasPos = seg.start+int64(v), true
						}
					}
				}
			}
		}
		if hasID && hasPos && relPos >= seg.start && relPos < seg.end {
			if _, exists := out[targetID]; !exists {
				out[targetID] = relPos
			}
		}
	}
}

func (r *inspectReader) mkvInfoHasTitle(info mkvElement) bool {
	if info.end-info.start > maxInspectMetaBytes {
		return false
	}
	for off := info.start; off < info.end; {
		child, err := r.mkvElementAt(off, info.end)
		if err != nil || child.end <= off {
			return false
		}
		off = child.end
		if child.id == mkvIDTitle && child.end > child.start {
			raw, err := r.read(child.start, min(child.end-child.start, 256))
			if err == nil && strings.TrimSpace(strings.TrimRight(string(raw), "\x00")) != "" {
				return true
			}
		}
	}
	return false
}

// mkvTechnicalTagPrefixes are Matroska tag names written automatically by
// muxers (Lavf, mkvmerge) for track statistics rather than user metadata.
var mkvTechnicalTagNames = map[string]bool{
	"ENCODER":                      true,
	"DURATION":                     true,
	"BPS":                          true,
	"NUMBER_OF_FRAMES":             true,
	"NUMBER_OF_BYTES":              true,
	"_STATISTICS_WRITING_APP":      true,
	"_STATISTICS_WRITING_DATE_UTC": true,
	"_STATISTICS_TAGS":             true,
	"HANDLER_NAME":                 true,
	"VENDOR_ID":                    true,
}

func isTechnicalMKVTag(name string) bool {
	upper := strings.ToUpper(strings.TrimSpace(strings.TrimRight(name, "\x00")))
	if upper == "" {
		return true
	}
	if mkvTechnicalTagNames[upper] {
		return true
	}
	// mkvmerge appends language suffixes such as "BPS-ENG" or "DURATION-ENG".
	if base, _, ok := strings.Cut(upper, "-"); ok && mkvTechnicalTagNames[base] {
		return true
	}
	return false
}

func (r *inspectReader) mkvTagsHasUserEntries(tags mkvElement) bool {
	if tags.end-tags.start > maxInspectMetaBytes {
		return false
	}
	for off := tags.start; off < tags.end; {
		tag, err := r.mkvElementAt(off, tags.end)
		if err != nil || tag.end <= off {
			return false
		}
		off = tag.end
		if tag.id != mkvIDTag {
			continue
		}
		for sub := tag.start; sub < tag.end; {
			simple, err := r.mkvElementAt(sub, tag.end)
			if err != nil || simple.end <= sub {
				break
			}
			sub = simple.end
			if simple.id != mkvIDSimpleTag {
				continue
			}
			for fieldOff := simple.start; fieldOff < simple.end; {
				field, err := r.mkvElementAt(fieldOff, simple.end)
				if err != nil || field.end <= fieldOff {
					break
				}
				fieldOff = field.end
				if field.id == mkvIDTagName && field.end > field.start {
					raw, err := r.read(field.start, min(field.end-field.start, 256))
					if err == nil && !isTechnicalMKVTag(string(raw)) {
						return true
					}
				}
			}
		}
	}
	return false
}
