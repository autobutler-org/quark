package music

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"math"
	"path"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

const (
	// PlaylistsDirName is the folder inside each account's home directory
	// (users/<username>/Playlists) holding that account's .m3u8 playlists.
	PlaylistsDirName = "Playlists"

	// PlaylistExtension is the file extension for UTF-8 M3U playlists.
	PlaylistExtension = ".m3u8"

	// M3U8ContentType is the MIME type written on playlist files.
	M3U8ContentType = "application/vnd.apple.mpegurl; charset=utf-8"

	// MaxPlaylistBytes caps how large a playlist file the server will read or
	// write, keeping memory bounded per AGENTS.md streaming rules.
	MaxPlaylistBytes = 4 << 20

	// MaxPlaylistEntries caps how many track entries one playlist may hold.
	MaxPlaylistEntries = 10000

	// MaxPlaylistNameRunes caps a playlist's display name length.
	MaxPlaylistNameRunes = 200

	// maxPlaylistFilenameBytes is the POSIX single-component filename limit.
	maxPlaylistFilenameBytes = 255

	// maxM3U8LineBytes bounds one scanner line in an M3U8 file.
	maxM3U8LineBytes = 64 << 10

	extM3UHeader         = "#EXTM3U"
	extInfPrefix         = "#EXTINF:"
	extQuarkSerialPrefix = "#EXT-QUARK-SERIAL:"
)

// Playlist domain error sentinels.
var (
	// ErrPlaylistNotFound reports that the caller has no playlist with that name.
	ErrPlaylistNotFound = errors.New("playlist not found")
	// ErrPlaylistExists reports that the caller already has a playlist with that name.
	ErrPlaylistExists = errors.New("a playlist with that name already exists")
	// ErrInvalidPlaylistName reports a blank, overly long, or unsafe playlist name.
	ErrInvalidPlaylistName = errors.New("invalid playlist name")
	// ErrPlaylistTooLarge reports an M3U8 file larger than MaxPlaylistBytes.
	ErrPlaylistTooLarge = errors.New("playlist file is too large")
	// ErrTooManyPlaylistEntries reports more than MaxPlaylistEntries entries.
	ErrTooManyPlaylistEntries = errors.New("playlist has too many tracks")
	// ErrInvalidPlaylistTrack reports a track reference with an empty or unsafe path.
	ErrInvalidPlaylistTrack = errors.New("invalid playlist track")
)

// M3U8Entry is one track line in an M3U8 playlist file together with the
// #EXTINF metadata and optional device serial directive preceding it.
type M3U8Entry struct {
	// RawPath is the path line as written in the M3U8 file.
	RawPath string
	// Serial is the device holding the track, empty for the internal drive.
	Serial string
	// RelPath is the canonical path within the device's files namespace, or
	// empty when RawPath cannot be resolved inside the files root (for example
	// an external URL, an absolute path, or a path climbing above the root).
	RelPath string
	// Title is the display title carried by #EXTINF, empty when absent.
	Title string
	// DurationSec is the duration in seconds carried by #EXTINF, or -1 when
	// unknown or absent.
	DurationSec int
}

// PlaylistsDir returns the canonical files-namespace path of username's
// playlists folder: users/<username>/Playlists.
func PlaylistsDir(username string) string {
	return path.Join(authutil.HomeRelPath(username), PlaylistsDirName)
}

// ValidatePlaylistName checks that name is a safe single-file playlist name
// and returns the trimmed name.
func ValidatePlaylistName(name string) (string, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" || trimmed == "." || trimmed == ".." {
		return "", ErrInvalidPlaylistName
	}
	if strings.HasPrefix(trimmed, ".") {
		return "", ErrInvalidPlaylistName
	}
	if utf8.RuneCountInString(trimmed) > MaxPlaylistNameRunes {
		return "", ErrInvalidPlaylistName
	}
	if len(trimmed)+len(PlaylistExtension) > maxPlaylistFilenameBytes {
		return "", ErrInvalidPlaylistName
	}
	for _, r := range trimmed {
		if r == '/' || r == '\\' || r < 0x20 || r == 0x7f {
			return "", ErrInvalidPlaylistName
		}
	}
	return trimmed, nil
}

// PlaylistPath returns the canonical path of username's playlist file:
// users/<username>/Playlists/<name>.m3u8.
func PlaylistPath(username, name string) (string, error) {
	if !validUsernameSegment(username) {
		return "", ErrInvalidPlaylistName
	}
	cleanName, err := ValidatePlaylistName(name)
	if err != nil {
		return "", err
	}
	return path.Join(PlaylistsDir(username), cleanName+PlaylistExtension), nil
}

