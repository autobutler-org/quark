package playback

// cspell:ignore bdrip brrip bluray dvdrip hdtv tmdb webrip saison staffel temporada featurettes

import (
	"path"
	"regexp"
	"strconv"
	"strings"
)

// LibraryKind is what a theater library folder holds: films or shows.
type LibraryKind string

const (
	// LibraryMovies is a folder of films, one tile per title.
	LibraryMovies LibraryKind = "movies"
	// LibraryTV is a folder of shows, each grouped into seasons and episodes.
	LibraryTV LibraryKind = "tv"
)

// libraryFolderNames maps every folder name that makes a folder a library,
// lowercased, to the kind of library it is. A folder is marked by its name:
// renaming one "Movies" or "TV Shows" puts it in the theater, and there is
// nothing else to store.
var libraryFolderNames = map[string]LibraryKind{
	"movies":     LibraryMovies,
	"films":      LibraryMovies,
	"tv":         LibraryTV,
	"tv shows":   LibraryTV,
	"tv series":  LibraryTV,
	"shows":      LibraryTV,
	"television": LibraryTV,
}

// LibraryKindOf returns the kind of library a folder named name is, and false
// when the name does not make it one. The match ignores case and the space,
// dot, dash or underscore between words ("TV_Shows", "tv-shows").
func LibraryKindOf(name string) (LibraryKind, bool) {
	kind, ok := libraryFolderNames[folderKey(name)]
	return kind, ok
}

// folderKey spells a folder name one way for the tables here: lowercase, its
// words separated by single spaces whatever separated them before.
func folderKey(name string) string {
	return strings.Join(strings.FieldsFunc(strings.ToLower(name), func(r rune) bool {
		return r == ' ' || r == '.' || r == '_' || r == '-'
	}), " ")
}

// extraFolderNames are the folders beside a film or an episode that hold
// trailers and bonus material rather than the thing itself, as folderKey
// spells them.
var extraFolderNames = map[string]bool{
	"extras": true, "featurettes": true, "featurette": true, "behind the scenes": true,
	"deleted scenes": true, "interviews": true, "scenes": true, "shorts": true,
	"trailers": true, "trailer": true, "samples": true, "sample": true, "other": true,
	"bonus": true, "bonus features": true, "special features": true, "making of": true,
	"theme music": true, "backdrops": true,
}

// isExtraFolder reports whether a folder named name holds bonus material.
func isExtraFolder(name string) bool {
	return extraFolderNames[folderKey(name)]
}

// isSampleVideo reports whether a video file's stem names a release sample,
// a short clip shipped beside the film ("sample.mkv", "Heist-sample.mkv").
func isSampleVideo(stem string) bool {
	lower := strings.ToLower(stem)
	return lower == "sample" || strings.HasSuffix(lower, "-sample") || strings.HasSuffix(lower, ".sample")
}

var (
	// yearPattern finds a release year that is not the first thing in a
	// name, in brackets or between separators: "Heist (2019)", "Heist.2019".
	yearPattern = regexp.MustCompile(`[\s._\-\(\[]((?:19|20)\d{2})(?:[\s._\-\)\]]|$)`)
	// qualityPattern finds the first release tag, where the title ends in a
	// name like "Heist.1080p.BluRay.x264".
	qualityPattern = regexp.MustCompile(`(?i)(?:^|[\s._\-\[\(])(?:2160p|1080p|720p|576p|480p|4k|uhd|bluray|blu-ray|brrip|bdrip|web-?dl|webrip|hdtv|dvdrip|dvd|x264|x265|h\.?264|h\.?265|hevc|10bit|hdr|remux|proper|repack|extended|unrated)(?:[\s._\-\]\)]|$)`)
	// bracketPattern is a tag in square or curly brackets: "[Group]", "{tmdb-1}".
	bracketPattern = regexp.MustCompile(`\[[^\]]*\]|\{[^}]*\}`)
	// seasonEpisodePattern is "S01E03", "s1e3" or "S01.E03".
	seasonEpisodePattern = regexp.MustCompile(`(?i)(?:^|[^a-z0-9])s(\d{1,2})[\s._\-]?e(\d{1,3})`)
	// crossPattern is "1x03".
	crossPattern = regexp.MustCompile(`(?i)(?:^|[^a-z0-9])(\d{1,2})x(\d{2,3})(?:[^0-9]|$)`)
	// episodeOnlyPattern is "E03", "Ep 3" or "Episode 3" with no season.
	episodeOnlyPattern = regexp.MustCompile(`(?i)(?:^|[^a-z0-9])(?:episode|ep|e)[\s._\-]?(\d{1,3})(?:[^0-9]|$)`)
	// leadingNumberPattern is a name that starts with its episode number:
	// "03 - Title", "03. Title", "03 Title", "03".
	leadingNumberPattern = regexp.MustCompile(`^(\d{1,3})(?:[\s._\-]+(.*))?$`)
	// seasonFolderPattern is a season folder: "Season 1", "S01", "Series 2".
	seasonFolderPattern = regexp.MustCompile(`(?i)^(?:season|series|staffel|saison|temporada|s)[\s._\-]*(\d{1,3})$`)
	// multiEpisodePattern is the later episodes of a double episode, right
	// after the first: the "E02" of "S01E01E02" or "S01E01-E02".
	multiEpisodePattern = regexp.MustCompile(`(?i)^(?:-?e\d{1,3})+`)
)

