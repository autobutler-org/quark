package music

// cspell:ignore ALBUMARTIST MusicBrainz

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"path"
	"strings"
	"unicode/utf8"
)

var (
	// ErrWriteUnsupported is returned when attempting to write tags to a format
	// that Quark does not support editing (such as WAV, WMA, ADTS AAC, or
	// multiplexed Ogg).
	ErrWriteUnsupported = errors.New("music: tag editing is not supported for this format")
	// ErrEmptyPatch is returned when a TagPatch specifies no fields to change.
	ErrEmptyPatch = errors.New("music: no tag fields to update")
	// ErrInvalidTagValue is returned when a TagPatch carries a value outside
	// accepted bounds (such as invalid UTF-8, embedded NUL, oversized text, or
	// out-of-range track/disc/year numbers).
	ErrInvalidTagValue = errors.New("music: invalid tag value")
)

// CanWriteTags reports whether a file path has an audio extension whose
// embedded tags Quark can rewrite safely (MP3, FLAC, Ogg, Opus, M4A, M4B).
func CanWriteTags(relPath string) bool {
	switch strings.ToLower(path.Ext(relPath)) {
	case ".mp3", ".flac", ".ogg", ".opus", ".m4a", ".m4b":
		return true
	}
	return false
}

// TagPatch names the subset of metadata fields to update on one or more tracks.
// A nil field leaves the file's existing value untouched; an empty string or 0
// clears that field.
type TagPatch struct {
	Title       *string `json:"title,omitempty"`
	Artist      *string `json:"artist,omitempty"`
	AlbumArtist *string `json:"albumArtist,omitempty"`
	Album       *string `json:"album,omitempty"`
	Genre       *string `json:"genre,omitempty"`
	TrackNo     *int    `json:"trackNo,omitempty"`
	DiscNo      *int    `json:"discNo,omitempty"`
	Year        *int    `json:"year,omitempty"`
}

// Empty reports whether no field in the patch is set.
func (p TagPatch) Empty() bool {
	return p.Title == nil &&
		p.Artist == nil &&
		p.AlbumArtist == nil &&
		p.Album == nil &&
		p.Genre == nil &&
		p.TrackNo == nil &&
		p.DiscNo == nil &&
		p.Year == nil
}

// Validate checks every set field in p against text and numeric bounds and
// returns a normalized copy (with surrounding whitespace trimmed from text
// fields).
func (p TagPatch) Validate() (TagPatch, error) {
	if p.Empty() {
		return TagPatch{}, ErrEmptyPatch
	}
	out := p
	checkStr := func(sp **string, name string) error {
		if *sp == nil {
			return nil
		}
		v := strings.TrimSpace(**sp)
		if !utf8.ValidString(v) {
			return fmt.Errorf("%w: %s is not valid UTF-8", ErrInvalidTagValue, name)
		}
		if strings.IndexByte(v, 0) >= 0 {
			return fmt.Errorf("%w: %s contains NUL byte", ErrInvalidTagValue, name)
		}
		if len(v) > maxTextBytes {
			return fmt.Errorf("%w: %s exceeds %d bytes", ErrInvalidTagValue, name, maxTextBytes)
		}
		*sp = &v
		return nil
	}
	for _, field := range []struct {
		ptr  **string
		name string
	}{
		{&out.Title, "title"},
		{&out.Artist, "artist"},
		{&out.AlbumArtist, "albumArtist"},
		{&out.Album, "album"},
		{&out.Genre, "genre"},
	} {
		if err := checkStr(field.ptr, field.name); err != nil {
			return TagPatch{}, err
		}
	}
	if out.TrackNo != nil && (*out.TrackNo < 0 || *out.TrackNo > 9999) {
		return TagPatch{}, fmt.Errorf("%w: trackNo out of range", ErrInvalidTagValue)
	}
	if out.DiscNo != nil && (*out.DiscNo < 0 || *out.DiscNo > 9999) {
		return TagPatch{}, fmt.Errorf("%w: discNo out of range", ErrInvalidTagValue)
	}
	if out.Year != nil && (*out.Year < 0 || *out.Year > 9999) {
		return TagPatch{}, fmt.Errorf("%w: year out of range", ErrInvalidTagValue)
	}
	return out, nil
}

