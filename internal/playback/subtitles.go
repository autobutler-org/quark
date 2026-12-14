package playback

import (
	"cmp"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// Subtitle is a subtitle file beside a video whose name starts with the
// video's: Movie.mkv has Movie.srt, Movie.en.srt and Movie.forced.en.vtt.
type Subtitle struct {
	// RelPath is the subtitle file's files-relative path, on the video's
	// device; GET /playback/subtitles/file serves it.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	// Format is the file's kind: srt, vtt, ass or ssa.
	Format string `json:"format"`
	// Language is the lowercase language its name carries, its two-letter
	// ISO 639-1 code where there is one ("en", "pt-br"); empty when the name
	// carries none.
	Language string `json:"language,omitempty"`
	// Forced marks a track meant to be on whatever the viewer chose: only the
	// foreign-language lines.
	Forced bool `json:"forced"`
	// HearingImpaired marks a track that also describes sounds (SDH, CC).
	HearingImpaired bool `json:"hearingImpaired"`
	// Label is what else the name says between the video's name and the
	// extension, with the language and the flags taken out ("Commentary");
	// empty when nothing is left.
	Label string `json:"label,omitempty"`
	// Size is the file's size in bytes, so a client can refuse one too large
	// to parse.
	Size int64 `json:"size"`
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
