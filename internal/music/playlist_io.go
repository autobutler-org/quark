package music

// cspell:ignore EXTALB EXTART numberofentries tracklist rtsp

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/text/unicode/norm"
)

// PlaylistExportFormat names a supported playlist serialization format.
type PlaylistExportFormat string

const (
	// PlaylistFormatM3U8 is Quark's native UTF-8 extended M3U format.
	PlaylistFormatM3U8 PlaylistExportFormat = "m3u8"
	// PlaylistFormatM3U is the classic extended M3U format.
	PlaylistFormatM3U PlaylistExportFormat = "m3u"
	// PlaylistFormatPLS is the INI-style PLS v2 playlist format.
	PlaylistFormatPLS PlaylistExportFormat = "pls"
	// PlaylistFormatXSPF is the XML Shareable Playlist Format (v1).
	PlaylistFormatXSPF PlaylistExportFormat = "xspf"
	// PlaylistFormatNSP exports a smart playlist's portable JSON rules (.nsp).
	PlaylistFormatNSP PlaylistExportFormat = "nsp"
)

// Playlist import/export error sentinels.
var (
	// ErrUnsupportedPlaylistFormat reports an unrecognized export or import format.
	ErrUnsupportedPlaylistFormat = errors.New("unsupported playlist format")
	// ErrMalformedPlaylist reports a playlist file that could not be parsed.
	ErrMalformedPlaylist = errors.New("malformed playlist file")
	// ErrEmptyPlaylistImport reports a parsed playlist file containing no track entries.
	ErrEmptyPlaylistImport = errors.New("playlist file contains no songs")
)

// PlaylistImportMatchKind records how an imported entry matched a track in the
// caller's library.
type PlaylistImportMatchKind string

const (
	MatchKindExactPath     PlaylistImportMatchKind = "exact_path"
	MatchKindRelocatedPath PlaylistImportMatchKind = "relocated_path"
	MatchKindByTags        PlaylistImportMatchKind = "by_tags"
	MatchKindUnmatched     PlaylistImportMatchKind = "unmatched"
	MatchKindSkippedRemote PlaylistImportMatchKind = "skipped_remote"
)

// ImportedTrackEntry is one parsed song entry read from an M3U, M3U8, PLS, or
// XSPF file before path or tag matching.
type ImportedTrackEntry struct {
	RawPath    string
	Serial     string
	Title      string
	Artist     string
	Album      string
	DurationMs int64
	RawExtInf  string
}

// ParsedPlaylistFile holds the title and ordered entries read from a playlist file.
type ParsedPlaylistFile struct {
	Format  PlaylistExportFormat
	Title   string
	Entries []ImportedTrackEntry
}

