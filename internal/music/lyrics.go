package music

// cspell:ignore SYLT USLT FEFF LRCID UNSYNCEDLYRICS Synchronised

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"path"
	"sort"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/dhowden/tag"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MaxLyricsBytes caps the lyrics text read for one track, from a tag or a
// sidecar file. A sidecar larger than this is passed over, and embedded text
// longer than this is cut. A whole album's worth of lyrics fits many times.
const MaxLyricsBytes = 256 << 10

// maxLyricLines caps how many lines one track's lyrics answer with.
const maxLyricLines = 2000

// LyricsSource names where a track's lyrics came from.
type LyricsSource string

const (
	// LyricsSourceLRC is a .lrc file beside the track with the same name.
	LyricsSourceLRC LyricsSource = "lrc"
	// LyricsSourceEmbedded is the track's own tags: ID3 SYLT or USLT, a
	// Vorbis LYRICS comment, or an MP4 lyrics atom.
	LyricsSourceEmbedded LyricsSource = "embedded"
	// LyricsSourceText is a .txt file beside the track with the same name.
	LyricsSourceText LyricsSource = "txt"
)

// Lyrics are one track's lyrics, read from the files on the Quark alone.
type Lyrics struct {
	// Source is where they came from.
	Source LyricsSource `json:"source" enum:"lrc,embedded,txt"`
	// Synced is true when every line carries the time it is sung at.
	Synced bool `json:"synced"`
	// Lines are the lyrics, in time order when synced and in file order when
	// not.
	Lines []LyricLine `json:"lines"`
}

// LyricLine is one line of lyrics.
type LyricLine struct {
	// TimeMs is when the line starts, from the track's start; 0 when the
	// lyrics are not synced.
	TimeMs int64 `json:"timeMs"`
	// Text is the line, empty for a pause between verses.
	Text string `json:"text"`
}

// ErrNotAudio is returned by FindLyrics for a path that is not an audio file.
var ErrNotAudio = errors.New("music: not an audio file")

// embeddedLyrics is what one read of a file's tags found: the unsynchronized
// texts and synced frames (ID3 SYLT/SLT and ASF WM/Lyrics_Synchronised), all
// unparsed so that a library scan does not pay for them.
type embeddedLyrics struct {
	texts      []string
	syltFrames [][]byte
	asfTexts   [][]byte
	asfSynced  [][]byte
}

// FindLyricsParams names the track whose lyrics to find.
type FindLyricsParams struct {
	Ctx context.Context
	// FS is the files namespace of the device holding the track.
	FS vfs.VFS
	// RelPath is the track's path within FS.
	RelPath string
	// Readable reports whether the caller may read a sidecar at a path in FS;
	// the caller has already been checked for the track itself.
	Readable func(relPath string) bool
}

// FindLyrics returns a track's lyrics, nil when it has none. It looks at a
// .lrc file beside the track, then the track's own tags, then a .txt file
// beside it, and takes the first that has any. Nothing leaves the Quark.
func FindLyrics(params FindLyricsParams) (*Lyrics, error) {
	relPath := accessutil.Canonical(params.RelPath)
	if !isAudioPath(relPath) {
		return nil, ErrNotAudio
	}
	info, err := params.FS.Stat(params.Ctx, relPath)
	if err != nil {
		return nil, err
	}
	if info.IsDir {
		return nil, ErrNotAudio
	}
	base := strings.TrimSuffix(relPath, path.Ext(relPath))
	if found := sidecarLyrics(params, base, ".lrc", LyricsSourceLRC); found != nil {
		return found, nil
	}
	f, err := params.FS.Open(params.Ctx, relPath)
	if err != nil {
		return nil, err
	}
	tags, err := read(f, info.Size)
	_ = f.Close()
	if err == nil {
		if found := tags.lyrics.parse(); found != nil {
			return found, nil
		}
	}
	return sidecarLyrics(params, base, ".txt", LyricsSourceText), nil
}