// RewriteTagsParams names the audio file and the tag edits to stream onto it.
type RewriteTagsParams struct {
	// File is the audio file, read at offsets and never whole. A vfs.File
	// satisfies it.
	File io.ReaderAt
	// Size is the file's size from Stat.
	Size int64
	// Patch is the fields to change. Nil fields are preserved byte-for-byte.
	Patch TagPatch
}

// RewriteTagsResult holds the streaming reader for the rewritten audio file.
type RewriteTagsResult struct {
	// Reader streams the complete rewritten file: updated metadata followed by
	// untouched audio streamed directly from File.
	Reader io.Reader
	// Format is the container format rewritten ("mp3", "flac", "ogg", "m4a").
	Format string
}

// RewriteTags parses and validates the file's tag container, applies Patch only
// to the specified fields while preserving all other tags and audio data, and
// returns a streaming Reader that produces the rewritten file without buffering
// its audio payload. If the file cannot be parsed or is not a writable format,
// RewriteTags returns an error before any output is produced.
func RewriteTags(params RewriteTagsParams) (RewriteTagsResult, error) {
	patch, err := params.Patch.Validate()
	if err != nil {
		return RewriteTagsResult{}, err
	}
	if params.File == nil || params.Size < 12 {
		return RewriteTagsResult{}, ErrWriteUnsupported
	}
	head := make([]byte, 16)
	if err := readFull(params.File, 0, head); err != nil {
		head = head[:12]
		if err := readFull(params.File, 0, head); err != nil {
			return RewriteTagsResult{}, ErrWriteUnsupported
		}
	}
	switch {
	case string(head[0:4]) == "fLaC":
		r, err := rewriteFLAC(params.File, params.Size, patch)
		return RewriteTagsResult{Reader: r, Format: "flac"}, err
	case string(head[0:4]) == "OggS":
		r, err := rewriteOgg(params.File, params.Size, patch)
		return RewriteTagsResult{Reader: r, Format: "ogg"}, err
	case string(head[4:8]) == "ftyp":
		r, err := rewriteMP4(params.File, params.Size, patch)
		return RewriteTagsResult{Reader: r, Format: "m4a"}, err
	case string(head[0:4]) == "RIFF" && string(head[8:12]) == "WAVE":
		return RewriteTagsResult{}, ErrWriteUnsupported
	case len(head) == 16 && bytes.Equal(head, asfHeaderGUID):
		return RewriteTagsResult{}, ErrWriteUnsupported
	case string(head[0:3]) == "ID3", head[0] == 0xFF && head[1]&0xE0 == 0xE0:
		r, err := rewriteMP3(params.File, params.Size, patch)
		return RewriteTagsResult{Reader: r, Format: "mp3"}, err
	}
	return RewriteTagsResult{}, ErrWriteUnsupported
}

