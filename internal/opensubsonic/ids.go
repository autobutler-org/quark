package opensubsonic

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

const (
	prefixTrack    = "tr-"
	prefixAlbum    = "al-"
	prefixArtist   = "ar-"
	prefixDir      = "dir-"
	prefixPlaylist = "pl-"
	prefixCover    = "co-tr-"
)

func trackID(id int64) string {
	return prefixTrack + strconv.FormatInt(id, 10)
}

func parseTrackID(raw string) (int64, bool) {
	s, ok := strings.CutPrefix(raw, prefixTrack)
	if !ok || s == "" {
		return 0, false
	}
	id, err := strconv.ParseInt(s, 10, 64)
	if err != nil || id <= 0 {
		return 0, false
	}
	return id, true
}

func coverIDForTrack(id int64) string {
	if id <= 0 {
		return ""
	}
	return prefixCover + strconv.FormatInt(id, 10)
}

func parseCoverTrackID(raw string) (int64, bool) {
	s, ok := strings.CutPrefix(raw, prefixCover)
	if !ok || s == "" {
		return 0, false
	}
	id, err := strconv.ParseInt(s, 10, 64)
	if err != nil || id <= 0 {
		return 0, false
	}
	return id, true
}

func albumID(albumKey string) string {
	return prefixAlbum + albumKey
}

func parseAlbumID(raw string) (string, bool) {
	s, ok := strings.CutPrefix(raw, prefixAlbum)
	if !ok || s == "" {
		return "", false
	}
	return s, true
}

// artistID returns a deterministic, URL-safe, case-insensitive ID for an album
// artist name without needing a separate music_artists table.
func artistID(name string) string {
	sum := sha256.Sum256([]byte(strings.ToLower(name)))
	return prefixArtist + hex.EncodeToString(sum[:16])
}

func parseArtistID(raw string) (string, bool) {
	s, ok := strings.CutPrefix(raw, prefixArtist)
	if !ok || len(s) != 32 {
		return "", false
	}
	if _, err := hex.DecodeString(s); err != nil {
		return "", false
	}
	return prefixArtist + strings.ToLower(s), true
}

func dirID(serial, relPath string) string {
	payload := serial + "\x00" + accessutil.Canonical(relPath)
	return prefixDir + base64.RawURLEncoding.EncodeToString([]byte(payload))
}

func parseDirID(raw string) (serial, relPath string, ok bool) {
	s, has := strings.CutPrefix(raw, prefixDir)
	if !has || s == "" {
		return "", "", false
	}
	dec, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil {
		return "", "", false
	}
	serial, p, found := strings.Cut(string(dec), "\x00")
	if !found {
		return "", "", false
	}
	canonical := accessutil.Canonical(p)
	if canonical == "" {
		return "", "", false
	}
	return serial, canonical, true
}

func playlistID(name string) string {
	return prefixPlaylist + base64.RawURLEncoding.EncodeToString([]byte(name))
}

func parsePlaylistID(raw string) (string, bool) {
	s, ok := strings.CutPrefix(raw, prefixPlaylist)
	if !ok || s == "" {
		return "", false
	}
	dec, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil || len(dec) == 0 {
		return "", false
	}
	return string(dec), true
}

var ignoredArticlePrefixes = []string{"the ", "el ", "la ", "los ", "las ", "le ", "les "}

// indexBucket returns the Subsonic A-Z or "#" index heading for name after
// stripping any leading ignored article.
func indexBucket(name string) string {
	trimmed := strings.TrimSpace(name)
	lower := strings.ToLower(trimmed)
	for _, art := range ignoredArticlePrefixes {
		if strings.HasPrefix(lower, art) {
			trimmed = strings.TrimSpace(trimmed[len(art):])
			break
		}
	}
	r, size := utf8.DecodeRuneInString(trimmed)
	if size == 0 {
		return "#"
	}
	u := unicode.ToUpper(r)
	if u >= 'A' && u <= 'Z' {
		return string(u)
	}
	return "#"
}