// IsPlaylistPath reports whether relPath is a user's .m3u8 playlist file under
// users/<username>/Playlists/<name>.m3u8 on the internal drive.
func IsPlaylistPath(relPath string) bool {
	canonical := accessutil.Canonical(relPath)
	parts := strings.Split(canonical, "/")
	if len(parts) != 4 {
		return false
	}
	if parts[0] != authutil.UsersDirName || parts[1] == "" || parts[2] != PlaylistsDirName {
		return false
	}
	name := parts[3]
	if name == "" || strings.HasPrefix(name, ".") {
		return false
	}
	return strings.HasSuffix(strings.ToLower(name), PlaylistExtension)
}

// validUsernameSegment guards against malformed username values containing
// path separators or traversal segments.
func validUsernameSegment(username string) bool {
	if username == "" || username == "." || username == ".." {
		return false
	}
	return !strings.ContainsAny(username, "/\\\x00")
}

// RelativePlaylistPath computes a POSIX relative path from fromDir (for example
// "users/alice/Playlists") to toRelPath (for example "shared/mixed/1.flac" ->
// "../../../shared/mixed/1.flac", or "users/alice/Music/a.mp3" ->
// "../Music/a.mp3").
func RelativePlaylistPath(fromDir, toRelPath string) string {
	from := accessutil.Canonical(fromDir)
	to := accessutil.Canonical(toRelPath)
	if to == "" {
		return ""
	}
	if from == "" {
		return to
	}
	fromParts := strings.Split(from, "/")
	toParts := strings.Split(to, "/")
	common := 0
	for common < len(fromParts) && common < len(toParts) && fromParts[common] == toParts[common] {
		common++
	}
	up := len(fromParts) - common
	parts := make([]string, 0, up+len(toParts)-common)
	for range up {
		parts = append(parts, "..")
	}
	parts = append(parts, toParts[common:]...)
	return strings.Join(parts, "/")
}

// ResolvePlaylistPath resolves a relative path written in an M3U8 file located
// in playlistDir to a canonical path inside the files root. It returns false
// for URLs, absolute paths, Windows drive paths, or relative paths that escape
// above the files root.
func ResolvePlaylistPath(playlistDir, rawPath string) (string, bool) {
	p := strings.TrimSpace(rawPath)
	if p == "" {
		return "", false
	}
	p = strings.ReplaceAll(p, "\\", "/")
	if isExternalOrAbsolutePath(p) {
		return "", false
	}
	dir := accessutil.Canonical(playlistDir)
	var joined string
	if dir == "" {
		joined = path.Clean(p)
	} else {
		joined = path.Clean(dir + "/" + p)
	}
	if joined == "." || joined == "" || joined == ".." || strings.HasPrefix(joined, "../") {
		return "", false
	}
	return joined, true
}

func isExternalOrAbsolutePath(p string) bool {
	if strings.HasPrefix(p, "/") {
		return true
	}
	// Reject Windows drive letters like C:/foo.
	if len(p) >= 2 && p[1] == ':' && ((p[0] >= 'a' && p[0] <= 'z') || (p[0] >= 'A' && p[0] <= 'Z')) {
		return true
	}
	// Reject URI schemes like http://, https://, file://.
	if idx := strings.Index(p, "://"); idx > 0 {
		scheme := p[:idx]
		allScheme := true
		for _, r := range scheme {
			if !isSchemeChar(r) {
				allScheme = false
				break
			}
		}
		if allScheme {
			return true
		}
	}
	return false
}

func isSchemeChar(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '+' || r == '-' || r == '.'
}