// sidecarLyrics reads base plus ext, or the same name with the extension in
// capitals. A sidecar the caller cannot read, that is too large or that
// cannot be read is skipped: lyrics are never worth an error.
func sidecarLyrics(params FindLyricsParams, base, ext string, source LyricsSource) *Lyrics {
	for _, name := range []string{base + ext, base + strings.ToUpper(ext)} {
		if params.Readable != nil && !params.Readable(name) {
			continue
		}
		info, err := params.FS.Stat(params.Ctx, name)
		if err != nil || info.IsDir || info.Size > MaxLyricsBytes {
			continue
		}
		text, ok := readSidecar(params.Ctx, params.FS, name)
		if !ok {
			continue
		}
		if lines, synced := parseLyrics(text); len(lines) > 0 {
			return &Lyrics{Source: source, Synced: synced, Lines: lines}
		}
	}
	return nil
}

// readSidecar reads a lyrics file of at most MaxLyricsBytes and decodes it.
func readSidecar(ctx context.Context, fsys vfs.VFS, name string) (string, bool) {
	f, err := fsys.Open(ctx, name)
	if err != nil {
		return "", false
	}
	defer func() { _ = f.Close() }()
	// Bounded: the limit is checked below, whatever size Stat reported.
	b, err := io.ReadAll(io.LimitReader(f, MaxLyricsBytes+1))
	if err != nil || len(b) > MaxLyricsBytes {
		return "", false
	}
	return decodeLyricsFile(b), true
}

// decodeLyricsFile decodes a lyrics file, which declares no encoding: UTF-16
// when it opens with a byte-order mark, UTF-8 when it is valid UTF-8, and
// Latin-1 otherwise.
func decodeLyricsFile(b []byte) string {
	switch {
	case bytes.HasPrefix(b, []byte{0xEF, 0xBB, 0xBF}):
		return strings.ToValidUTF8(string(b[3:]), "")
	case bytes.HasPrefix(b, []byte{0xFF, 0xFE}):
		return decodeUTF16(b[2:], binary.LittleEndian)
	case bytes.HasPrefix(b, []byte{0xFE, 0xFF}):
		return decodeUTF16(b[2:], binary.BigEndian)
	case utf8.Valid(b):
		return string(b)
	}
	return decodeLatin1(b)
}

func decodeUTF16(b []byte, order binary.ByteOrder) string {
	u := make([]uint16, len(b)/2)
	for i := range u {
		u[i] = order.Uint16(b[2*i:])
	}
	return strings.ToValidUTF8(string(utf16.Decode(u)), "")
}

func decodeLatin1(b []byte) string {
	r := make([]rune, len(b))
	for i, c := range b {
		r[i] = rune(c)
	}
	return string(r)
}

// libraryLyrics keeps the lyrics the tag library found, unparsed.
func libraryLyrics(m tag.Metadata) embeddedLyrics {
	raw := m.Raw()
	var found embeddedLyrics
	switch m.Format() {
	case tag.ID3v2_2, tag.ID3v2_3, tag.ID3v2_4:
		for _, base := range []string{"USLT", "ULT"} {
			for i := -1; ; i++ {
				key := base
				if i >= 0 {
					key = base + "_" + strconv.Itoa(i)
				}
				v, ok := raw[key]
				if !ok {
					break
				}
				if c, ok := v.(*tag.Comm); ok && c != nil && c.Text != "" {
					found.texts = append(found.texts, c.Text)
				}
			}
		}
		for _, base := range []string{"SYLT", "SLT"} {
			for i := -1; ; i++ {
				key := base
				if i >= 0 {
					key = base + "_" + strconv.Itoa(i)
				}
				v, ok := raw[key]
				if !ok {
					break
				}
				if b, ok := v.([]byte); ok && len(b) > 0 {
					found.syltFrames = append(found.syltFrames, b)
				}
			}
		}
	case tag.VORBIS:
		if s := m.Lyrics(); s != "" {
			found.texts = append(found.texts, s)
		}
		if s := rawString(raw, "unsyncedlyrics"); s != "" {
			found.texts = append(found.texts, s)
		}
	default:
		if s := m.Lyrics(); s != "" {
			found.texts = append(found.texts, s)
		}
	}
	return found
}

