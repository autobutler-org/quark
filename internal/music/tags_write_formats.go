package music

// cspell:ignore TDRC Synchsafe packetize segs stco mdir appl gnre trak mdia minf stbl unsynchronization

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
	"strconv"
	"unicode/utf16"

	"github.com/dhowden/tag"
)

// ---- MP3 (ID3v2.2 / ID3v2.3 / ID3v2.4) ----

func rewriteMP3(src io.ReaderAt, size int64, patch TagPatch) (io.Reader, error) {
	head := make([]byte, 10)
	if err := readFull(src, 0, head); err != nil {
		return nil, ErrMalformed
	}

	// File already carries an ID3v2 tag: rewrite it in place while preserving
	// every unedited frame and the entire MPEG audio payload verbatim.
	if string(head[0:3]) == "ID3" {
		major, minor, flags := head[3], head[4], head[5]
		if major < 2 || major > 4 || minor != 0 {
			return nil, ErrMalformed
		}
		if head[6]&0x80 != 0 || head[7]&0x80 != 0 || head[8]&0x80 != 0 || head[9]&0x80 != 0 {
			return nil, ErrMalformed
		}
		// Reject global unsynchronization (0x80), v2.2 compression (0x40), or
		// reserved flag bits rather than risk mis-parsing frames.
		allowedFlags := byte(0)
		switch major {
		case 2:
			allowedFlags = 0
		case 3:
			allowedFlags = 0x60 // extended header, experimental
		case 4:
			allowedFlags = 0x70 // extended header, experimental, footer
		}
		if flags&^allowedFlags != 0 {
			return nil, ErrMalformed
		}
		tagLen := id3v2Len(head)
		if tagLen < 10 || tagLen > MaxTagBytes || tagLen > size {
			return nil, ErrTagTooLarge
		}
		bodyLen := int64(head[6]&0x7F)<<21 | int64(head[7]&0x7F)<<14 | int64(head[8]&0x7F)<<7 | int64(head[9]&0x7F)
		body, err := readRegion(src, size, 10, bodyLen)
		if err != nil {
			return nil, err
		}
		newTag, err := patchID3v2(major, flags, body, patch)
		if err != nil {
			return nil, err
		}
		return io.MultiReader(
			bytes.NewReader(newTag),
			io.NewSectionReader(src, tagLen, size-tagLen),
		), nil
	}

	// No ID3v2 tag: confirm it is MPEG audio (and NOT raw ADTS AAC, which is
	// unsupported for tag editing) before prepending a fresh ID3v2.4 tag.
	if head[0] == 0xFF && head[1]&0xF6 == 0xF0 {
		return nil, ErrWriteUnsupported
	}
	if _, ok := parseMPEGHeader(head[:4]); !ok {
		return nil, ErrMalformed
	}

	// If a trailing ID3v1 tag exists, carry over any unedited ID3v1 fields into
	// the new ID3v2.4 tag so they are not hidden once ID3v2 takes precedence.
	effective := patch
	if size >= 128 {
		trailer := make([]byte, 3)
		if err := readFull(src, size-128, trailer); err == nil && string(trailer) == "TAG" {
			if found, err := libraryTags(src, size-128, 128, tag.ReadID3v1Tags); err == nil {
				effective = seedPatchFromTags(effective, found.tags)
			}
		}
	}
	newTag, err := patchID3v2(4, 0, nil, effective)
	if err != nil {
		return nil, err
	}
	return io.MultiReader(
		bytes.NewReader(newTag),
		io.NewSectionReader(src, 0, size),
	), nil
}

func seedPatchFromTags(p TagPatch, existing Tags) TagPatch {
	if p.Title == nil && existing.Title != "" {
		v := existing.Title
		p.Title = &v
	}
	if p.Artist == nil && existing.Artist != "" {
		v := existing.Artist
		p.Artist = &v
	}
	if p.Album == nil && existing.Album != "" {
		v := existing.Album
		p.Album = &v
	}
	if p.Genre == nil && existing.Genre != "" {
		v := existing.Genre
		p.Genre = &v
	}
	if p.TrackNo == nil && existing.TrackNo > 0 {
		v := existing.TrackNo
		p.TrackNo = &v
	}
	if p.Year == nil && existing.Year > 0 {
		v := existing.Year
		p.Year = &v
	}
	return p
}