// ParseM3U8 reads an M3U8 playlist from r, resolving relative paths against
// playlistDir (for example "users/alice/Playlists"). The read is bounded to
// MaxPlaylistBytes and MaxPlaylistEntries.
func ParseM3U8(r io.Reader, playlistDir string) ([]M3U8Entry, error) {
	limited := &io.LimitedReader{R: r, N: MaxPlaylistBytes + 1}
	scanner := bufio.NewScanner(limited)
	scanner.Buffer(make([]byte, 0, 4096), maxM3U8LineBytes)

	entries := make([]M3U8Entry, 0)
	pendingTitle := ""
	pendingDur := -1
	pendingSerial := ""
	firstLine := true

	for scanner.Scan() {
		line := scanner.Text()
		if firstLine {
			line = strings.TrimPrefix(line, "\xef\xbb\xbf")
			firstLine = false
		}
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "#") {
			if rest, ok := strings.CutPrefix(line, extInfPrefix); ok {
				pendingDur, pendingTitle = parseExtInf(rest)
			} else if rest, ok := strings.CutPrefix(line, extQuarkSerialPrefix); ok {
				pendingSerial = strings.TrimSpace(rest)
			}
			continue
		}

		if len(entries) >= MaxPlaylistEntries {
			return nil, ErrTooManyPlaylistEntries
		}

		var relPath string
		if pendingSerial != "" {
			normalized := strings.ReplaceAll(line, "\\", "/")
			if !isExternalOrAbsolutePath(normalized) {
				cleaned := path.Clean(normalized)
				if cleaned != "." && cleaned != "" && cleaned != ".." && !strings.HasPrefix(cleaned, "../") {
					relPath = cleaned
				}
			}
		} else if resolved, ok := ResolvePlaylistPath(playlistDir, line); ok {
			relPath = resolved
		}

		entries = append(entries, M3U8Entry{
			RawPath:     line,
			Serial:      pendingSerial,
			RelPath:     relPath,
			Title:       pendingTitle,
			DurationSec: pendingDur,
		})
		pendingTitle = ""
		pendingDur = -1
		pendingSerial = ""
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read m3u8: %w", err)
	}
	if limited.N == 0 {
		return nil, ErrPlaylistTooLarge
	}
	return entries, nil
}

// parseExtInf parses the part after "#EXTINF:": "<duration>[ attrs],<title>".
func parseExtInf(rest string) (int, string) {
	durPart, title, hasComma := strings.Cut(rest, ",")
	if !hasComma {
		durPart = rest
	}
	durToken := strings.TrimSpace(durPart)
	if fields := strings.Fields(durToken); len(fields) > 0 {
		durToken = fields[0]
	}
	dur := -1
	if f, err := strconv.ParseFloat(durToken, 64); err == nil && !math.IsNaN(f) && !math.IsInf(f, 0) && f >= 0 {
		dur = int(math.Round(f))
	}
	return dur, strings.TrimSpace(title)
}

// FormatM3U8 writes entries as an extended UTF-8 M3U playlist (#EXTM3U) to w,
// emitting paths relative to playlistDir for internal-drive entries so external
// players can open the file directly.
func FormatM3U8(w io.Writer, playlistDir string, entries []M3U8Entry) error {
	if len(entries) > MaxPlaylistEntries {
		return ErrTooManyPlaylistEntries
	}
	bw := bufio.NewWriter(w)
	if _, err := bw.WriteString(extM3UHeader + "\n"); err != nil {
		return err
	}
	for _, entry := range entries {
		dur := entry.DurationSec
		if dur < 0 {
			dur = -1
		}
		title := sanitizeM3U8Line(entry.Title)
		if title == "" {
			title = fallbackTitle(entry)
		}
		if _, err := fmt.Fprintf(bw, "%s%d,%s\n", extInfPrefix, dur, title); err != nil {
			return err
		}
		if entry.Serial != "" {
			serial := sanitizeM3U8Line(entry.Serial)
			if _, err := fmt.Fprintf(bw, "%s%s\n", extQuarkSerialPrefix, serial); err != nil {
				return err
			}
			linePath := sanitizeM3U8Line(entry.RelPath)
			if linePath == "" {
				linePath = sanitizeM3U8Line(entry.RawPath)
			}
			if _, err := bw.WriteString(linePath + "\n"); err != nil {
				return err
			}
			continue
		}
		linePath := ""
		if entry.RelPath != "" {
			linePath = RelativePlaylistPath(playlistDir, entry.RelPath)
		} else {
			linePath = sanitizeM3U8Line(entry.RawPath)
		}
		if _, err := bw.WriteString(linePath + "\n"); err != nil {
			return err
		}
	}
	return bw.Flush()
}

func sanitizeM3U8Line(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}

func fallbackTitle(entry M3U8Entry) string {
	p := entry.RelPath
	if p == "" {
		p = strings.ReplaceAll(entry.RawPath, "\\", "/")
	}
	base := path.Base(p)
	if base == "." || base == "/" {
		return ""
	}
	ext := path.Ext(base)
	if ext != "" && len(ext) < len(base) {
		return strings.TrimSuffix(base, ext)
	}
	return base
}

// extInfTitle formats a library track's #EXTINF display title as
// "Artist - Title", or just "Title" when Artist is empty.
func extInfTitle(artist, title string) string {
	artist = strings.TrimSpace(artist)
	title = strings.TrimSpace(title)
	if artist != "" && title != "" {
		return artist + " - " + title
	}
	if title != "" {
		return title
	}
	return artist
}