// parse turns embedded lyrics into Lyrics: a synced frame timed in
// milliseconds first (ID3 SYLT/SLT or ASF WM/Lyrics_Synchronised), then the
// unsynchronized text (ID3 USLT/ULT, Vorbis LYRICS/UNSYNCEDLYRICS, MP4 ©lyr,
// or ASF WM/Lyrics), which may itself hold LRC timestamps.
func (e embeddedLyrics) parse() *Lyrics {
	for _, b := range e.syltFrames {
		if lines := parseSYLT(b); len(lines) > 0 {
			return &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: lines}
		}
	}
	for _, b := range e.asfSynced {
		if lines := parseASFSyncedLyrics(b); len(lines) > 0 {
			return &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: lines}
		}
	}
	for _, text := range e.texts {
		if found := parseEmbeddedText(text); found != nil {
			return found
		}
	}
	for _, b := range e.asfTexts {
		text := strings.TrimRight(decodeUTF16(b, binary.LittleEndian), "\x00")
		if found := parseEmbeddedText(text); found != nil {
			return found
		}
	}
	return nil
}

// parseEmbeddedText caps text at MaxLyricsBytes on a UTF-8 rune boundary and
// parses it as LRC or plain lines.
func parseEmbeddedText(text string) *Lyrics {
	if len(text) > MaxLyricsBytes {
		cut := MaxLyricsBytes
		for cut > 0 && !utf8.RuneStart(text[cut]) {
			cut--
		}
		text = text[:cut]
	}
	if lines, synced := parseLyrics(text); len(lines) > 0 {
		return &Lyrics{Source: LyricsSourceEmbedded, Synced: synced, Lines: lines}
	}
	return nil
}

// parseLyrics reads LRC or plain text. Lines with [mm:ss.xx] timestamps make
// the lyrics synced; a line with several timestamps repeats at each, word
// timestamps (<mm:ss.xx>) are dropped, and [offset:ms] moves every line
// earlier by ms. ID tags such as [ar:Artist] are dropped. Text with no
// timestamp at all is plain lyrics, line by line, without the blank lines
// at either end.
func parseLyrics(text string) (lines []LyricLine, synced bool) {
	text = strings.TrimPrefix(text, "\uFEFF")
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	var timed, plain []LyricLine
	var offset int64
	for raw := range strings.SplitSeq(text, "\n") {
		rest, times, idTag := splitLRCTags(raw)
		switch {
		case len(times) > 0:
			line := cleanText(stripWordTimes(rest))
			for _, t := range times {
				timed = append(timed, LyricLine{TimeMs: t, Text: line})
			}
		case idTag != "":
			if v, ok := strings.CutPrefix(idTag, "offset:"); ok {
				offset, _ = strconv.ParseInt(strings.TrimSpace(v), 10, 64)
			}
		default:
			plain = append(plain, LyricLine{Text: cleanText(raw)})
		}
		if len(timed) > maxLyricLines || len(plain) > 4*maxLyricLines {
			break
		}
	}
	if len(timed) > 0 {
		for i := range timed {
			timed[i].TimeMs = max(0, timed[i].TimeMs-offset)
		}
		sort.SliceStable(timed, func(i, j int) bool { return timed[i].TimeMs < timed[j].TimeMs })
		return timed[:min(len(timed), maxLyricLines)], true
	}
	for len(plain) > 0 && plain[0].Text == "" {
		plain = plain[1:]
	}
	for len(plain) > 0 && plain[len(plain)-1].Text == "" {
		plain = plain[:len(plain)-1]
	}
	return plain[:min(len(plain), maxLyricLines)], false
}