func patchID3v2(major, flags byte, body []byte, patch TagPatch) ([]byte, error) {
	pos := 0
	var extHeader []byte
	if flags&0x40 != 0 {
		if len(body) < 4 {
			return nil, ErrMalformed
		}
		var extLen int
		if major == 3 {
			rawLen := binary.BigEndian.Uint32(body[:4])
			if rawLen > uint32(len(body)-4) {
				return nil, ErrTagTooLarge
			}
			extLen = 4 + int(rawLen)
		} else {
			if body[0]&0x80 != 0 || body[1]&0x80 != 0 || body[2]&0x80 != 0 || body[3]&0x80 != 0 {
				return nil, ErrMalformed
			}
			rawLen := int(body[0]&0x7F)<<21 | int(body[1]&0x7F)<<14 | int(body[2]&0x7F)<<7 | int(body[3]&0x7F)
			if rawLen < 6 || rawLen > len(body) {
				return nil, ErrMalformed
			}
			extLen = rawLen
		}
		extHeader = body[:extLen]
		pos = extLen
	}

	dropIDs := id3DropIDs(major, patch)
	trackID := id3FrameID(major, "track")
	discID := id3FrameID(major, "disc")
	var trackTotal, discTotal string
	var kept [][]byte

	hdrLen := 10
	if major == 2 {
		hdrLen = 6
	}

	for count := 0; pos < len(body); count++ {
		if body[pos] == 0x00 {
			// Padding begins; verify remaining bytes are zero padding.
			for _, b := range body[pos:] {
				if b != 0x00 {
					return nil, ErrMalformed
				}
			}
			break
		}
		if count >= maxBoxes {
			return nil, ErrTagTooLarge
		}
		if pos+hdrLen > len(body) {
			return nil, ErrMalformed
		}
		var id string
		var frameSize int
		if major == 2 {
			id = string(body[pos : pos+3])
			if !validID3FrameID(id) {
				return nil, ErrMalformed
			}
			frameSize = int(body[pos+3])<<16 | int(body[pos+4])<<8 | int(body[pos+5])
		} else {
			id = string(body[pos : pos+4])
			if !validID3FrameID(id) {
				return nil, ErrMalformed
			}
			if major == 4 {
				if body[pos+4]&0x80 != 0 || body[pos+5]&0x80 != 0 || body[pos+6]&0x80 != 0 || body[pos+7]&0x80 != 0 {
					return nil, ErrMalformed
				}
				frameSize = int(body[pos+4]&0x7F)<<21 | int(body[pos+5]&0x7F)<<14 | int(body[pos+6]&0x7F)<<7 | int(body[pos+7]&0x7F)
			} else {
				raw := binary.BigEndian.Uint32(body[pos+4 : pos+8])
				if raw > uint32(len(body)-pos-hdrLen) {
					return nil, ErrTagTooLarge
				}
				frameSize = int(raw)
			}
		}
		if frameSize <= 0 || frameSize > len(body)-pos-hdrLen {
			return nil, ErrTagTooLarge
		}
		payload := body[pos+hdrLen : pos+hdrLen+frameSize]
		rawFrame := body[pos : pos+hdrLen+frameSize]
		pos += hdrLen + frameSize

		if id == trackID && trackTotal == "" {
			trackTotal = slashTotal(decodeID3Text(payload))
		}
		if id == discID && discTotal == "" {
			discTotal = slashTotal(decodeID3Text(payload))
		}
		if dropIDs[id] {
			continue
		}
		kept = append(kept, rawFrame)
	}

	appendText := func(field, value string) {
		if value == "" {
			return
		}
		id := id3FrameID(major, field)
		kept = append(kept, encodeID3TextFrame(major, id, value))
	}
	if patch.Title != nil {
		appendText("title", *patch.Title)
	}
	if patch.Artist != nil {
		appendText("artist", *patch.Artist)
	}
	if patch.AlbumArtist != nil {
		appendText("album_artist", *patch.AlbumArtist)
	}
	if patch.Album != nil {
		appendText("album", *patch.Album)
	}
	if patch.Genre != nil {
		appendText("genre", *patch.Genre)
	}
	if patch.TrackNo != nil && *patch.TrackNo > 0 {
		appendText("track", formatNumberWithTotal(*patch.TrackNo, trackTotal))
	}
	if patch.DiscNo != nil && *patch.DiscNo > 0 {
		appendText("disc", formatNumberWithTotal(*patch.DiscNo, discTotal))
	}
	if patch.Year != nil && *patch.Year > 0 {
		appendText("year", fmt.Sprintf("%04d", *patch.Year))
	}

	newBodyLen := len(extHeader)
	for _, f := range kept {
		newBodyLen += len(f)
		if 10+newBodyLen > MaxTagBytes {
			return nil, ErrTagTooLarge
		}
	}

	// Clear footer flag (0x10) since we do not append an ID3v2.4 footer.
	outFlags := flags &^ 0x10
	out := make([]byte, 0, 10+newBodyLen)
	out = append(out, 'I', 'D', '3', major, 0, outFlags)
	out = append(out, encodeSynchsafe32(newBodyLen)...)
	out = append(out, extHeader...)
	for _, f := range kept {
		out = append(out, f...)
	}
	return out, nil
}