// nameWords splits a name into its words, treating dots and underscores as
// spaces when the name has no spaces of its own ("The.Matrix" is two words,
// "Mr. Robot" keeps its dot), and dashes between words as separators.
func nameWords(name string) []string {
	name = strings.ReplaceAll(name, "_", " ")
	if !strings.Contains(name, " ") {
		name = strings.ReplaceAll(name, ".", " ")
	}
	words := strings.Fields(name)
	kept := words[:0]
	for _, word := range words {
		if word != "-" {
			kept = append(kept, word)
		}
	}
	return kept
}

// cleanTitle turns a fragment of a file name into the words a person would
// write: tags in square brackets dropped, separators made spaces, trailing
// punctuation trimmed.
func cleanTitle(s string) string {
	s = bracketPattern.ReplaceAllString(s, " ")
	words := nameWords(s)
	return strings.Trim(strings.Join(words, " "), " -.,:([")
}

// stemOf is a file name without its extension.
func stemOf(name string) string {
	return strings.TrimSuffix(name, path.Ext(name))
}

// ParseTitle reads a film or show title and its year out of a file or folder
// name: "Heist (2019).mp4" and "Heist.2019.1080p.BluRay.mkv" are both
// "Heist", 2019. A year that is the whole of the start of the name is the
// title ("1917.mkv", "2001 A Space Odyssey (1968)"). year is 0 when the name
// carries none. Pass a file name with its extension removed.
func ParseTitle(name string) (title string, year int) {
	name = bracketPattern.ReplaceAllString(name, " ")
	end := len(name)
	matches := yearPattern.FindAllStringSubmatchIndex(name, -1)
	if len(matches) > 0 {
		last := matches[len(matches)-1]
		year, _ = strconv.Atoi(name[last[2]:last[3]])
		end = last[0]
	} else if loc := qualityPattern.FindStringIndex(name); loc != nil && loc[0] > 0 {
		end = loc[0]
	}
	title = cleanTitle(name[:end])
	if title == "" {
		return cleanTitle(name), 0
	}
	return title, year
}

// EpisodeRef is what a TV file name says about the episode it holds.
type EpisodeRef struct {
	// Show is the show the name gives before its episode number, empty when
	// it gives none ("Season 1/03 - Pilot.mkv").
	Show string
	// Season is the season number, -1 when the name gives none.
	Season int
	// Episode is the episode number, 0 when the name gives none.
	Episode int
	// Title is the episode title the name gives after its number, empty when
	// it gives none.
	Title string
}

// ParseEpisode reads a TV file name (its extension removed) for the show,
// season, episode and title: "Show S01E03 Title", "Show.1x03.Title",
// "Show - Episode 3", "03 - Title". A bare leading number is the episode
// only when leadingNumber is set, since a film's name can start with one too.
func ParseEpisode(stem string, leadingNumber bool) EpisodeRef {
	ref := EpisodeRef{Season: -1}
	name := bracketPattern.ReplaceAllString(stem, " ")
	var rest string
	if m := seasonEpisodePattern.FindStringSubmatchIndex(name); m != nil {
		ref.Season, _ = strconv.Atoi(name[m[2]:m[3]])
		ref.Episode, _ = strconv.Atoi(name[m[4]:m[5]])
		ref.Show, rest = name[:m[0]], name[m[5]:]
	} else if m := crossPattern.FindStringSubmatchIndex(name); m != nil {
		ref.Season, _ = strconv.Atoi(name[m[2]:m[3]])
		ref.Episode, _ = strconv.Atoi(name[m[4]:m[5]])
		ref.Show, rest = name[:m[0]], name[m[5]:]
	} else if m := leadingNumberPattern.FindStringSubmatch(strings.TrimSpace(name)); m != nil && leadingNumber {
		ref.Episode, _ = strconv.Atoi(m[1])
		rest = m[2]
	} else if m := episodeOnlyPattern.FindStringSubmatchIndex(name); m != nil {
		ref.Episode, _ = strconv.Atoi(name[m[2]:m[3]])
		ref.Show, rest = name[:m[0]], name[m[3]:]
	} else {
		return EpisodeRef{Season: -1, Title: cleanTitle(name)}
	}
	// A double episode ("S01E01E02", "S01E01-E02") is filed under its first.
	rest = strings.TrimLeft(multiEpisodePattern.ReplaceAllString(rest, ""), " ._-")
	if loc := qualityPattern.FindStringIndex(rest); loc != nil {
		rest = rest[:loc[0]]
	}
	ref.Show, _ = ParseTitle(ref.Show)
	ref.Title = cleanTitle(rest)
	return ref
}

// ParseSeasonFolder returns the season a folder name gives: "Season 1",
// "S01" and "Series 1" are 1, "Specials" is 0. false when the name is not a
// season folder's.
func ParseSeasonFolder(name string) (int, bool) {
	if strings.EqualFold(strings.TrimSpace(name), "specials") {
		return 0, true
	}
	m := seasonFolderPattern.FindStringSubmatch(strings.TrimSpace(name))
	if m == nil {
		return 0, false
	}
	n, _ := strconv.Atoi(m[1])
	return n, true
}

// posterNames are the image files that are a folder's poster, in the order
// one is preferred over another.
var posterNames = []string{"poster.jpg", "poster.jpeg", "poster.png", "folder.jpg", "folder.jpeg", "folder.png"}

// posterRank is where name falls in posterNames, ignoring case, and false
// when it is not a poster file.
func posterRank(name string) (int, bool) {
	lower := strings.ToLower(name)
	for i, candidate := range posterNames {
		if lower == candidate {
			return i, true
		}
	}
	return 0, false
}