// patchVorbisComment updates only the fields set in patch inside a raw Vorbis
// comment block (vendor string, count, comments), preserving the vendor string
// and all unedited comments (such as ReplayGain, Lyrics, MusicBrainz IDs, and
// METADATA_BLOCK_PICTURE) byte-for-byte in their original order.
func patchVorbisComment(raw []byte, patch TagPatch, maxLen int) ([]byte, error) {
	var vendor []byte
	var existing [][]byte
	if len(raw) == 0 {
		vendor = []byte("quark")
	} else {
		if err := checkVorbisComment(bytes.NewReader(raw), int64(len(raw))); err != nil {
			return nil, err
		}
		off := 0
		if len(raw) < 4 {
			return nil, ErrMalformed
		}
		vLen := int(binary.LittleEndian.Uint32(raw[off : off+4]))
		off += 4
		if vLen < 0 || off+vLen+4 > len(raw) {
			return nil, ErrMalformed
		}
		vendor = raw[off : off+vLen]
		off += vLen
		count := int(binary.LittleEndian.Uint32(raw[off : off+4]))
		off += 4
		if count > maxBoxes {
			return nil, ErrTagTooLarge
		}
		existing = make([][]byte, 0, count)
		for range count {
			if off+4 > len(raw) {
				return nil, ErrMalformed
			}
			l := int(binary.LittleEndian.Uint32(raw[off : off+4]))
			off += 4
			if l < 0 || off+l > len(raw) {
				return nil, ErrMalformed
			}
			existing = append(existing, raw[off:off+l])
			off += l
		}
	}

	dropKeys := map[string]bool{}
	if patch.Title != nil {
		dropKeys["TITLE"] = true
	}
	if patch.Artist != nil {
		dropKeys["ARTIST"] = true
	}
	if patch.AlbumArtist != nil {
		dropKeys["ALBUMARTIST"] = true
	}
	if patch.Album != nil {
		dropKeys["ALBUM"] = true
	}
	if patch.Genre != nil {
		dropKeys["GENRE"] = true
	}
	if patch.TrackNo != nil {
		dropKeys["TRACKNUMBER"] = true
	}
	if patch.DiscNo != nil {
		dropKeys["DISCNUMBER"] = true
	}
	if patch.Year != nil {
		dropKeys["DATE"] = true
		dropKeys["YEAR"] = true
	}

	var trackTotal, discTotal string
	kept := make([][]byte, 0, len(existing)+8)
	for _, entry := range existing {
		eq := bytes.IndexByte(entry, '=')
		if eq <= 0 {
			kept = append(kept, entry)
			continue
		}
		key := strings.ToUpper(string(entry[:eq]))
		if key == "TRACKNUMBER" && trackTotal == "" {
			trackTotal = slashTotal(string(entry[eq+1:]))
		}
		if key == "DISCNUMBER" && discTotal == "" {
			discTotal = slashTotal(string(entry[eq+1:]))
		}
		if dropKeys[key] {
			continue
		}
		kept = append(kept, entry)
	}

	appendComment := func(key, val string) {
		if val == "" {
			return
		}
		kept = append(kept, []byte(key+"="+val))
	}
	if patch.Title != nil {
		appendComment("TITLE", *patch.Title)
	}
	if patch.Artist != nil {
		appendComment("ARTIST", *patch.Artist)
	}
	if patch.AlbumArtist != nil {
		appendComment("ALBUMARTIST", *patch.AlbumArtist)
	}
	if patch.Album != nil {
		appendComment("ALBUM", *patch.Album)
	}
	if patch.Genre != nil {
		appendComment("GENRE", *patch.Genre)
	}
	if patch.TrackNo != nil && *patch.TrackNo > 0 {
		appendComment("TRACKNUMBER", formatNumberWithTotal(*patch.TrackNo, trackTotal))
	}
	if patch.DiscNo != nil && *patch.DiscNo > 0 {
		appendComment("DISCNUMBER", formatNumberWithTotal(*patch.DiscNo, discTotal))
	}
	if patch.Year != nil && *patch.Year > 0 {
		appendComment("DATE", fmt.Sprintf("%04d", *patch.Year))
	}

	totalLen := 4 + len(vendor) + 4
	for _, entry := range kept {
		totalLen += 4 + len(entry)
		if totalLen > maxLen {
			return nil, ErrTagTooLarge
		}
	}
	buf := make([]byte, 0, totalLen)
	buf = binary.LittleEndian.AppendUint32(buf, uint32(len(vendor)))
	buf = append(buf, vendor...)
	buf = binary.LittleEndian.AppendUint32(buf, uint32(len(kept)))
	for _, entry := range kept {
		buf = binary.LittleEndian.AppendUint32(buf, uint32(len(entry)))
		buf = append(buf, entry...)
	}
	return buf, nil
}

// slashTotal extracts the denominator from a "3/12" track or disc string, or
// returns "" when absent or non-numeric.
func slashTotal(s string) string {
	idx := strings.IndexByte(s, '/')
	if idx < 0 {
		return ""
	}
	tot := strings.TrimSpace(s[idx+1:])
	if tot == "" || len(tot) > 4 {
		return ""
	}
	for i := range len(tot) {
		if tot[i] < '0' || tot[i] > '9' {
			return ""
		}
	}
	return tot
}

func formatNumberWithTotal(n int, total string) string {
	if total != "" {
		return fmt.Sprintf("%d/%s", n, total)
	}
	return fmt.Sprintf("%d", n)
}