// splitLRCTags takes the bracketed tags off the front of an LRC line. It
// returns what follows them and their times in milliseconds, or, for a line
// that is one ID tag such as [ar:Artist], that tag's lowercased contents.
func splitLRCTags(line string) (rest string, times []int64, idTag string) {
	rest = strings.TrimSpace(line)
	for strings.HasPrefix(rest, "[") {
		end := strings.IndexByte(rest, ']')
		if end < 0 {
			break
		}
		inside := rest[1:end]
		if t, ok := parseLRCTime(inside); ok {
			times = append(times, t)
			rest = rest[end+1:]
			continue
		}
		if len(times) == 0 && strings.TrimSpace(rest[end+1:]) == "" && isLRCIDTag(inside) {
			return "", nil, strings.ToLower(inside)
		}
		break
	}
	if len(times) == 0 {
		return line, nil, ""
	}
	return rest, times, ""
}

// isLRCIDTag reports whether s is key:value with a key of letters, as in
// ar:Artist or offset:+250.
func isLRCIDTag(s string) bool {
	key, _, ok := strings.Cut(s, ":")
	if !ok || key == "" {
		return false
	}
	for _, c := range key {
		if (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') {
			return false
		}
	}
	return true
}

// parseLRCTime reads mm:ss, mm:ss.f, mm:ss.ff, mm:ss.fff or mm:ss:ff as
// milliseconds.
func parseLRCTime(s string) (int64, bool) {
	minutes, rest, ok := strings.Cut(s, ":")
	if !ok || len(minutes) == 0 || len(minutes) > 3 || len(rest) < 2 {
		return 0, false
	}
	m, ok := digits(minutes)
	if !ok {
		return 0, false
	}
	sec, ok := digits(rest[:2])
	if !ok || sec > 59 {
		return 0, false
	}
	ms := (m*60 + sec) * 1000
	frac := rest[2:]
	if frac == "" {
		return ms, true
	}
	if frac[0] != '.' && frac[0] != ':' {
		return 0, false
	}
	frac = frac[1:]
	if len(frac) == 0 || len(frac) > 3 {
		return 0, false
	}
	f, ok := digits(frac)
	if !ok {
		return 0, false
	}
	for range 3 - len(frac) {
		f *= 10
	}
	return ms + f, true
}

// digits parses a run of ASCII digits, refusing anything else.
func digits(s string) (int64, bool) {
	var n int64
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, false
		}
		n = n*10 + int64(c-'0')
	}
	return n, s != ""
}

// stripWordTimes drops enhanced LRC's word timestamps, <mm:ss.xx>.
func stripWordTimes(s string) string {
	if !strings.Contains(s, "<") {
		return s
	}
	var b strings.Builder
	for {
		start := strings.IndexByte(s, '<')
		if start < 0 {
			break
		}
		end := strings.IndexByte(s[start:], '>')
		if end < 0 {
			break
		}
		if _, ok := parseLRCTime(s[start+1 : start+end]); !ok {
			b.WriteString(s[:start+end+1])
			s = s[start+end+1:]
			continue
		}
		b.WriteString(s[:start])
		s = s[start+end+1:]
	}
	b.WriteString(s)
	return strings.Join(strings.Fields(b.String()), " ")
}

// ID3 text encodings.
const (
	id3Latin1  = 0
	id3UTF16   = 1
	id3UTF16BE = 2
	id3UTF8    = 3
)

// syltMilliseconds is the SYLT time stamp format counting milliseconds;
// the other one counts MPEG frames, which this package does not follow.
const syltMilliseconds = 2

// syncedEntry is one text-and-timestamp pair from ID3 SYLT or ASF
// WM/Lyrics_Synchronised before syllable lines are joined.
type syncedEntry struct {
	text string
	ms   int64
}

// joinSyncedEntries turns synced lyric entries into sorted lines. Entries that
// carry newlines are treated as syllable transcripts joined at each newline and
// timed by their first syllable; entries without newlines become one line each.
func joinSyncedEntries(entries []syncedEntry, breaks bool) []LyricLine {
	if len(entries) == 0 {
		return nil
	}
	var lines []LyricLine
	newLine := true
	for _, e := range entries {
		text := strings.ReplaceAll(e.text, "\r", "\n")
		if strings.HasPrefix(text, "\n") || !breaks {
			newLine = true
		}
		if newLine {
			lines = append(lines, LyricLine{TimeMs: e.ms})
		}
		last := &lines[len(lines)-1]
		last.Text = cleanText(last.Text + strings.Trim(text, "\n"))
		newLine = strings.HasSuffix(text, "\n")
		if len(lines) >= maxLyricLines {
			break
		}
	}
	sort.SliceStable(lines, func(i, j int) bool { return lines[i].TimeMs < lines[j].TimeMs })
	return lines
}