func validID3FrameID(id string) bool {
	for i := range len(id) {
		c := id[i]
		if (c < 'A' || c > 'Z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}

func id3FrameID(major byte, field string) string {
	switch field {
	case "title":
		if major == 2 {
			return "TT2"
		}
		return "TIT2"
	case "artist":
		if major == 2 {
			return "TP1"
		}
		return "TPE1"
	case "album_artist":
		if major == 2 {
			return "TP2"
		}
		return "TPE2"
	case "album":
		if major == 2 {
			return "TAL"
		}
		return "TALB"
	case "genre":
		if major == 2 {
			return "TCO"
		}
		return "TCON"
	case "track":
		if major == 2 {
			return "TRK"
		}
		return "TRCK"
	case "disc":
		if major == 2 {
			return "TPA"
		}
		return "TPOS"
	case "year":
		switch major {
		case 2:
			return "TYE"
		case 3:
			return "TYER"
		default:
			return "TDRC"
		}
	}
	return ""
}

func id3DropIDs(major byte, patch TagPatch) map[string]bool {
	drop := map[string]bool{}
	if patch.Title != nil {
		drop[id3FrameID(major, "title")] = true
	}
	if patch.Artist != nil {
		drop[id3FrameID(major, "artist")] = true
	}
	if patch.AlbumArtist != nil {
		drop[id3FrameID(major, "album_artist")] = true
	}
	if patch.Album != nil {
		drop[id3FrameID(major, "album")] = true
	}
	if patch.Genre != nil {
		drop[id3FrameID(major, "genre")] = true
	}
	if patch.TrackNo != nil {
		drop[id3FrameID(major, "track")] = true
	}
	if patch.DiscNo != nil {
		drop[id3FrameID(major, "disc")] = true
	}
	if patch.Year != nil {
		drop[id3FrameID(major, "year")] = true
		switch major {
		case 4:
			drop["TYER"] = true
		case 3:
			drop["TDRC"] = true
		}
	}
	return drop
}

func encodeSynchsafe32(n int) []byte {
	return []byte{
		byte(n>>21) & 0x7F,
		byte(n>>14) & 0x7F,
		byte(n>>7) & 0x7F,
		byte(n) & 0x7F,
	}
}

func encodeID3TextFrame(major byte, id, text string) []byte {
	var payload []byte
	switch {
	case major == 4:
		payload = make([]byte, 1+len(text))
		payload[0] = 3 // UTF-8
		copy(payload[1:], text)
	case isPureASCII(text):
		payload = make([]byte, 1+len(text))
		payload[0] = 0 // ISO-8859-1
		copy(payload[1:], text)
	default:
		units := utf16.Encode([]rune(text))
		payload = make([]byte, 0, 3+2*len(units))
		payload = append(payload, 1, 0xFF, 0xFE) // UTF-16LE with BOM
		for _, u := range units {
			payload = binary.LittleEndian.AppendUint16(payload, u)
		}
	}
	if major == 2 {
		n := len(payload)
		out := make([]byte, 0, 6+n)
		out = append(out, id...)
		out = append(out, byte(n>>16), byte(n>>8), byte(n))
		return append(out, payload...)
	}
	out := make([]byte, 0, 10+len(payload))
	out = append(out, id...)
	if major == 4 {
		out = append(out, encodeSynchsafe32(len(payload))...)
	} else {
		out = binary.BigEndian.AppendUint32(out, uint32(len(payload)))
	}
	out = append(out, 0, 0)
	return append(out, payload...)
}

func isPureASCII(s string) bool {
	for i := range len(s) {
		if s[i] >= 0x80 {
			return false
		}
	}
	return true
}

// ---- FLAC (Vorbis comment metadata block) ----

type flacBlockSpan struct {
	typ  byte
	off  int64
	size int64
}

func rewriteFLAC(src io.ReaderAt, size int64, patch TagPatch) (io.Reader, error) {
	off := int64(4)
	hdr := make([]byte, 4)
	var blocks []flacBlockSpan
	vorbisIdx := -1

	for i := 0; ; i++ {
		if i == maxBoxes || off-4 > MaxTagBytes {
			return nil, ErrTagTooLarge
		}
		if err := readFull(src, off, hdr); err != nil {
			return nil, ErrMalformed
		}
		last := hdr[0]&0x80 != 0
		typ := hdr[0] & 0x7F
		if typ == 127 {
			return nil, ErrMalformed
		}
		body := off + 4
		n := int64(hdr[1])<<16 | int64(hdr[2])<<8 | int64(hdr[3])
		if n > size-body {
			return nil, ErrTagTooLarge
		}
		if i == 0 && (typ != flacStreamInfo || n < 34) {
			return nil, ErrMalformed
		}
		switch typ {
		case flacVorbisComment:
			if vorbisIdx >= 0 {
				return nil, ErrMalformed
			}
			if err := checkVorbisComment(io.NewSectionReader(src, body, n), n); err != nil {
				return nil, err
			}
			vorbisIdx = len(blocks)
		case flacPicture:
			if err := checkPictureBlock(io.NewSectionReader(src, body, n), n); err != nil {
				return nil, err
			}
		}
		blocks = append(blocks, flacBlockSpan{typ: typ, off: body, size: n})
		off = body + n
		if last {
			break
		}
	}
	if len(blocks) == 0 || off-4 > MaxTagBytes {
		return nil, ErrTagTooLarge
	}

	var rawVorbis []byte
	if vorbisIdx >= 0 {
		var err error
		rawVorbis, err = readRegion(src, size, blocks[vorbisIdx].off, blocks[vorbisIdx].size)
		if err != nil {
			return nil, err
		}
	}
	const maxFLACBlock = 0xFFFFFF
	newVorbis, err := patchVorbisComment(rawVorbis, patch, min(MaxTagBytes, maxFLACBlock))
	if err != nil {
		return nil, err
	}

	// Build block list: if no VORBIS_COMMENT existed, insert after STREAMINFO.
	type outBlock struct {
		typ  byte
		data []byte         // non-nil for patched VORBIS_COMMENT
		span *flacBlockSpan // non-nil for untouched blocks streamed from src
	}
	outBlocks := make([]outBlock, 0, len(blocks)+1)
	if vorbisIdx >= 0 {
		for i := range blocks {
			if i == vorbisIdx {
				outBlocks = append(outBlocks, outBlock{typ: flacVorbisComment, data: newVorbis})
			} else {
				b := blocks[i]
				outBlocks = append(outBlocks, outBlock{typ: b.typ, span: &b})
			}
		}
	} else {
		first := blocks[0]
		outBlocks = append(outBlocks, outBlock{typ: first.typ, span: &first})
		outBlocks = append(outBlocks, outBlock{typ: flacVorbisComment, data: newVorbis})
		for i := 1; i < len(blocks); i++ {
			b := blocks[i]
			outBlocks = append(outBlocks, outBlock{typ: b.typ, span: &b})
		}
	}

	// Verify total metadata stays within MaxTagBytes.
	var totalMeta int64
	for _, b := range outBlocks {
		if b.data != nil {
			totalMeta += 4 + int64(len(b.data))
		} else {
			totalMeta += 4 + b.span.size
		}
		if totalMeta > MaxTagBytes {
			return nil, ErrTagTooLarge
		}
	}

	readers := make([]io.Reader, 0, 1+2*len(outBlocks)+1)
	readers = append(readers, bytes.NewReader([]byte("fLaC")))
	for i, b := range outBlocks {
		var blockLen int
		if b.data != nil {
			blockLen = len(b.data)
		} else {
			blockLen = int(b.span.size)
		}
		firstByte := b.typ
		if i == len(outBlocks)-1 {
			firstByte |= 0x80
		}
		h := []byte{firstByte, byte(blockLen >> 16), byte(blockLen >> 8), byte(blockLen)}
		readers = append(readers, bytes.NewReader(h))
		if b.data != nil {
			readers = append(readers, bytes.NewReader(b.data))
		} else {
			readers = append(readers, io.NewSectionReader(src, b.span.off, b.span.size))
		}
	}
	readers = append(readers, io.NewSectionReader(src, off, size-off))
	return io.MultiReader(readers...), nil
}

// ---- Ogg Vorbis / Ogg Opus ----

var oggCRCTable = func() (t [256]uint32) {
	for i := range t {
		crc := uint32(i) << 24
		for range 8 {
			if crc&0x80000000 != 0 {
				crc = crc<<1 ^ 0x04C11DB7
			} else {
				crc <<= 1
			}
		}
		t[i] = crc
	}
	return t
}()

func oggCRC(page []byte) uint32 {
	var crc uint32
	for _, b := range page {
		crc = crc<<8 ^ oggCRCTable[byte(crc>>24)^b]
	}
	return crc
}

func rewriteOgg(src io.ReaderAt, size int64, patch TagPatch) (io.Reader, error) {
	hdr := make([]byte, 27)
	segments := make([]byte, 255)
	body := make([]byte, 255*255)

	// Read Page 0 (BOS) — must carry Vorbis or Opus identification header alone.
	if err := readFull(src, 0, hdr); err != nil || string(hdr[:4]) != "OggS" || hdr[4] != 0 || hdr[5]&0x02 == 0 {
		return nil, ErrMalformed
	}
	serial := binary.LittleEndian.Uint32(hdr[14:18])
	pageSeq := binary.LittleEndian.Uint32(hdr[18:22])
	segCount := int(hdr[26])
	seg := segments[:segCount]
	if err := readFull(src, 27, seg); err != nil {
		return nil, ErrMalformed
	}
	bodyLen := 0
	for _, s := range seg {
		bodyLen += int(s)
	}
	bosEndOff := int64(27 + segCount + bodyLen)
	if bosEndOff > size || bosEndOff > MaxTagBytes {
		return nil, ErrTagTooLarge
	}
	idData := body[:bodyLen]
	if err := readFull(src, int64(27+segCount), idData); err != nil {
		return nil, ErrMalformed
	}
	var isVorbis, isOpus bool
	switch {
	case bytes.HasPrefix(idData, vorbisIDPrefix):
		isVorbis = true
	case bytes.HasPrefix(idData, opusHeadPrefix):
		isOpus = true
	default:
		return nil, ErrWriteUnsupported
	}
	// BOS page must terminate the single identification packet.
	if segCount == 0 || seg[segCount-1] == 255 {
		return nil, ErrMalformed
	}

	// Read pages starting at bosEndOff until the comment packet (and any
	// packet that began on the comment's ending page, such as a Vorbis setup
	// header) finishes.
	off := bosEndOff
	oldCommentPages := 0
	var packets [][]byte
	var current []byte
	var commentDone bool

	for pages := 0; ; pages++ {
		if pages >= maxBoxes || off > MaxTagBytes {
			return nil, ErrTagTooLarge
		}
		if off == size {
			return nil, ErrMalformed
		}
		if err := readFull(src, off, hdr); err != nil || string(hdr[:4]) != "OggS" || hdr[4] != 0 {
			return nil, ErrMalformed
		}
		if binary.LittleEndian.Uint32(hdr[14:18]) != serial {
			return nil, ErrWriteUnsupported
		}
		cont := hdr[5]&0x01 != 0
		if cont && current == nil {
			return nil, ErrMalformed
		}
		if !cont && current != nil {
			return nil, ErrMalformed
		}
		nSeg := int(hdr[26])
		seg := segments[:nSeg]
		if err := readFull(src, off+27, seg); err != nil {
			return nil, ErrMalformed
		}
		bLen := 0
		for _, s := range seg {
			bLen += int(s)
		}
		if off+27+int64(nSeg)+int64(bLen) > size || off+27+int64(nSeg)+int64(bLen) > MaxTagBytes {
			return nil, ErrTagTooLarge
		}
		data := body[:bLen]
		if err := readFull(src, off+27+int64(nSeg), data); err != nil {
			return nil, ErrMalformed
		}
		off += 27 + int64(nSeg) + int64(bLen)
		oldCommentPages++

		p := 0
		for _, s := range seg {
			current = append(current, data[p:p+int(s)]...)
			p += int(s)
			if len(current) > MaxTagBytes {
				return nil, ErrTagTooLarge
			}
			if s == 255 {
				continue
			}
			pkt := make([]byte, len(current))
			copy(pkt, current)
			packets = append(packets, pkt)
			current = nil
			if len(packets) == 1 {
				commentDone = true
			}
		}
		if commentDone && current == nil {
			break
		}
	}

	if len(packets) == 0 {
		return nil, ErrMalformed
	}
	commentPkt := packets[0]
	var newCommentPkt []byte
	switch {
	case isVorbis:
		if !bytes.HasPrefix(commentPkt, vorbisCommentPrefix) || len(commentPkt) < len(vorbisCommentPrefix)+1 {
			return nil, ErrMalformed
		}
		framing := commentPkt[len(commentPkt)-1]
		if framing&1 == 0 {
			return nil, ErrMalformed
		}
		patched, err := patchVorbisComment(commentPkt[len(vorbisCommentPrefix):len(commentPkt)-1], patch, MaxTagBytes-len(vorbisCommentPrefix)-1)
		if err != nil {
			return nil, err
		}
		newCommentPkt = make([]byte, 0, len(vorbisCommentPrefix)+len(patched)+1)
		newCommentPkt = append(newCommentPkt, vorbisCommentPrefix...)
		newCommentPkt = append(newCommentPkt, patched...)
		newCommentPkt = append(newCommentPkt, framing)
	case isOpus:
		if !bytes.HasPrefix(commentPkt, opusTagsPrefix) {
			return nil, ErrMalformed
		}
		patched, err := patchVorbisComment(commentPkt[len(opusTagsPrefix):], patch, MaxTagBytes-len(opusTagsPrefix))
		if err != nil {
			return nil, err
		}
		newCommentPkt = make([]byte, 0, len(opusTagsPrefix)+len(patched))
		newCommentPkt = append(newCommentPkt, opusTagsPrefix...)
		newCommentPkt = append(newCommentPkt, patched...)
	}

	outPackets := make([][]byte, 0, len(packets))
	outPackets = append(outPackets, newCommentPkt)
	outPackets = append(outPackets, packets[1:]...)

	newHeaderPages, newHeaderPageCount := packetizeOggHeaderPages(serial, pageSeq+1, outPackets)
	if len(newHeaderPages) > MaxTagBytes {
		return nil, ErrTagTooLarge
	}

	// Verify the next page after the header starts with "OggS" (if any bytes remain).
	if off < size {
		var magic [4]byte
		if err := readFull(src, off, magic[:]); err != nil || string(magic[:]) != "OggS" {
			return nil, ErrMalformed
		}
	}

	deltaSeq := int64(newHeaderPageCount) - int64(oldCommentPages)
	tail := io.NewSectionReader(src, off, size-off)
	var tailReader io.Reader = tail
	if deltaSeq != 0 && off < size {
		tailReader = &oggSeqRewriter{
			r:        tail,
			serial:   serial,
			deltaSeq: deltaSeq,
		}
	}

	return io.MultiReader(
		io.NewSectionReader(src, 0, bosEndOff),
		bytes.NewReader(newHeaderPages),
		tailReader,
	), nil
}

// packetizeOggHeaderPages packs one or more header packets into Ogg pages
// starting at startSeq. Each packet begins on a fresh page (granule 0 when a
// packet ends on the page, ^uint64(0) on continuation-only pages).
func packetizeOggHeaderPages(serial, startSeq uint32, packets [][]byte) ([]byte, int) {
	var out []byte
	seq := startSeq
	count := 0
	for _, pkt := range packets {
		// Split packet into lacing segments (255-byte chunks + terminating <255).
		var segs []byte
		rem := len(pkt)
		for rem >= 255 {
			segs = append(segs, 255)
			rem -= 255
		}
		segs = append(segs, byte(rem))

		segPos := 0
		dataPos := 0
		firstPage := true
		for segPos < len(segs) {
			take := min(255, len(segs)-segPos)
			pageSegs := segs[segPos : segPos+take]
			segPos += take
			bodyLen := 0
			for _, s := range pageSegs {
				bodyLen += int(s)
			}
			flags := byte(0)
			if !firstPage {
				flags |= 0x01 // continuation
			}
			firstPage = false
			granule := uint64(0)
			if segPos < len(segs) {
				granule = ^uint64(0) // packet does not end on this page
			}
			page := make([]byte, 0, 27+len(pageSegs)+bodyLen)
			page = append(page, 'O', 'g', 'g', 'S', 0, flags)
			page = binary.LittleEndian.AppendUint64(page, granule)
			page = binary.LittleEndian.AppendUint32(page, serial)
			page = binary.LittleEndian.AppendUint32(page, seq)
			page = binary.LittleEndian.AppendUint32(page, 0) // CRC placeholder
			page = append(page, byte(len(pageSegs)))
			page = append(page, pageSegs...)
			page = append(page, pkt[dataPos:dataPos+bodyLen]...)
			dataPos += bodyLen
			binary.LittleEndian.PutUint32(page[22:26], oggCRC(page))
			out = append(out, page...)
			seq++
			count++
		}
	}
	return out, count
}

// oggSeqRewriter streams Ogg pages one at a time using a fixed buffer,
// adjusting pageSeq by deltaSeq and recomputing CRC-32 without modifying any
// packet payload bytes.
type oggSeqRewriter struct {
	r        io.Reader
	serial   uint32
	deltaSeq int64
	buf      []byte
	pos      int
}

func (o *oggSeqRewriter) Read(p []byte) (int, error) {
	if o.pos >= len(o.buf) {
		if err := o.nextPage(); err != nil {
			return 0, err
		}
	}
	n := copy(p, o.buf[o.pos:])
	o.pos += n
	return n, nil
}

func (o *oggSeqRewriter) nextPage() error {
	var hdr [27]byte
	_, err := io.ReadFull(o.r, hdr[:])
	if errors.Is(err, io.EOF) {
		return io.EOF
	}
	if err != nil {
		return ErrMalformed
	}
	if string(hdr[:4]) != "OggS" || hdr[4] != 0 {
		return ErrMalformed
	}
	if binary.LittleEndian.Uint32(hdr[14:18]) != o.serial {
		return ErrWriteUnsupported
	}
	nSeg := int(hdr[26])
	page := make([]byte, 27+nSeg)
	copy(page, hdr[:])
	if _, err := io.ReadFull(o.r, page[27:]); err != nil {
		return ErrMalformed
	}
	bodyLen := 0
	for _, s := range page[27:] {
		bodyLen += int(s)
	}
	full := make([]byte, 27+nSeg+bodyLen)
	copy(full, page)
	if _, err := io.ReadFull(o.r, full[27+nSeg:]); err != nil {
		return ErrMalformed
	}
	oldSeq := int64(binary.LittleEndian.Uint32(full[18:22]))
	newSeq := oldSeq + o.deltaSeq
	if newSeq < 0 || newSeq > math.MaxUint32 {
		return ErrMalformed
	}
	binary.LittleEndian.PutUint32(full[18:22], uint32(newSeq))
	binary.LittleEndian.PutUint32(full[22:26], 0)
	binary.LittleEndian.PutUint32(full[22:26], oggCRC(full))
	o.buf = full
	o.pos = 0
	return nil
}

// ---- MP4 / M4A / M4B (moov/udta/meta/ilst + stco/co64 adjustment) ----

func rewriteMP4(src io.ReaderAt, size int64, patch TagPatch) (io.Reader, error) {
	var sawFtyp bool
	var moov *mp4Box
	err := walkMP4(src, 0, size, func(b mp4Box) error {
		switch b.name {
		case "ftyp":
			sawFtyp = true
		case "moov":
			if moov != nil {
				return ErrMalformed
			}
			cp := b
			moov = &cp
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if !sawFtyp || moov == nil {
		return nil, ErrMalformed
	}
	if moov.n > MaxTagBytes {
		return nil, ErrTagTooLarge
	}
	// Validate moov structure and udta/meta/ilst before reading moov into memory.
	err = walkMP4(src, moov.off+moov.hdr, moov.off+moov.n, func(b mp4Box) error {
		if b.name == "udta" {
			return checkMP4Tags(src, b)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}

	moovBytes, err := readRegion(src, size, moov.off, moov.n)
	if err != nil {
		return nil, err
	}
	newMoov, err := patchMP4Moov(moovBytes, moov.hdr, patch)
	if err != nil {
		return nil, err
	}
	if int64(len(newMoov)) > MaxTagBytes {
		return nil, ErrTagTooLarge
	}

	delta := int64(len(newMoov)) - moov.n
	if delta != 0 {
		threshold := uint64(moov.off + moov.n)
		if err := adjustMP4ChunkOffsets(newMoov, threshold, delta); err != nil {
			return nil, err
		}
	}

	return io.MultiReader(
		io.NewSectionReader(src, 0, moov.off),
		bytes.NewReader(newMoov),
		io.NewSectionReader(src, moov.off+moov.n, size-(moov.off+moov.n)),
	), nil
}

type mp4SliceBox struct {
	name     string
	off, hdr int
	n        int
}

func walkMP4Slice(buf []byte, start, end int) ([]mp4SliceBox, error) {
	var out []mp4SliceBox
	for off, count := start, 0; off < end; count++ {
		if count >= maxBoxes {
			return nil, ErrMalformed
		}
		if off+8 > end {
			return nil, ErrMalformed
		}
		b := mp4SliceBox{
			name: string(buf[off+4 : off+8]),
			off:  off,
			hdr:  8,
			n:    int(binary.BigEndian.Uint32(buf[off : off+4])),
		}
		switch b.n {
		case 0:
			b.n = end - off
		case 1:
			if off+16 > end {
				return nil, ErrMalformed
			}
			large := binary.BigEndian.Uint64(buf[off+8 : off+16])
			if large > uint64(end-off) {
				return nil, ErrTagTooLarge
			}
			b.n, b.hdr = int(large), 16
		}
		if b.n < b.hdr || b.n > end-off {
			return nil, ErrTagTooLarge
		}
		out = append(out, b)
		off += b.n
	}
	return out, nil
}

func buildMP4Box(name string, payload ...[]byte) []byte {
	n := 8
	for _, p := range payload {
		n += len(p)
	}
	out := make([]byte, 0, n)
	out = binary.BigEndian.AppendUint32(out, uint32(n))
	out = append(out, name...)
	for _, p := range payload {
		out = append(out, p...)
	}
	return out
}

func buildMP4DataBox(class uint32, data []byte) []byte {
	var head [8]byte
	binary.BigEndian.PutUint32(head[0:4], class)
	return buildMP4Box("data", head[:], data)
}

func buildMP4HdlrMdir() []byte {
	// Standard iTunes metadata handler box: version/flags(4) + pre_defined(4) +
	// handler_type("mdir") + reserved("appl", 8 zero bytes) + name("\x00").
	body := make([]byte, 25)
	copy(body[8:12], "mdir")
	copy(body[12:16], "appl")
	return buildMP4Box("hdlr", body)
}

func patchMP4Moov(moovBytes []byte, moovHdr int64, patch TagPatch) ([]byte, error) {
	children, err := walkMP4Slice(moovBytes, int(moovHdr), len(moovBytes))
	if err != nil {
		return nil, err
	}
	var outChildren [][]byte
	foundUdta := false
	for _, child := range children {
		if child.name == "udta" && !foundUdta {
			foundUdta = true
			patchedUdta, err := patchMP4Udta(moovBytes[child.off:child.off+child.n], child.hdr, patch)
			if err != nil {
				return nil, err
			}
			outChildren = append(outChildren, patchedUdta)
			continue
		}
		outChildren = append(outChildren, moovBytes[child.off:child.off+child.n])
	}
	if !foundUdta {
		newIlst, err := patchMP4Ilst(nil, 0, patch)
		if err != nil {
			return nil, err
		}
		newMeta := buildMP4Box("meta", make([]byte, 4), buildMP4HdlrMdir(), newIlst)
		outChildren = append(outChildren, buildMP4Box("udta", newMeta))
	}
	return buildMP4Box("moov", outChildren...), nil
}

func patchMP4Udta(udtaBytes []byte, udtaHdr int, patch TagPatch) ([]byte, error) {
	children, err := walkMP4Slice(udtaBytes, udtaHdr, len(udtaBytes))
	if err != nil {
		return nil, err
	}
	var outChildren [][]byte
	foundMeta := false
	for _, child := range children {
		if child.name == "meta" && !foundMeta {
			foundMeta = true
			patchedMeta, err := patchMP4Meta(udtaBytes[child.off:child.off+child.n], child.hdr, patch)
			if err != nil {
				return nil, err
			}
			outChildren = append(outChildren, patchedMeta)
			continue
		}
		outChildren = append(outChildren, udtaBytes[child.off:child.off+child.n])
	}
	if !foundMeta {
		newIlst, err := patchMP4Ilst(nil, 0, patch)
		if err != nil {
			return nil, err
		}
		outChildren = append(outChildren, buildMP4Box("meta", make([]byte, 4), buildMP4HdlrMdir(), newIlst))
	}
	return buildMP4Box("udta", outChildren...), nil
}

func patchMP4Meta(metaBytes []byte, metaHdr int, patch TagPatch) ([]byte, error) {
	if metaHdr+4 > len(metaBytes) {
		return nil, ErrMalformed
	}
	versionFlags := metaBytes[metaHdr : metaHdr+4]
	children, err := walkMP4Slice(metaBytes, metaHdr+4, len(metaBytes))
	if err != nil {
		return nil, err
	}
	var outChildren [][]byte
	outChildren = append(outChildren, versionFlags)
	foundIlst := false
	for _, child := range children {
		if child.name == "ilst" && !foundIlst {
			foundIlst = true
			patchedIlst, err := patchMP4Ilst(metaBytes[child.off:child.off+child.n], child.hdr, patch)
			if err != nil {
				return nil, err
			}
			outChildren = append(outChildren, patchedIlst)
			continue
		}
		outChildren = append(outChildren, metaBytes[child.off:child.off+child.n])
	}
	if !foundIlst {
		newIlst, err := patchMP4Ilst(nil, 0, patch)
		if err != nil {
			return nil, err
		}
		outChildren = append(outChildren, newIlst)
	}
	return buildMP4Box("meta", outChildren...), nil
}

func patchMP4Ilst(ilstBytes []byte, ilstHdr int, patch TagPatch) ([]byte, error) {
	dropAtoms := map[string]bool{}
	if patch.Title != nil {
		dropAtoms["\xa9nam"] = true
	}
	if patch.Artist != nil {
		dropAtoms["\xa9ART"] = true
		dropAtoms["\xa9art"] = true
	}
	if patch.AlbumArtist != nil {
		dropAtoms["aART"] = true
	}
	if patch.Album != nil {
		dropAtoms["\xa9alb"] = true
	}
	if patch.Genre != nil {
		dropAtoms["\xa9gen"] = true
		dropAtoms["gnre"] = true
	}
	if patch.TrackNo != nil {
		dropAtoms["trkn"] = true
	}
	if patch.DiscNo != nil {
		dropAtoms["disk"] = true
	}
	if patch.Year != nil {
		dropAtoms["\xa9day"] = true
	}

	var trackTotal, discTotal uint16
	var kept [][]byte
	if len(ilstBytes) > 0 {
		items, err := walkMP4Slice(ilstBytes, ilstHdr, len(ilstBytes))
		if err != nil {
			return nil, err
		}
		for _, item := range items {
			raw := ilstBytes[item.off : item.off+item.n]
			if item.name == "trkn" && trackTotal == 0 {
				trackTotal = mp4PairTotal(raw[item.hdr:])
			}
			if item.name == "disk" && discTotal == 0 {
				discTotal = mp4PairTotal(raw[item.hdr:])
			}
			if dropAtoms[item.name] {
				continue
			}
			kept = append(kept, raw)
		}
	}

	appendText := func(name, val string) {
		if val == "" {
			return
		}
		kept = append(kept, buildMP4Box(name, buildMP4DataBox(1, []byte(val))))
	}
	if patch.Title != nil {
		appendText("\xa9nam", *patch.Title)
	}
	if patch.Artist != nil {
		appendText("\xa9ART", *patch.Artist)
	}
	if patch.AlbumArtist != nil {
		appendText("aART", *patch.AlbumArtist)
	}
	if patch.Album != nil {
		appendText("\xa9alb", *patch.Album)
	}
	if patch.Genre != nil {
		appendText("\xa9gen", *patch.Genre)
	}
	if patch.TrackNo != nil && *patch.TrackNo > 0 {
		var pair [8]byte
		binary.BigEndian.PutUint16(pair[2:4], uint16(*patch.TrackNo))
		binary.BigEndian.PutUint16(pair[4:6], trackTotal)
		kept = append(kept, buildMP4Box("trkn", buildMP4DataBox(0, pair[:])))
	}
	if patch.DiscNo != nil && *patch.DiscNo > 0 {
		var pair [6]byte
		binary.BigEndian.PutUint16(pair[2:4], uint16(*patch.DiscNo))
		binary.BigEndian.PutUint16(pair[4:6], discTotal)
		kept = append(kept, buildMP4Box("disk", buildMP4DataBox(0, pair[:])))
	}
	if patch.Year != nil && *patch.Year > 0 {
		appendText("\xa9day", strconv.Itoa(*patch.Year))
	}

	return buildMP4Box("ilst", kept...), nil
}

// mp4PairTotal extracts the total count from a trkn/disk atom's data sub-box.
func mp4PairTotal(itemBody []byte) uint16 {
	sub, err := walkMP4Slice(itemBody, 0, len(itemBody))
	if err != nil {
		return 0
	}
	for _, b := range sub {
		if b.name != "data" {
			continue
		}
		// data payload starts after box header + 8 bytes (class + locale).
		if b.hdr+8+6 <= b.n {
			return binary.BigEndian.Uint16(itemBody[b.off+b.hdr+8+4 : b.off+b.hdr+8+6])
		}
	}
	return 0
}

// adjustMP4ChunkOffsets walks moov/trak/mdia/minf/stbl/(stco|co64) in place and
// shifts every chunk offset at or past threshold by delta.
func adjustMP4ChunkOffsets(moov []byte, threshold uint64, delta int64) error {
	return walkMP4ContainerInPlace(moov, 8, len(moov), 0, func(name string, payload []byte) error {
		switch name {
		case "stco":
			if len(payload) < 8 {
				return ErrMalformed
			}
			count := binary.BigEndian.Uint32(payload[4:8])
			if uint64(count)*4 > uint64(len(payload)-8) {
				return ErrMalformed
			}
			for i := uint32(0); i < count; i++ {
				pos := 8 + int(i)*4
				oldOff := uint64(binary.BigEndian.Uint32(payload[pos : pos+4]))
				if oldOff < threshold {
					continue
				}
				next := int64(oldOff) + delta
				if next < 0 || next > math.MaxUint32 {
					return ErrTagTooLarge
				}
				binary.BigEndian.PutUint32(payload[pos:pos+4], uint32(next))
			}
		case "co64":
			if len(payload) < 8 {
				return ErrMalformed
			}
			count := binary.BigEndian.Uint32(payload[4:8])
			if uint64(count)*8 > uint64(len(payload)-8) {
				return ErrMalformed
			}
			for i := uint32(0); i < count; i++ {
				pos := 8 + int(i)*8
				oldOff := binary.BigEndian.Uint64(payload[pos : pos+8])
				if oldOff < threshold {
					continue
				}
				if delta < 0 && oldOff < uint64(-delta) {
					return ErrMalformed
				}
				if delta > 0 && oldOff > math.MaxUint64-uint64(delta) {
					return ErrTagTooLarge
				}
				var next uint64
				if delta >= 0 {
					next = oldOff + uint64(delta)
				} else {
					next = oldOff - uint64(-delta)
				}
				binary.BigEndian.PutUint64(payload[pos:pos+8], next)
			}
		}
		return nil
	})
}

func walkMP4ContainerInPlace(buf []byte, start, end, depth int, fn func(name string, payload []byte) error) error {
	if depth > 16 {
		return ErrMalformed
	}
	boxes, err := walkMP4Slice(buf, start, end)
	if err != nil {
		return err
	}
	for _, b := range boxes {
		switch b.name {
		case "trak", "mdia", "minf", "stbl":
			if err := walkMP4ContainerInPlace(buf, b.off+b.hdr, b.off+b.n, depth+1, fn); err != nil {
				return err
			}
		case "stco", "co64":
			if err := fn(b.name, buf[b.off+b.hdr:b.off+b.n]); err != nil {
				return err
			}
		}
	}
	return nil
}
