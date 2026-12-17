package playback

// cspell:ignore webvtt vobsub

import (
	"cmp"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// Subtitle is a subtitle track for a video: either a subtitle file beside
// the video (Movie.mkv has Movie.srt, Movie.en.srt and Movie.forced.en.vtt)
// or a subtitle track stored inside the video file itself.
type Subtitle struct {
	// RelPath is the subtitle file's files-relative path for a sidecar, or
	// the video file's files-relative path for an embedded track, on the
	// video's device; GET /playback/subtitles/file serves it.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath for a sidecar file; empty for an
	// embedded track.
	Name string `json:"name"`
	// Format is the text format served by GET /playback/subtitles/file: srt,
	// vtt, ass or ssa for a sidecar, vtt for an extractable embedded track,
	// and empty for an unavailable embedded track.
	Format string `json:"format"`
	// Language is the lowercase language tag, its two-letter ISO 639-1 code
	// where there is one ("en", "pt-br"); empty when unknown.
	Language string `json:"language,omitempty"`
	// Default marks an embedded track flagged as default by the container.
	Default bool `json:"default,omitempty"`
	// Forced marks a track meant to be on whatever the viewer chose: only the
	// foreign-language lines.
	Forced bool `json:"forced"`
	// HearingImpaired marks a track that also describes sounds (SDH, CC).
	HearingImpaired bool `json:"hearingImpaired"`
	// Label is what else the name says between the video's name and the
	// extension for a sidecar ("Commentary"), or the track's title for an
	// embedded track; empty when nothing is set.
	Label string `json:"label,omitempty"`
	// Size is the file's size in bytes for a sidecar, or 0 for an embedded
	// track whose WebVTT stream is extracted on demand.
	Size int64 `json:"size"`
	// Embedded is true for a subtitle track stored inside the video file.
	Embedded bool `json:"embedded,omitempty"`
	// Track is the 1-based embedded subtitle track index inside the video; 0
	// for a sidecar file.
	Track int `json:"track,omitempty"`
	// Codec is the normalized subtitle codec for an embedded track ("srt",
	// "ass", "ssa", "webvtt", "mov_text", "pgs", "vobsub", etc.); empty for
	// a sidecar file.
	Codec string `json:"codec,omitempty"`
	// Unavailable is true for an embedded track that cannot be extracted as
	// text (such as image-based PGS or VobSub tracks).
	Unavailable bool `json:"unavailable,omitempty"`
}

// SubtitleFormats is every subtitle file extension Sidecars finds, without
// its dot.
var SubtitleFormats = []string{"srt", "vtt", "ass", "ssa"}

// SubtitleFormat returns the format of the subtitle file name names, and
// false when its extension is not one of SubtitleFormats.
func SubtitleFormat(name string) (string, bool) {
	ext := strings.ToLower(strings.TrimPrefix(path.Ext(name), "."))
	return ext, slices.Contains(SubtitleFormats, ext)
}

// Sidecars picks the subtitle files for the video named videoName out of the
// listing of its folder, in name order. A file is one when its extension is a
// subtitle format and its name, without the extension, is the video's name
// without its extension, alone or followed by a dot and more: "Movie.srt"
// and "Movie.en.srt" for "Movie.mkv", never "Movie 2.srt". The match ignores
// case. "Movie.chapters.vtt" is the video's chapters (see ChapterSidecar)
// and is left out. dir is the folder's files-relative path.
func Sidecars(dir, videoName string, entries []vfs.FileInfo) []Subtitle {
	base := strings.TrimSuffix(videoName, path.Ext(videoName))
	subtitles := []Subtitle{}
	for _, entry := range entries {
		format, ok := SubtitleFormat(entry.Name)
		if entry.IsDir || !ok {
			continue
		}
		stem := entry.Name[:len(entry.Name)-len(format)-1]
		if len(stem) < len(base) || !strings.EqualFold(stem[:len(base)], base) {
			continue
		}
		rest := stem[len(base):]
		// Movie.chapters.vtt is the video's chapters, not a track.
		if (rest != "" && rest[0] != '.') || (format == "vtt" && isChapterVTT(strings.TrimPrefix(rest, "."))) {
			continue
		}
		subtitle := Subtitle{
			RelPath: path.Join(dir, entry.Name),
			Name:    entry.Name,
			Format:  format,
			Size:    entry.Size,
		}
		subtitle.readTags(strings.TrimPrefix(rest, "."))
		subtitles = append(subtitles, subtitle)
	}
	slices.SortFunc(subtitles, func(a, b Subtitle) int { return cmp.Compare(a.Name, b.Name) })
	return subtitles
}

// readTags reads the dot-separated tags between a video's name and the
// subtitle extension. The first tag that names a language is the language,
// forced, sdh, cc and hi set the flags (hi only once a language is known, so
// a lone .hi. is still Hindi), and default is dropped. Whatever is left is
// the label, its tags joined by spaces.
func (s *Subtitle) readTags(tags string) {
	if tags == "" {
		return
	}
	var label []string
	for _, tag := range strings.Split(tags, ".") {
		lower := strings.ToLower(strings.TrimSpace(tag))
		switch {
		case lower == "":
		case lower == "forced":
			s.Forced = true
		case lower == "sdh" || lower == "cc" || (lower == "hi" && s.Language != ""):
			s.HearingImpaired = true
		case lower == "default":
		case s.Language == "" && languageTag(lower) != "":
			s.Language = languageTag(lower)
		default:
			label = append(label, strings.TrimSpace(tag))
		}
	}
	s.Label = strings.Join(label, " ")
}

// languageTag returns the language tag a lowercase file name tag spells, its
// ISO 639-1 code where there is one: "en", "eng" and "english" are all "en",
// and "pt-br" keeps its region. Empty when the tag names no language this
// table knows, so "v2" or "commentary" is not taken for one.
func languageTag(tag string) string {
	primary, region, hasRegion := strings.Cut(tag, "-")
	if !hasRegion {
		primary, region, hasRegion = strings.Cut(tag, "_")
	}
	code, ok := languageCodes[primary]
	if !ok {
		return ""
	}
	if !hasRegion {
		return code
	}
	if len(region) < 2 || len(region) > 8 || strings.ContainsFunc(region, func(r rune) bool {
		return (r < 'a' || r > 'z') && (r < '0' || r > '9')
	}) {
		return ""
	}
	return code + "-" + region
}

// containerLanguageTag normalizes a language tag stored in a container track
// header (ISO 639-1, ISO 639-2 or BCP-47) into lowercase ISO 639-1 where
// known ("eng" -> "en", "pt-BR" -> "pt-br"), preserving unknown valid 2- or
// 3-letter tags and returning empty for undetermined markers ("und", "zxx",
// "mis", "mul").
func containerLanguageTag(raw string) string {
	lower := strings.ToLower(strings.TrimSpace(strings.TrimRight(raw, "\x00")))
	switch lower {
	case "", "und", "zxx", "mis", "mul":
		return ""
	}
	if tag := languageTag(lower); tag != "" {
		return tag
	}
	primary, region, hasRegion := strings.Cut(lower, "-")
	if !hasRegion {
		primary, region, hasRegion = strings.Cut(lower, "_")
	}
	if len(primary) < 2 || len(primary) > 3 || strings.ContainsFunc(primary, func(r rune) bool {
		return r < 'a' || r > 'z'
	}) {
		return ""
	}
	if !hasRegion {
		return primary
	}
	if len(region) < 2 || len(region) > 8 || strings.ContainsFunc(region, func(r rune) bool {
		return (r < 'a' || r > 'z') && (r < '0' || r > '9')
	}) {
		return primary
	}
	return primary + "-" + region
}

// languageCodes maps each spelling of a language a subtitle file name uses
// (ISO 639-1, both ISO 639-2 codes, the English name) to its ISO 639-1 code.
var languageCodes = func() map[string]string {
	codes := map[string]string{}
	for _, spellings := range [][]string{
		{"en", "eng", "english"},
		{"es", "spa", "spanish", "espanol"},
		{"fr", "fra", "fre", "french"},
		{"de", "deu", "ger", "german"},
		{"it", "ita", "italian"},
		{"pt", "por", "portuguese"},
		{"nl", "nld", "dut", "dutch"},
		{"sv", "swe", "swedish"},
		{"no", "nor", "norwegian"},
		{"nb", "nob"},
		{"nn", "nno"},
		{"da", "dan", "danish"},
		{"fi", "fin", "finnish"},
		{"is", "isl", "ice", "icelandic"},
		{"pl", "pol", "polish"},
		{"cs", "ces", "cze", "czech"},
		{"sk", "slk", "slo", "slovak"},
		{"hu", "hun", "hungarian"},
		{"ro", "ron", "rum", "romanian"},
		{"bg", "bul", "bulgarian"},
		{"hr", "hrv", "croatian"},
		{"sr", "srp", "serbian"},
		{"el", "ell", "gre", "greek"},
		{"tr", "tur", "turkish"},
		{"ru", "rus", "russian"},
		{"uk", "ukr", "ukrainian"},
		{"ar", "ara", "arabic"},
		{"he", "heb", "hebrew"},
		{"fa", "fas", "per", "persian"},
		{"hi", "hin", "hindi"},
		{"th", "tha", "thai"},
		{"vi", "vie", "vietnamese"},
		{"id", "ind", "indonesian"},
		{"ms", "msa", "may", "malay"},
		{"tl", "fil", "tagalog", "filipino"},
		{"zh", "zho", "chi", "chinese"},
		{"ja", "jpn", "japanese"},
		{"ko", "kor", "korean"},
		{"ca", "cat", "catalan"},
	} {
		for _, spelling := range spellings {
			codes[spelling] = spellings[0]
		}
	}
	return codes
}()