// parseSYLT reads an ID3 SYLT frame: encoding, language, time stamp format,
// content type, a descriptor, then text and a 32-bit time, repeated. A frame
// whose entries carry newlines is a syllable-by-syllable transcript, joined
// into a line at each newline and timed by its first syllable; one without
// is a line per entry.
func parseSYLT(b []byte) []LyricLine {
	if len(b) < 6 || b[4] != syltMilliseconds || b[0] > id3UTF8 {
		return nil
	}
	enc := b[0]
	_, b, ok := cutID3Text(b[6:], enc)
	if !ok {
		return nil
	}
	var entries []syncedEntry
	breaks := false
	for len(b) > 0 && len(entries) < 8*maxLyricLines {
		var text string
		if text, b, ok = cutID3Text(b, enc); !ok || len(b) < 4 {
			break
		}
		entries = append(entries, syncedEntry{text: text, ms: int64(binary.BigEndian.Uint32(b))})
		b = b[4:]
		breaks = breaks || strings.ContainsAny(text, "\r\n")
	}
	return joinSyncedEntries(entries, breaks)
}

// parseASFSyncedLyrics reads an ASF WM/Lyrics_Synchronised binary value:
// 1-byte time stamp format (2 = milliseconds), 1-byte content type, 4-byte
// little-endian lyrics byte length, a NUL-terminated UTF-16LE descriptor, then
// repeated NUL-terminated UTF-16LE text and 4-byte little-endian millisecond
// timestamps.
func parseASFSyncedLyrics(b []byte) []LyricLine {
	if len(b) < 6 || len(b) > MaxLyricsBytes || b[0] != syltMilliseconds {
		return nil
	}
	lyricsLen := binary.LittleEndian.Uint32(b[2:6])
	end := utf16Terminator(b[6:])
	if end < 0 {
		return nil
	}
	rest := b[6+end+2:]
	if lyricsLen == 0 || uint64(lyricsLen) > uint64(len(rest)) {
		return nil
	}
	rest = rest[:lyricsLen]
	var entries []syncedEntry
	breaks := false
	for len(rest) > 0 && len(entries) < 8*maxLyricLines {
		end := utf16Terminator(rest)
		if end < 0 || len(rest) < end+2+4 {
			break
		}
		text := decodeUTF16(rest[:end], binary.LittleEndian)
		ms := int64(binary.LittleEndian.Uint32(rest[end+2:]))
		rest = rest[end+2+4:]
		entries = append(entries, syncedEntry{text: text, ms: ms})
		breaks = breaks || strings.ContainsAny(text, "\r\n")
	}
	return joinSyncedEntries(entries, breaks)
}

// cutID3Text reads one terminated string in an ID3 encoding off the front of
// b and returns it decoded and what follows its terminator.
func cutID3Text(b []byte, enc byte) (string, []byte, bool) {
	if enc == id3UTF16 || enc == id3UTF16BE {
		end := utf16Terminator(b)
		if end < 0 {
			return "", nil, false
		}
		s, order := b[:end], binary.ByteOrder(binary.BigEndian)
		switch {
		case bytes.HasPrefix(s, []byte{0xFF, 0xFE}):
			s, order = s[2:], binary.LittleEndian
		case bytes.HasPrefix(s, []byte{0xFE, 0xFF}):
			s = s[2:]
		}
		return decodeUTF16(s, order), b[end+2:], true
	}
	end := bytes.IndexByte(b, 0)
	if end < 0 {
		return "", nil, false
	}
	if enc == id3UTF8 {
		return strings.ToValidUTF8(string(b[:end]), ""), b[end+1:], true
	}
	return decodeLatin1(b[:end]), b[end+1:], true
}