// ImportUnmatchedTrack describes one song from an imported playlist file that
// could not be matched to a readable track on this Quark.
type ImportUnmatchedTrack struct {
	Index   int    `json:"index"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
	Album   string `json:"album"`
	RawPath string `json:"rawPath"`
	Reason  string `json:"reason"`
	Remote  bool   `json:"remote"`
}

// ImportPlaylistResult summarizes an imported playlist and how each entry matched.
type ImportPlaylistResult struct {
	Playlist         Playlist               `json:"playlist"`
	TotalCount       int                    `json:"totalCount"`
	MatchedCount     int                    `json:"matchedCount"`
	UnmatchedCount   int                    `json:"unmatchedCount"`
	MatchedExact     int                    `json:"matchedExact"`
	MatchedRelocated int                    `json:"matchedRelocated"`
	MatchedByTags    int                    `json:"matchedByTags"`
	SkippedRemote    int                    `json:"skippedRemote"`
	Unmatched        []ImportUnmatchedTrack `json:"unmatched"`
}

// ParseExportFormat validates and normalizes a format query string, defaulting
// empty strings to m3u8.
func ParseExportFormat(raw string) (PlaylistExportFormat, error) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "", "m3u8":
		return PlaylistFormatM3U8, nil
	case "m3u":
		return PlaylistFormatM3U, nil
	case "pls":
		return PlaylistFormatPLS, nil
	case "xspf":
		return PlaylistFormatXSPF, nil
	case "nsp":
		return PlaylistFormatNSP, nil
	default:
		return "", ErrUnsupportedPlaylistFormat
	}
}

// PlaylistFormatMeta returns the HTTP Content-Type and file extension (with
// leading dot) for a validated PlaylistExportFormat.
func PlaylistFormatMeta(format PlaylistExportFormat) (contentType, ext string) {
	switch format {
	case PlaylistFormatM3U:
		return "audio/x-mpegurl; charset=utf-8", ".m3u"
	case PlaylistFormatPLS:
		return "audio/x-scpls; charset=utf-8", ".pls"
	case PlaylistFormatXSPF:
		return "application/xspf+xml; charset=utf-8", ".xspf"
	case PlaylistFormatNSP:
		return SmartPlaylistContentType, SmartPlaylistExtension
	default:
		return M3U8ContentType, PlaylistExtension
	}
}

// ExportPlaylistParams streams one of the caller's playlists in the requested format.
type ExportPlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Access   accessutil.Access
	Username string
	Name     string
	Format   PlaylistExportFormat
}

// PreparedPlaylistExport holds the validated playlist data ready to stream to
// an io.Writer after HTTP headers are written.
type PreparedPlaylistExport struct {
	Name        string
	Format      PlaylistExportFormat
	ContentType string
	Extension   string
	PlaylistDir string
	Playlist    Playlist
	RawNSP      []byte
}

// PreparePlaylistExport loads and validates username's playlist (static .m3u8
// or smart .nsp) for export before any response bytes are written.
func PreparePlaylistExport(params ExportPlaylistParams) (PreparedPlaylistExport, error) {
	format, err := ParseExportFormat(string(params.Format))
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	if format == PlaylistFormatNSP {
		return prepareSmartPlaylistExport(params, format)
	}
	playlist, err := GetPlaylist(GetPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		Username: params.Username,
		Name:     params.Name,
	})
	if errors.Is(err, ErrPlaylistNotFound) {
		return prepareSmartPlaylistExport(params, format)
	}
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	contentType, ext := PlaylistFormatMeta(format)
	return PreparedPlaylistExport{
		Name:        playlist.Name,
		Format:      format,
		ContentType: contentType,
		Extension:   ext,
		PlaylistDir: PlaylistsDir(params.Username),
		Playlist:    playlist,
	}, nil
}

// StreamTo streams the prepared export to w in its chosen format.
func (p PreparedPlaylistExport) StreamTo(w io.Writer) error {
	switch p.Format {
	case PlaylistFormatM3U8:
		return FormatPlaylistM3U(w, p.PlaylistDir, p.Playlist.Tracks, true)
	case PlaylistFormatM3U:
		return FormatPlaylistM3U(w, p.PlaylistDir, p.Playlist.Tracks, false)
	case PlaylistFormatPLS:
		return FormatPlaylistPLS(w, p.PlaylistDir, p.Playlist.Tracks)
	case PlaylistFormatXSPF:
		return FormatPlaylistXSPF(w, p.PlaylistDir, p.Name, p.Playlist.Tracks)
	case PlaylistFormatNSP:
		_, err := w.Write(p.RawNSP)
		return err
	default:
		return ErrUnsupportedPlaylistFormat
	}
}

// FormatPlaylistM3U streams tracks as an extended M3U/M3U8 playlist with POSIX
// relative paths for internal-drive tracks. When includeQuarkSerial is true,
// USB-drive tracks carry #EXT-QUARK-SERIAL:<serial>.
func FormatPlaylistM3U(w io.Writer, playlistDir string, tracks []PlaylistTrack, includeQuarkSerial bool) error {
	if len(tracks) > MaxPlaylistEntries {
		return ErrTooManyPlaylistEntries
	}
	bw := bufio.NewWriter(w)
	if _, err := bw.WriteString(extM3UHeader + "\n"); err != nil {
		return err
	}
	for _, tr := range tracks {
		dur := -1
		if tr.DurationMs > 0 {
			dur = int(math.Round(float64(tr.DurationMs) / 1000.0))
		}
		title := sanitizeM3U8Line(extInfTitle(tr.Artist, tr.Title))
		if title == "" {
			title = sanitizeM3U8Line(tr.Title)
		}
		if _, err := fmt.Fprintf(bw, "%s%d,%s\n", extInfPrefix, dur, title); err != nil {
			return err
		}
		if includeQuarkSerial && tr.Serial != "" {
			if _, err := fmt.Fprintf(bw, "%s%s\n", extQuarkSerialPrefix, sanitizeM3U8Line(tr.Serial)); err != nil {
				return err
			}
		}
		linePath := exportTrackPath(playlistDir, tr)
		if _, err := bw.WriteString(linePath + "\n"); err != nil {
			return err
		}
	}
	return bw.Flush()
}

// FormatPlaylistPLS streams tracks as a PLS version 2 playlist with POSIX
// relative paths for internal-drive tracks.
func FormatPlaylistPLS(w io.Writer, playlistDir string, tracks []PlaylistTrack) error {
	if len(tracks) > MaxPlaylistEntries {
		return ErrTooManyPlaylistEntries
	}
	bw := bufio.NewWriter(w)
	if _, err := bw.WriteString("[playlist]\n"); err != nil {
		return err
	}
	for i, tr := range tracks {
		n := i + 1
		linePath := exportTrackPath(playlistDir, tr)
		title := sanitizeM3U8Line(extInfTitle(tr.Artist, tr.Title))
		if title == "" {
			title = sanitizeM3U8Line(tr.Title)
		}
		length := -1
		if tr.DurationMs > 0 {
			length = int(math.Round(float64(tr.DurationMs) / 1000.0))
		}
		if _, err := fmt.Fprintf(bw, "File%d=%s\n", n, linePath); err != nil {
			return err
		}
		if title != "" {
			if _, err := fmt.Fprintf(bw, "Title%d=%s\n", n, title); err != nil {
				return err
			}
		}
		if _, err := fmt.Fprintf(bw, "Length%d=%d\n", n, length); err != nil {
			return err
		}
	}
	if _, err := fmt.Fprintf(bw, "NumberOfEntries=%d\nVersion=2\n", len(tracks)); err != nil {
		return err
	}
	return bw.Flush()
}

type xspfPlaylistXML struct {
	XMLName   xml.Name       `xml:"http://xspf.org/ns/0/ playlist"`
	Version   string         `xml:"version,attr"`
	Title     string         `xml:"title,omitempty"`
	TrackList []xspfTrackXML `xml:"trackList>track"`
}

type xspfTrackXML struct {
	Location string `xml:"location"`
	Title    string `xml:"title,omitempty"`
	Creator  string `xml:"creator,omitempty"`
	Album    string `xml:"album,omitempty"`
	Duration int64  `xml:"duration,omitempty"`
}

// FormatPlaylistXSPF streams tracks as an XSPF v1 XML document with
// percent-encoded relative paths and full available metadata.
func FormatPlaylistXSPF(w io.Writer, playlistDir, playlistName string, tracks []PlaylistTrack) error {
	if len(tracks) > MaxPlaylistEntries {
		return ErrTooManyPlaylistEntries
	}
	bw := bufio.NewWriter(w)
	if _, err := bw.WriteString(xml.Header); err != nil {
		return err
	}
	doc := xspfPlaylistXML{
		Version:   "1",
		Title:     playlistName,
		TrackList: make([]xspfTrackXML, 0, len(tracks)),
	}
	for _, tr := range tracks {
		loc := encodeXSPFLocation(exportTrackPath(playlistDir, tr))
		item := xspfTrackXML{
			Location: loc,
			Title:    tr.Title,
			Creator:  tr.Artist,
			Album:    tr.Album,
		}
		if tr.DurationMs > 0 {
			item.Duration = tr.DurationMs
		}
		doc.TrackList = append(doc.TrackList, item)
	}
	enc := xml.NewEncoder(bw)
	enc.Indent("", "  ")
	if err := enc.Encode(doc); err != nil {
		return err
	}
	if err := bw.WriteByte('\n'); err != nil {
		return err
	}
	return bw.Flush()
}

func exportTrackPath(playlistDir string, tr PlaylistTrack) string {
	if tr.Missing {
		if raw := sanitizeM3U8Line(tr.RawPath); raw != "" {
			return raw
		}
		if tr.Serial == "" && tr.RelPath != "" {
			return RelativePlaylistPath(playlistDir, tr.RelPath)
		}
		return sanitizeM3U8Line(tr.RelPath)
	}
	if tr.Serial != "" {
		return sanitizeM3U8Line(tr.RelPath)
	}
	if tr.RelPath != "" {
		return RelativePlaylistPath(playlistDir, tr.RelPath)
	}
	return sanitizeM3U8Line(tr.RawPath)
}

func encodeXSPFLocation(p string) string {
	if p == "" {
		return ""
	}
	if hasURIScheme(p) {
		return p
	}
	parts := strings.Split(p, "/")
	for i, seg := range parts {
		if seg == "" || seg == "." || seg == ".." {
			continue
		}
		parts[i] = url.PathEscape(seg)
	}
	return strings.Join(parts, "/")
}

// ParsePlaylistFile parses an M3U, M3U8, PLS, or XSPF playlist from r with
// strict byte (MaxPlaylistBytes) and entry (MaxPlaylistEntries) bounds.
// Format is determined from explicitFormat, then filename extension, then
// content sniffing.
func ParsePlaylistFile(r io.Reader, filename string, explicitFormat string) (ParsedPlaylistFile, error) {
	format, err := detectImportFormat(filename, explicitFormat)
	if err != nil {
		return ParsedPlaylistFile{}, err
	}

	// Wrap in a bounded reader so no parser can read more than MaxPlaylistBytes.
	limited := &io.LimitedReader{R: r, N: MaxPlaylistBytes + 1}
	br := bufio.NewReaderSize(limited, 8192)

	if format == "" {
		format, err = sniffPlaylistFormat(br)
		if err != nil {
			return ParsedPlaylistFile{}, err
		}
	}

	var parsed ParsedPlaylistFile
	switch format {
	case PlaylistFormatM3U8, PlaylistFormatM3U:
		parsed, err = parseImportedM3U(br, limited, format)
	case PlaylistFormatPLS:
		parsed, err = parseImportedPLS(br, limited)
	case PlaylistFormatXSPF:
		parsed, err = parseImportedXSPF(br, limited)
	default:
		return ParsedPlaylistFile{}, ErrUnsupportedPlaylistFormat
	}
	if err != nil {
		return ParsedPlaylistFile{}, err
	}
	if limited.N == 0 {
		return ParsedPlaylistFile{}, ErrPlaylistTooLarge
	}
	return parsed, nil
}

func detectImportFormat(filename, explicitFormat string) (PlaylistExportFormat, error) {
	if strings.TrimSpace(explicitFormat) != "" {
		return ParseExportFormat(explicitFormat)
	}
	ext := strings.ToLower(path.Ext(strings.TrimSpace(filename)))
	switch ext {
	case "":
		return "", nil
	case ".m3u8":
		return PlaylistFormatM3U8, nil
	case ".m3u":
		return PlaylistFormatM3U, nil
	case ".pls":
		return PlaylistFormatPLS, nil
	case ".xspf":
		return PlaylistFormatXSPF, nil
	default:
		return "", ErrUnsupportedPlaylistFormat
	}
}

func sniffPlaylistFormat(br *bufio.Reader) (PlaylistExportFormat, error) {
	peeked, err := br.Peek(512)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, bufio.ErrBufferFull) {
		return "", fmt.Errorf("peek playlist: %w", err)
	}
	s := strings.TrimPrefix(string(peeked), "\xef\xbb\xbf")
	trimmed := strings.TrimSpace(s)
	lower := strings.ToLower(trimmed)
	switch {
	case trimmed == "":
		return PlaylistFormatM3U8, nil
	case strings.HasPrefix(lower, "<?xml") || strings.HasPrefix(lower, "<playlist"):
		return PlaylistFormatXSPF, nil
	case strings.HasPrefix(lower, "[playlist]"):
		return PlaylistFormatPLS, nil
	default:
		return PlaylistFormatM3U8, nil
	}
}

func parseImportedM3U(br io.Reader, limited *io.LimitedReader, format PlaylistExportFormat) (ParsedPlaylistFile, error) {
	scanner := bufio.NewScanner(br)
	scanner.Buffer(make([]byte, 0, 4096), maxM3U8LineBytes)

	out := ParsedPlaylistFile{
		Format:  format,
		Entries: make([]ImportedTrackEntry, 0),
	}
	pendingTitle := ""
	pendingArtist := ""
	pendingRawExtInf := ""
	pendingDurMs := int64(0)
	pendingSerial := ""
	pendingAlbum := ""
	firstLine := true

	for scanner.Scan() {
		rawBytes := scanner.Bytes()
		if firstLine {
			rawBytes = trimUTF8BOM(rawBytes)
			firstLine = false
		}
		line := decodePlaylistLine(rawBytes)
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "#") {
			switch {
			case strings.HasPrefix(line, extInfPrefix):
				rest := strings.TrimPrefix(line, extInfPrefix)
				durSec, rawTitle := parseExtInf(rest)
				if durSec > 0 {
					pendingDurMs = int64(durSec) * 1000
				} else {
					pendingDurMs = 0
				}
				pendingRawExtInf = rawTitle
				pendingArtist, pendingTitle = splitArtistTitle(rawTitle)
			case strings.HasPrefix(line, extQuarkSerialPrefix):
				pendingSerial = strings.TrimSpace(strings.TrimPrefix(line, extQuarkSerialPrefix))
			case strings.HasPrefix(line, "#PLAYLIST:"):
				if out.Title == "" {
					out.Title = strings.TrimSpace(strings.TrimPrefix(line, "#PLAYLIST:"))
				}
			case strings.HasPrefix(line, "#EXTALB:"):
				pendingAlbum = strings.TrimSpace(strings.TrimPrefix(line, "#EXTALB:"))
			case strings.HasPrefix(line, "#EXTART:"):
				if pendingArtist == "" {
					pendingArtist = strings.TrimSpace(strings.TrimPrefix(line, "#EXTART:"))
				}
			}
			continue
		}

		if len(out.Entries) >= MaxPlaylistEntries {
			return ParsedPlaylistFile{}, ErrTooManyPlaylistEntries
		}

		out.Entries = append(out.Entries, ImportedTrackEntry{
			RawPath:    line,
			Serial:     pendingSerial,
			Title:      pendingTitle,
			Artist:     pendingArtist,
			Album:      pendingAlbum,
			DurationMs: pendingDurMs,
			RawExtInf:  pendingRawExtInf,
		})
		pendingTitle = ""
		pendingArtist = ""
		pendingRawExtInf = ""
		pendingDurMs = 0
		pendingSerial = ""
		pendingAlbum = ""
	}
	if err := scanner.Err(); err != nil {
		if isPayloadTooLarge(err, limited) {
			return ParsedPlaylistFile{}, ErrPlaylistTooLarge
		}
		return ParsedPlaylistFile{}, fmt.Errorf("%w: %w", ErrMalformedPlaylist, err)
	}
	if limited.N == 0 {
		return ParsedPlaylistFile{}, ErrPlaylistTooLarge
	}
	return out, nil
}

type plsSlot struct {
	file   string
	title  string
	length int
}

func parseImportedPLS(br io.Reader, limited *io.LimitedReader) (ParsedPlaylistFile, error) {
	scanner := bufio.NewScanner(br)
	scanner.Buffer(make([]byte, 0, 4096), maxM3U8LineBytes)

	slots := make(map[int]*plsSlot)
	sawHeader := false
	firstLine := true

	for scanner.Scan() {
		rawBytes := scanner.Bytes()
		if firstLine {
			rawBytes = trimUTF8BOM(rawBytes)
			firstLine = false
		}
		line := strings.TrimSpace(decodePlaylistLine(rawBytes))
		if line == "" || strings.HasPrefix(line, ";") || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section := strings.ToLower(strings.TrimSpace(line[1 : len(line)-1]))
			if section == "playlist" {
				sawHeader = true
			}
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		key = strings.TrimSpace(key)
		val = strings.TrimSpace(val)
		lowerKey := strings.ToLower(key)

		if lowerKey == "numberofentries" {
			if n, err := strconv.Atoi(val); err == nil && n > MaxPlaylistEntries {
				return ParsedPlaylistFile{}, ErrTooManyPlaylistEntries
			}
			continue
		}
		if lowerKey == "version" {
			continue
		}

		var prefix string
		switch {
		case strings.HasPrefix(lowerKey, "file"):
			prefix = "file"
		case strings.HasPrefix(lowerKey, "title"):
			prefix = "title"
		case strings.HasPrefix(lowerKey, "length"):
			prefix = "length"
		default:
			continue
		}
		idxStr := lowerKey[len(prefix):]
		idx, err := strconv.Atoi(idxStr)
		if err != nil || idx <= 0 {
			continue
		}
		slot, exists := slots[idx]
		if !exists {
			if len(slots) >= MaxPlaylistEntries {
				return ParsedPlaylistFile{}, ErrTooManyPlaylistEntries
			}
			slot = &plsSlot{length: -1}
			slots[idx] = slot
		}
		switch prefix {
		case "file":
			slot.file = val
		case "title":
			slot.title = val
		case "length":
			if n, err := strconv.Atoi(val); err == nil && n >= 0 {
				slot.length = n
			}
		}
	}
	if err := scanner.Err(); err != nil {
		if isPayloadTooLarge(err, limited) {
			return ParsedPlaylistFile{}, ErrPlaylistTooLarge
		}
		return ParsedPlaylistFile{}, fmt.Errorf("%w: %w", ErrMalformedPlaylist, err)
	}
	if limited.N == 0 {
		return ParsedPlaylistFile{}, ErrPlaylistTooLarge
	}
	if !sawHeader && len(slots) == 0 {
		return ParsedPlaylistFile{}, ErrMalformedPlaylist
	}

	keys := make([]int, 0, len(slots))
	for k := range slots {
		keys = append(keys, k)
	}
	slices.Sort(keys)

	entries := make([]ImportedTrackEntry, 0, len(keys))
	for _, k := range keys {
		s := slots[k]
		if s.file == "" {
			continue
		}
		artist, title := splitArtistTitle(s.title)
		var durMs int64
		if s.length > 0 {
			durMs = int64(s.length) * 1000
		}
		entries = append(entries, ImportedTrackEntry{
			RawPath:    s.file,
			Title:      title,
			Artist:     artist,
			DurationMs: durMs,
			RawExtInf:  s.title,
		})
	}
	return ParsedPlaylistFile{
		Format:  PlaylistFormatPLS,
		Entries: entries,
	}, nil
}

func parseImportedXSPF(br io.Reader, limited *io.LimitedReader) (ParsedPlaylistFile, error) {
	dec := xml.NewDecoder(br)
	// Disable custom XML entities to prevent entity expansion / XXE attacks.
	dec.Entity = map[string]string{}

	out := ParsedPlaylistFile{
		Format:  PlaylistFormatXSPF,
		Entries: make([]ImportedTrackEntry, 0),
	}
	var stack []string
	var cur *ImportedTrackEntry
	sawPlaylist := false

	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if isPayloadTooLarge(err, limited) {
				return ParsedPlaylistFile{}, ErrPlaylistTooLarge
			}
			return ParsedPlaylistFile{}, fmt.Errorf("%w: %w", ErrMalformedPlaylist, err)
		}
		switch t := tok.(type) {
		case xml.Directive:
			upper := strings.ToUpper(string(t))
			if strings.Contains(upper, "DOCTYPE") || strings.Contains(upper, "ENTITY") {
				return ParsedPlaylistFile{}, fmt.Errorf("%w: DTD directives are not allowed", ErrMalformedPlaylist)
			}
		case xml.StartElement:
			name := strings.ToLower(t.Name.Local)
			stack = append(stack, name)
			if len(stack) == 1 && name == "playlist" {
				sawPlaylist = true
			}
			if len(stack) == 3 && stack[0] == "playlist" && stack[1] == "tracklist" && name == "track" {
				if len(out.Entries) >= MaxPlaylistEntries {
					return ParsedPlaylistFile{}, ErrTooManyPlaylistEntries
				}
				cur = &ImportedTrackEntry{}
			}
		case xml.CharData:
			text := strings.TrimSpace(string(t))
			if text == "" {
				continue
			}
			if len(stack) == 2 && stack[0] == "playlist" && stack[1] == "title" && out.Title == "" {
				out.Title = text
			}
			if cur != nil && len(stack) == 4 && stack[0] == "playlist" && stack[1] == "tracklist" && stack[2] == "track" {
				switch stack[3] {
				case "location":
					if cur.RawPath == "" {
						cur.RawPath = text
					}
				case "title":
					if cur.Title == "" {
						cur.Title = text
					}
				case "creator":
					if cur.Artist == "" {
						cur.Artist = text
					}
				case "album":
					if cur.Album == "" {
						cur.Album = text
					}
				case "duration":
					if cur.DurationMs == 0 {
						if ms, parseErr := strconv.ParseInt(text, 10, 64); parseErr == nil && ms > 0 {
							cur.DurationMs = ms
						}
					}
				}
			}
		case xml.EndElement:
			if cur != nil && len(stack) == 3 && stack[2] == "track" {
				if cur.RawPath != "" || cur.Title != "" {
					cur.RawExtInf = extInfTitle(cur.Artist, cur.Title)
					out.Entries = append(out.Entries, *cur)
				}
				cur = nil
			}
			if len(stack) > 0 {
				stack = stack[:len(stack)-1]
			}
		}
	}
	if limited.N == 0 {
		return ParsedPlaylistFile{}, ErrPlaylistTooLarge
	}
	if !sawPlaylist {
		return ParsedPlaylistFile{}, ErrMalformedPlaylist
	}
	return out, nil
}

func isPayloadTooLarge(err error, limited *io.LimitedReader) bool {
	if limited != nil && limited.N == 0 {
		return true
	}
	_, ok := errors.AsType[*http.MaxBytesError](err)
	return ok
}

func trimUTF8BOM(b []byte) []byte {
	if len(b) >= 3 && b[0] == 0xef && b[1] == 0xbb && b[2] == 0xbf {
		return b[3:]
	}
	return b
}

// decodePlaylistLine decodes b as UTF-8 when valid, falling back to
// Windows-1252 (CP1252) so legacy exports from Windows players keep accented
// characters intact.
func decodePlaylistLine(b []byte) string {
	if utf8.Valid(b) {
		return string(b)
	}
	var sb strings.Builder
	sb.Grow(len(b) * 2)
	for _, ch := range b {
		if ch < 0x80 {
			sb.WriteByte(ch)
			continue
		}
		if ch >= 0x80 && ch <= 0x9f {
			sb.WriteRune(cp1252Table[ch-0x80])
			continue
		}
		sb.WriteRune(rune(ch))
	}
	return sb.String()
}

var cp1252Table = [32]rune{
	0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
	0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
	0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
	0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
}

func splitArtistTitle(raw string) (artist, title string) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", ""
	}
	if a, t, ok := strings.Cut(trimmed, " - "); ok {
		a = strings.TrimSpace(a)
		t = strings.TrimSpace(t)
		if a != "" && t != "" {
			return a, t
		}
	}
	return "", trimmed
}

// ImportPlaylistParams imports a playlist file for Username, matches its
// tracks against the caller's readable library, and saves the resulting .m3u8
// playlist in users/<username>/Playlists.
type ImportPlaylistParams struct {
	Ctx         context.Context
	DB          *sql.DB
	Registry    vfs.Registry
	Bus         *eventbus.Bus
	Access      accessutil.Access
	Username    string
	Name        string
	Filename    string
	Format      string
	SourceDir   string
	KeepMissing bool
	Reader      io.Reader
}

// ImportPlaylist parses an uploaded M3U/M3U8/PLS/XSPF playlist file, matches
// tracks against the caller's readable library following the path-then-tag
// rules, writes users/<username>/Playlists/<name>.m3u8, and returns a plain
// match summary with all unmatched songs.
func ImportPlaylist(params ImportPlaylistParams) (ImportPlaylistResult, error) {
	if !validUsernameSegment(params.Username) {
		return ImportPlaylistResult{}, ErrInvalidPlaylistName
	}
	if params.Reader == nil {
		return ImportPlaylistResult{}, ErrMalformedPlaylist
	}

	parsed, err := ParsePlaylistFile(params.Reader, params.Filename, params.Format)
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	if len(parsed.Entries) == 0 {
		return ImportPlaylistResult{}, ErrEmptyPlaylistImport
	}

	cleanName, err := resolveImportedPlaylistName(params.Name, parsed.Title, params.Filename)
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	filePath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return ImportPlaylistResult{}, err
	}

	files, err := authutilInternalFiles(params.Registry)
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	playlistDir := PlaylistsDir(params.Username)
	conflict, err := hasPlaylistConflict(params.Ctx, files, playlistDir, cleanName, "")
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	if conflict {
		return ImportPlaylistResult{}, ErrPlaylistExists
	}

	matcher, err := newPlaylistMatcher(params.Ctx, params.DB, params.Registry, params.Access)
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	baseDir := playlistDir
	if canonicalSource := accessutil.Canonical(params.SourceDir); canonicalSource != "" {
		baseDir = canonicalSource
	}

	m3uEntries := make([]M3U8Entry, 0, len(parsed.Entries))
	unmatched := make([]ImportUnmatchedTrack, 0)
	res := ImportPlaylistResult{
		TotalCount: len(parsed.Entries),
	}

	for i, entry := range parsed.Entries {
		matched, kind, reason := matcher.match(params.Ctx, baseDir, entry)
		switch kind {
		case MatchKindExactPath:
			res.MatchedCount++
			res.MatchedExact++
			m3uEntries = append(m3uEntries, matched)
		case MatchKindRelocatedPath:
			res.MatchedCount++
			res.MatchedRelocated++
			m3uEntries = append(m3uEntries, matched)
		case MatchKindByTags:
			res.MatchedCount++
			res.MatchedByTags++
			m3uEntries = append(m3uEntries, matched)
		case MatchKindSkippedRemote:
			res.UnmatchedCount++
			res.SkippedRemote++
			unmatched = append(unmatched, buildUnmatchedRecord(i, entry, reason, true))
		default:
			res.UnmatchedCount++
			unmatched = append(unmatched, buildUnmatchedRecord(i, entry, reason, false))
			if params.KeepMissing {
				m3uEntries = append(m3uEntries, missingM3U8Entry(entry))
			}
		}
	}

	if err := files.MkdirAll(params.Ctx, playlistDir); err != nil {
		return ImportPlaylistResult{}, fmt.Errorf("create playlists folder: %w", err)
	}
	if err := writePlaylistFile(params.Ctx, files, playlistDir, filePath, m3uEntries, "*"); err != nil {
		if errors.Is(err, vfs.ErrConflict) {
			return ImportPlaylistResult{}, ErrPlaylistExists
		}
		return ImportPlaylistResult{}, err
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: filePath})

	playlist, err := GetPlaylist(GetPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		Username: params.Username,
		Name:     cleanName,
	})
	if err != nil {
		return ImportPlaylistResult{}, err
	}
	res.Playlist = playlist
	res.Unmatched = unmatched
	return res, nil
}

func authutilInternalFiles(registry vfs.Registry) (vfs.VFS, error) {
	return vfs.FilesFS(registry, "")
}

func resolveImportedPlaylistName(requested, parsedTitle, filename string) (string, error) {
	if strings.TrimSpace(requested) != "" {
		return ValidatePlaylistName(requested)
	}
	candidates := []string{parsedTitle}
	if base := strings.TrimSpace(path.Base(strings.ReplaceAll(filename, "\\", "/"))); base != "" && base != "." && base != "/" {
		stem := strings.TrimSuffix(base, path.Ext(base))
		candidates = append(candidates, stem)
	}
	for _, c := range candidates {
		sanitized := sanitizeDefaultPlaylistName(c)
		if valid, err := ValidatePlaylistName(sanitized); err == nil {
			return valid, nil
		}
	}
	return "Imported Playlist", nil
}

func sanitizeDefaultPlaylistName(raw string) string {
	s := strings.TrimSpace(raw)
	s = strings.TrimLeft(s, ".")
	var sb strings.Builder
	for _, r := range s {
		if r == '/' || r == '\\' || r < 0x20 || r == 0x7f {
			sb.WriteByte(' ')
		} else {
			sb.WriteRune(r)
		}
	}
	out := strings.TrimSpace(sb.String())
	for utf8.RuneCountInString(out) > MaxPlaylistNameRunes || len(out)+len(PlaylistExtension) > maxPlaylistFilenameBytes {
		_, size := utf8.DecodeLastRuneInString(out)
		if size <= 0 {
			break
		}
		out = strings.TrimSpace(out[:len(out)-size])
	}
	return out
}

func buildUnmatchedRecord(index int, entry ImportedTrackEntry, reason string, remote bool) ImportUnmatchedTrack {
	title := strings.TrimSpace(entry.Title)
	artist := strings.TrimSpace(entry.Artist)
	if title == "" {
		title = fallbackTitle(M3U8Entry{RawPath: entry.RawPath, Title: entry.RawExtInf})
	}
	if title == "" {
		title = strings.TrimSpace(entry.RawPath)
	}
	return ImportUnmatchedTrack{
		Index:   index,
		Title:   title,
		Artist:  artist,
		Album:   strings.TrimSpace(entry.Album),
		RawPath: entry.RawPath,
		Reason:  reason,
		Remote:  remote,
	}
}

func missingM3U8Entry(entry ImportedTrackEntry) M3U8Entry {
	durSec := -1
	if entry.DurationMs > 0 {
		durSec = int(math.Round(float64(entry.DurationMs) / 1000.0))
	}
	title := strings.TrimSpace(entry.RawExtInf)
	if title == "" {
		title = extInfTitle(entry.Artist, entry.Title)
	}
	if title == "" {
		title = fallbackTitle(M3U8Entry{RawPath: entry.RawPath})
	}
	return M3U8Entry{
		RawPath:     sanitizeM3U8Line(entry.RawPath),
		Serial:      sanitizeM3U8Line(entry.Serial),
		Title:       title,
		DurationSec: durSec,
	}
}

// ---------------------------------------------------------------------------
// Path normalization & 3-tier matching engine (exact -> suffix -> tags)
// ---------------------------------------------------------------------------

type indexedTrack struct {
	track          Track
	normPath       string
	segments       []string
	lowerSegments  []string
	stemSegments   []string
	normTitle      string
	normArtist     string
	normAlbumArt   string
	normAlbum      string
	titleTokens    []string
	artistTokens   []string
	albumArtTokens []string
}

type playlistMatcher struct {
	registry   vfs.Registry
	access     accessutil.Access
	fsCache    map[string]vfs.VFS
	byKey      map[trackKey]*indexedTrack
	byNormPath map[string][]*indexedTrack
	// Suffix maps for 1..4 trailing segments (exact filename and extension-less stem).
	bySuffix     [4]map[string][]*indexedTrack
	byStemSuffix [4]map[string][]*indexedTrack
	allTracks    []*indexedTrack
	byNormTitle  map[string][]*indexedTrack
}

func newPlaylistMatcher(ctx context.Context, sqlDB *sql.DB, registry vfs.Registry, access accessutil.Access) (*playlistMatcher, error) {
	m := &playlistMatcher{
		registry:    registry,
		access:      access,
		fsCache:     make(map[string]vfs.VFS),
		byKey:       make(map[trackKey]*indexedTrack),
		byNormPath:  make(map[string][]*indexedTrack),
		byNormTitle: make(map[string][]*indexedTrack),
	}
	for i := range m.bySuffix {
		m.bySuffix[i] = make(map[string][]*indexedTrack)
		m.byStemSuffix[i] = make(map[string][]*indexedTrack)
	}
	if sqlDB == nil {
		return m, nil
	}
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		tr := trackFromRow(row)
		m.addTrack(tr)
	})
	if err != nil {
		return nil, fmt.Errorf("load readable tracks for playlist import: %w", err)
	}
	return m, nil
}

func (m *playlistMatcher) addTrack(tr Track) {
	nfcPath := norm.NFC.String(accessutil.Canonical(tr.RelPath))
	if nfcPath == "" {
		return
	}
	segments := splitCleanSegments(nfcPath)
	lowerSegments := make([]string, len(segments))
	for i, s := range segments {
		lowerSegments[i] = strings.ToLower(s)
	}
	stemSegments := slices.Clone(lowerSegments)
	if len(stemSegments) > 0 {
		last := stemSegments[len(stemSegments)-1]
		if ext := path.Ext(last); ext != "" && len(ext) < len(last) {
			stemSegments[len(stemSegments)-1] = strings.TrimSuffix(last, ext)
		}
	}

	nt := normalizeTagText(tr.Title, false)
	na := normalizeTagText(tr.Artist, true)
	naa := normalizeTagText(tr.AlbumArtist, true)
	normAlbum := normalizeTagText(tr.Album, false)

	it := &indexedTrack{
		track:          tr,
		normPath:       strings.ToLower(nfcPath),
		segments:       segments,
		lowerSegments:  lowerSegments,
		stemSegments:   stemSegments,
		normTitle:      nt,
		normArtist:     na,
		normAlbumArt:   naa,
		normAlbum:      normAlbum,
		titleTokens:    strings.Fields(nt),
		artistTokens:   strings.Fields(na),
		albumArtTokens: strings.Fields(naa),
	}
	m.byKey[trackKey{serial: tr.Serial, relPath: tr.RelPath}] = it
	m.byNormPath[it.normPath] = append(m.byNormPath[it.normPath], it)
	for k := 1; k <= 4; k++ {
		if len(lowerSegments) >= k {
			suf := strings.Join(lowerSegments[len(lowerSegments)-k:], "/")
			m.bySuffix[k-1][suf] = append(m.bySuffix[k-1][suf], it)
			stemSuf := strings.Join(stemSegments[len(stemSegments)-k:], "/")
			m.byStemSuffix[k-1][stemSuf] = append(m.byStemSuffix[k-1][stemSuf], it)
		}
	}
	m.allTracks = append(m.allTracks, it)
	if nt != "" {
		m.byNormTitle[nt] = append(m.byNormTitle[nt], it)
	}
}

func (m *playlistMatcher) match(ctx context.Context, baseDir string, entry ImportedTrackEntry) (M3U8Entry, PlaylistImportMatchKind, string) {
	raw := strings.TrimSpace(strings.TrimPrefix(entry.RawPath, "\xef\xbb\xbf"))

	// Step 0: Reject remote URLs (http://, https://, rtsp://, etc.).
	if raw != "" && isRemoteURL(raw) {
		return M3U8Entry{}, MatchKindSkippedRemote, "Remote stream URLs are not supported"
	}

	// Tier 1: Exact relative or canonical path match.
	if exact, ok := m.matchExactPath(ctx, baseDir, raw, entry.Serial); ok {
		return exact, MatchKindExactPath, ""
	}

	// Tier 2: Relocated path suffix / filename (+ duration) match.
	normalizedPath := normalizeImportedPath(raw)
	if normalizedPath != "" {
		if reloc, ok := m.matchRelocatedPath(normalizedPath, entry); ok {
			return entryFromIndexedTrack(reloc), MatchKindRelocatedPath, ""
		}
	}

	// Tier 3: Normalized tag + duration match.
	if tagged, ok := m.matchByTags(entry, normalizedPath); ok {
		return entryFromIndexedTrack(tagged), MatchKindByTags, ""
	}

	return M3U8Entry{}, MatchKindUnmatched, "Not on this Quark"
}

func (m *playlistMatcher) matchExactPath(ctx context.Context, baseDir, raw, serial string) (M3U8Entry, bool) {
	if raw == "" {
		return M3U8Entry{}, false
	}

	// Build candidate relative/canonical paths to try against the library and VFS.
	var candidates []string
	addCandidate := func(p string) {
		p = accessutil.Canonical(p)
		if p == "" {
			return
		}
		if !slices.Contains(candidates, p) {
			candidates = append(candidates, p)
		}
		nfc := norm.NFC.String(p)
		if nfc != p && !slices.Contains(candidates, nfc) {
			candidates = append(candidates, nfc)
		}
	}

	variants := []string{raw}
	if decoded := lenientPercentDecode(raw); decoded != raw {
		variants = append(variants, decoded)
	}

	for _, v := range variants {
		if serial != "" {
			normSlash := strings.ReplaceAll(v, "\\", "/")
			if !isExternalOrAbsolutePath(normSlash) {
				cleaned := path.Clean(normSlash)
				if cleaned != "." && cleaned != "" && cleaned != ".." && !strings.HasPrefix(cleaned, "../") {
					addCandidate(cleaned)
				}
			}
			continue
		}
		if resolved, ok := ResolvePlaylistPath(baseDir, v); ok {
			addCandidate(resolved)
		}
		// Also try treating a non-escaping slash-normalized path as already root-relative
		// (for example "users/alice/Music/a.flac" or "shared/Jazz/a.flac").
		if normP := normalizeImportedPath(v); normP != "" {
			addCandidate(normP)
		}
	}

	// Check indexed readable tracks first (exact key, then case-folded NFC path).
	for _, candidate := range candidates {
		if it, ok := m.byKey[trackKey{serial: serial, relPath: candidate}]; ok {
			return entryFromIndexedTrack(it), true
		}
		if list := m.byNormPath[strings.ToLower(norm.NFC.String(candidate))]; len(list) == 1 && list[0].track.Serial == serial {
			return entryFromIndexedTrack(list[0]), true
		}
	}

	// Fallback: check VFS directly for readable audio files not yet in music_tracks.
	for _, candidate := range candidates {
		if !m.access.Check(serial, candidate, accessutil.Read).Allowed {
			continue
		}
		if !m.statReadableFile(ctx, serial, candidate) {
			continue
		}
		e := M3U8Entry{
			Serial:      serial,
			RelPath:     candidate,
			DurationSec: -1,
		}
		e.Title = fallbackTitle(e)
		return e, true
	}

	return M3U8Entry{}, false
}

func (m *playlistMatcher) statReadableFile(ctx context.Context, serial, relPath string) bool {
	if m.registry == nil {
		return false
	}
	fsys, cached := m.fsCache[serial]
	if !cached {
		var err error
		fsys, err = vfs.FilesFS(m.registry, serial)
		if err != nil {
			fsys = nil
		}
		m.fsCache[serial] = fsys
	}
	if fsys == nil {
		return false
	}
	info, err := fsys.Stat(ctx, relPath)
	return err == nil && !info.IsDir
}

func (m *playlistMatcher) matchRelocatedPath(normalizedPath string, entry ImportedTrackEntry) (*indexedTrack, bool) {
	segments := splitCleanSegments(norm.NFC.String(normalizedPath))
	if len(segments) == 0 {
		return nil, false
	}
	lowerSegments := make([]string, len(segments))
	for i, s := range segments {
		lowerSegments[i] = strings.ToLower(s)
	}
	stemSegments := slices.Clone(lowerSegments)
	last := stemSegments[len(stemSegments)-1]
	baseStem := last
	if ext := path.Ext(last); ext != "" && len(ext) < len(last) {
		baseStem = strings.TrimSuffix(last, ext)
		stemSegments[len(stemSegments)-1] = baseStem
	}

	// 1. Multi-segment suffix walk: 4 -> 3 -> 2 segments (exact filename, then extension-less stem).
	maxK := min(4, len(lowerSegments))
	for k := maxK; k >= 2; k-- {
		suf := strings.Join(lowerSegments[len(lowerSegments)-k:], "/")
		if matches := m.bySuffix[k-1][suf]; len(matches) > 0 {
			if winner, ok := pickRelocatedWinner(matches, entry, false); ok {
				return winner, true
			}
		}
		stemSuf := strings.Join(stemSegments[len(stemSegments)-k:], "/")
		if matches := m.byStemSuffix[k-1][stemSuf]; len(matches) > 0 {
			if winner, ok := pickRelocatedWinner(matches, entry, true); ok {
				return winner, true
			}
		}
	}

	// 2. 1-segment basename match with generic-filename guard.
	if isGenericTrackFilename(baseStem) {
		return nil, false
	}
	if matches := m.bySuffix[0][lowerSegments[len(lowerSegments)-1]]; len(matches) > 0 {
		if winner, ok := pickBasenameWinner(matches, entry, false); ok {
			return winner, true
		}
	}
	if matches := m.byStemSuffix[0][baseStem]; len(matches) > 0 {
		if winner, ok := pickBasenameWinner(matches, entry, true); ok {
			return winner, true
		}
	}
	return nil, false
}

func pickRelocatedWinner(candidates []*indexedTrack, entry ImportedTrackEntry, formatUpgrade bool) (*indexedTrack, bool) {
	if len(candidates) == 1 {
		c := candidates[0]
		if formatUpgrade && entry.DurationMs > 0 && c.track.DurationMs > 0 {
			if absInt64(entry.DurationMs-c.track.DurationMs) > 5000 {
				return nil, false
			}
		}
		return c, true
	}
	if entry.DurationMs > 0 {
		var closeMatches []*indexedTrack
		for _, c := range candidates {
			if c.track.DurationMs > 0 && absInt64(entry.DurationMs-c.track.DurationMs) <= 5000 {
				closeMatches = append(closeMatches, c)
			}
		}
		if len(closeMatches) == 1 {
			return closeMatches[0], true
		}
	}
	return nil, false
}

func pickBasenameWinner(candidates []*indexedTrack, entry ImportedTrackEntry, formatUpgrade bool) (*indexedTrack, bool) {
	if len(candidates) == 1 {
		c := candidates[0]
		if entry.DurationMs > 0 && c.track.DurationMs > 0 {
			tolerance := int64(15000)
			if formatUpgrade {
				tolerance = 5000
			}
			if absInt64(entry.DurationMs-c.track.DurationMs) > tolerance {
				return nil, false
			}
		} else if formatUpgrade {
			// Without duration, require tag agreement on a 1-segment format upgrade.
			if !tagsConfirmMatch(entry, c) {
				return nil, false
			}
		}
		return c, true
	}

	// Multiple tracks share the filename: break ties with duration (+/-5s) or tags.
	if entry.DurationMs > 0 {
		var durMatches []*indexedTrack
		for _, c := range candidates {
			if c.track.DurationMs > 0 && absInt64(entry.DurationMs-c.track.DurationMs) <= 5000 {
				durMatches = append(durMatches, c)
			}
		}
		if len(durMatches) == 1 {
			return durMatches[0], true
		}
		if len(durMatches) > 1 {
			candidates = durMatches
		}
	}
	if entry.Artist != "" || entry.Title != "" || entry.Album != "" {
		var tagMatches []*indexedTrack
		for _, c := range candidates {
			if tagsConfirmMatch(entry, c) {
				tagMatches = append(tagMatches, c)
			}
		}
		if len(tagMatches) == 1 {
			return tagMatches[0], true
		}
	}
	return nil, false
}

func tagsConfirmMatch(entry ImportedTrackEntry, candidate *indexedTrack) bool {
	nt := normalizeTagText(entry.Title, false)
	na := normalizeTagText(entry.Artist, true)
	if nt != "" && candidate.normTitle != "" && nt != candidate.normTitle {
		return false
	}
	if na != "" && candidate.normArtist != "" && na != candidate.normArtist && na != candidate.normAlbumArt {
		return false
	}
	return nt != "" || na != ""
}

func (m *playlistMatcher) matchByTags(entry ImportedTrackEntry, normalizedPath string) (*indexedTrack, bool) {
	rawTitle := strings.TrimSpace(entry.Title)
	rawArtist := strings.TrimSpace(entry.Artist)
	rawAlbum := strings.TrimSpace(entry.Album)

	// If no explicit title tag, try inferring from a non-generic filename stem.
	if rawTitle == "" && normalizedPath != "" {
		base := path.Base(normalizedPath)
		stem := strings.TrimSuffix(base, path.Ext(base))
		if !isGenericTrackFilename(strings.ToLower(stem)) {
			if a, t := splitArtistTitle(stripLeadingTrackNumber(stem)); t != "" {
				rawTitle = t
				if rawArtist == "" {
					rawArtist = a
				}
			}
		}
	}

	normTitle := normalizeTagText(rawTitle, false)
	normArtist := normalizeTagText(rawArtist, true)
	normAlbum := normalizeTagText(rawAlbum, false)
	if normTitle == "" {
		return nil, false
	}

	// Title-only entries (no artist): require exact normalized title + close duration (+/-3s) + unique match.
	if normArtist == "" {
		candidates := m.byNormTitle[normTitle]
		if len(candidates) == 0 || entry.DurationMs <= 0 {
			return nil, false
		}
		var matches []*indexedTrack
		for _, c := range candidates {
			if c.track.DurationMs > 0 && absInt64(entry.DurationMs-c.track.DurationMs) <= 3000 {
				matches = append(matches, c)
			}
		}
		if len(matches) == 1 {
			return matches[0], true
		}
		return nil, false
	}

	titleTokens := strings.Fields(normTitle)
	artistTokens := strings.Fields(normArtist)

	var best *indexedTrack
	bestScore := -1000
	secondScore := -1000

	for _, candidate := range m.allTracks {
		score := scoreTagCandidate(normTitle, titleTokens, normArtist, artistTokens, normAlbum, entry.DurationMs, candidate)
		if score > bestScore {
			secondScore = bestScore
			bestScore = score
			best = candidate
		} else if score > secondScore {
			secondScore = score
		}
	}

	if best != nil && bestScore >= 85 && (bestScore-secondScore) >= 10 {
		return best, true
	}
	return nil, false
}

func scoreTagCandidate(
	normTitle string,
	titleTokens []string,
	normArtist string,
	artistTokens []string,
	normAlbum string,
	durationMs int64,
	candidate *indexedTrack,
) int {
	titleScore := textSimilarityPoints(normTitle, titleTokens, candidate.normTitle, candidate.titleTokens, 45)
	if titleScore < 20 {
		return 0
	}
	artistScore := max(
		textSimilarityPoints(normArtist, artistTokens, candidate.normArtist, candidate.artistTokens, 35),
		textSimilarityPoints(normArtist, artistTokens, candidate.normAlbumArt, candidate.albumArtTokens, 35),
	)
	if artistScore < 15 {
		return 0
	}

	score := titleScore + artistScore

	// Duration scoring & false-positive guardrail.
	if durationMs > 0 && candidate.track.DurationMs > 0 {
		diff := absInt64(durationMs - candidate.track.DurationMs)
		switch {
		case diff <= 2000:
			score += 15
		case diff <= 5000:
			score += 10
		case diff <= 10000:
			score += 4
		case diff > 30000:
			score -= 25
		}
	} else {
		// When duration is absent on one side, give partial credit only if both title and artist are exact.
		if titleScore == 45 && artistScore == 35 {
			score += 8
		}
	}

	if normAlbum != "" && candidate.normAlbum != "" {
		if normAlbum == candidate.normAlbum {
			score += 5
		} else if strings.Contains(candidate.normAlbum, normAlbum) || strings.Contains(normAlbum, candidate.normAlbum) {
			score += 3
		}
	}
	return score
}

func textSimilarityPoints(a string, aTokens []string, b string, bTokens []string, maxPts int) int {
	if a == "" || b == "" {
		return 0
	}
	if a == b {
		return maxPts
	}
	if len(aTokens) == 0 || len(bTokens) == 0 {
		return 0
	}
	shared := 0
	for _, t := range aTokens {
		if slices.Contains(bTokens, t) {
			shared++
		}
	}
	if shared == 0 {
		return 0
	}
	// Dice-like overlap coefficient scaled to maxPts.
	ratio := float64(2*shared) / float64(len(aTokens)+len(bTokens))
	return int(math.Round(ratio * float64(maxPts)))
}

func entryFromIndexedTrack(it *indexedTrack) M3U8Entry {
	durSec := -1
	if it.track.DurationMs > 0 {
		durSec = int(math.Round(float64(it.track.DurationMs) / 1000.0))
	}
	return M3U8Entry{
		Serial:      it.track.Serial,
		RelPath:     it.track.RelPath,
		Title:       extInfTitle(it.track.Artist, it.track.Title),
		DurationSec: durSec,
	}
}

// ---------------------------------------------------------------------------
// Path & tag normalization helpers
// ---------------------------------------------------------------------------

func hasURIScheme(p string) bool {
	idx := strings.Index(p, "://")
	if idx <= 0 {
		return false
	}
	for _, r := range p[:idx] {
		if !isSchemeChar(r) {
			return false
		}
	}
	return true
}

func isRemoteURL(p string) bool {
	idx := strings.Index(p, "://")
	if idx <= 0 {
		return false
	}
	scheme := strings.ToLower(p[:idx])
	for _, r := range scheme {
		if !isSchemeChar(r) {
			return false
		}
	}
	return scheme != "file"
}

// normalizeImportedPath strips file:// URIs, decodes %XX sequences leniently,
// converts Windows backslashes, removes Windows drive letters and UNC host/share
// prefixes, cleans dots, and normalizes Unicode to NFC.
func normalizeImportedPath(raw string) string {
	p := strings.TrimSpace(strings.TrimPrefix(raw, "\xef\xbb\xbf"))
	if p == "" || isRemoteURL(p) {
		return ""
	}
	lower := strings.ToLower(p)
	if strings.HasPrefix(lower, "file://") {
		p = p[len("file://"):]
		if strings.HasPrefix(strings.ToLower(p), "localhost/") {
			p = p[len("localhost"):]
		}
		p = lenientPercentDecode(p)
		// file:///C:/Users/... -> C:/Users/...
		if len(p) >= 3 && p[0] == '/' && isASCIILetter(p[1]) && p[2] == ':' {
			p = p[1:]
		}
	} else {
		p = lenientPercentDecode(p)
	}

	p = strings.ReplaceAll(p, "\\", "/")

	// Strip UNC prefix: //server/share/rest -> rest
	if strings.HasPrefix(p, "//") {
		trimmed := strings.TrimLeft(p, "/")
		parts := strings.SplitN(trimmed, "/", 3)
		if len(parts) == 3 {
			p = parts[2]
		} else {
			p = ""
		}
	}

	// Strip Windows drive letter: C:/rest -> rest
	if len(p) >= 2 && isASCIILetter(p[0]) && p[1] == ':' {
		p = strings.TrimLeft(p[2:], "/")
	}

	p = strings.TrimLeft(p, "/")
	if p == "" {
		return ""
	}

	// Clean path segments, dropping leading ".." so suffix matching works on
	// relative paths exported from deeper folder trees.
	cleaned := path.Clean("/" + p)
	cleaned = strings.TrimPrefix(cleaned, "/")
	if cleaned == "." || cleaned == "" {
		return ""
	}
	return norm.NFC.String(cleaned)
}

// lenientPercentDecode decodes valid %XX hex sequences while leaving literal
// '%' characters (like "100% Love.mp3") untouched.
func lenientPercentDecode(s string) string {
	if !strings.ContainsRune(s, '%') {
		return s
	}
	var buf []byte
	for i := 0; i < len(s); i++ {
		if s[i] == '%' && i+2 < len(s) {
			hi := fromHex(s[i+1])
			lo := fromHex(s[i+2])
			if hi >= 0 && lo >= 0 {
				buf = append(buf, byte(hi<<4|lo))
				i += 2
				continue
			}
		}
		buf = append(buf, s[i])
	}
	if utf8.Valid(buf) {
		return string(buf)
	}
	return decodePlaylistLine(buf)
}

func fromHex(b byte) int {
	switch {
	case b >= '0' && b <= '9':
		return int(b - '0')
	case b >= 'a' && b <= 'f':
		return int(b-'a') + 10
	case b >= 'A' && b <= 'F':
		return int(b-'A') + 10
	default:
		return -1
	}
}

func isASCIILetter(b byte) bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

func splitCleanSegments(p string) []string {
	parts := strings.Split(p, "/")
	out := make([]string, 0, len(parts))
	for _, seg := range parts {
		if seg == "" || seg == "." || seg == ".." {
			continue
		}
		out = append(out, seg)
	}
	return out
}

var (
	genericFilenameRe = regexp.MustCompile(`^(?:\d{1,3}[\s._-]*(?:track|audio|song)?[\s._-]*\d{0,3}|(?:track|audio|song)[\s._-]*\d{1,3})$`)
	leadingTrackNoRe  = regexp.MustCompile(`^\d{1,3}[\s._-]+`)
	remasterNoiseRe   = regexp.MustCompile(`(?i)(?:[\(\[](?:[^)\]]*(?:remaster(?:ed)?|deluxe|edition|album version|bonus track|feat\.?|ft\.?)[^)\]]*)[\)\]]|\s+-\s+(?:\d{4}\s+)?(?:digital\s+)?remaster(?:ed)?|\s+(?:feat\.?|ft\.?)\s+.+$)`)
)

func isGenericTrackFilename(lowerStem string) bool {
	s := strings.TrimSpace(lowerStem)
	if s == "" {
		return true
	}
	return genericFilenameRe.MatchString(s)
}

func stripLeadingTrackNumber(stem string) string {
	stripped := strings.TrimSpace(leadingTrackNoRe.ReplaceAllString(stem, ""))
	if stripped == "" {
		return stem
	}
	return stripped
}

func normalizeTagText(s string, stripLeadingThe bool) string {
	s = strings.TrimSpace(norm.NFC.String(s))
	if s == "" {
		return ""
	}
	s = remasterNoiseRe.ReplaceAllString(s, " ")
	s = strings.ReplaceAll(s, "&", " and ")

	// Fold diacritics via NFD decomposition + dropping non-spacing combining marks.
	nfd := norm.NFD.String(s)
	var sb strings.Builder
	sb.Grow(len(nfd))
	prevSpace := true
	for _, r := range nfd {
		if unicode.Is(unicode.Mn, r) {
			continue
		}
		lr := unicode.ToLower(r)
		if unicode.IsLetter(lr) || unicode.IsDigit(lr) {
			sb.WriteRune(lr)
			prevSpace = false
		} else if !prevSpace {
			sb.WriteByte(' ')
			prevSpace = true
		}
	}
	out := strings.TrimSpace(sb.String())
	if stripLeadingThe && strings.HasPrefix(out, "the ") && len(out) > 4 {
		out = strings.TrimSpace(out[4:])
	}
	return out
}

func absInt64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

// sanitizeDownloadFilename builds a safe ASCII-friendly Content-Disposition
// filename while keeping the playlist's display name recognizable.
func sanitizeDownloadFilename(name, ext string) string {
	var sb strings.Builder
	for _, r := range name {
		switch {
		case r == '"' || r == '\\' || r == '/' || r < 0x20 || r == 0x7f:
			sb.WriteByte('_')
		default:
			sb.WriteRune(r)
		}
	}
	base := strings.TrimSpace(sb.String())
	if base == "" {
		base = "playlist"
	}
	return base + ext
}
