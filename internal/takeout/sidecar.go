package takeout

// cspell:ignore metad metadaten métadonnées metadatos metadati bearbeitet modifié editado modificato

import (
	"encoding/json"
	"io"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// supplementalSuffix is what Takeout has put between a photo's name and
// ".json" since 2024: IMG_1.jpg.supplemental-metadata.json. A long name loses
// the end of it first, so IMG_1.jpg.supplemental-metad.json is the same thing.
const supplementalSuffix = "supplemental-metadata"

// truncatedSidecarLength is the shortest sidecar name Takeout may have cut
// short. It caps a name at 51 characters, ".json" included, so a sidecar
// shorter than this holds its photo's whole name.
const truncatedSidecarLength = 46

// maxJSONBytes bounds a sidecar or album metadata file. Real ones are a few
// kilobytes; anything past this is not one and is read as holding nothing.
const maxJSONBytes = 1 << 20

// duplicateMark is the "(1)" Takeout adds to the second photo of a name in a
// folder, before the extension of the photo and at the very end of its
// sidecar's name: IMG_1(1).jpg and IMG_1.jpg(1).json.
var (
	mediaDuplicate   = regexp.MustCompile(`^(.*)(\(\d+\))(\.[^.]*)$`)
	sidecarDuplicate = regexp.MustCompile(`^(.*)(\(\d+\))$`)
)

// editedSuffixes are what Google Photos appends to the stem of an edited copy,
// in the languages a Takeout is most often in. The edited copy has no sidecar
// of its own and takes the original's.
var editedSuffixes = []string{"-edited", "-bearbeitet", "-modifié", "-editado", "-modificato"}

// albumMetadataNames are the names Takeout gives an album folder's own
// metadata file, whose title is the album's name.
var albumMetadataNames = map[string]bool{
	"metadata.json": true, "metadaten.json": true, "métadonnées.json": true,
	"metadatos.json": true, "metadati.json": true,
}

// isJSON reports whether name is a JSON file.
func isJSON(name string) bool {
	return strings.EqualFold(path.Ext(name), ".json")
}

// isAlbumMetadata reports whether name is an album folder's metadata file,
// metadata.json or metadata(1).json, rather than a photo's sidecar.
func isAlbumMetadata(name string) bool {
	lower := strings.ToLower(name)
	stem := strings.TrimSuffix(lower, ".json")
	if m := sidecarDuplicate.FindStringSubmatch(stem); m != nil {
		lower = m[1] + ".json"
	}
	return albumMetadataNames[lower]
}

// sidecarKey is what a sidecar's name says about the photo it describes: the
// photo's name, or as much of it as survived, and its duplicate mark.
type sidecarKey struct {
	ref string
	dup string
}

// sidecarIndex finds the sidecar of a photo among the sidecars of its folder.
type sidecarIndex struct {
	// byRef is each sidecar by the name it gives.
	byRef map[sidecarKey]string
	// byStem is each sidecar by the stem of the name it gives, for a Live
	// Photo's video, which shares its photo's sidecar.
	byStem map[sidecarKey]string
	// truncated are the sidecars whose names may have been cut short.
	truncated []truncatedSidecar
}

// truncatedSidecar is a sidecar whose name may have lost its end.
type truncatedSidecar struct {
	key  sidecarKey
	name string
}

// newSidecarIndex indexes the sidecar names of one folder.
func newSidecarIndex(names []string) sidecarIndex {
	idx := sidecarIndex{byRef: map[sidecarKey]string{}, byStem: map[sidecarKey]string{}}
	for _, name := range names {
		key := parseSidecarName(name)
		if key.ref == "" {
			continue
		}
		if _, taken := idx.byRef[key]; !taken {
			idx.byRef[key] = name
		}
		stemKey := sidecarKey{ref: stem(key.ref), dup: key.dup}
		if _, taken := idx.byStem[stemKey]; !taken {
			idx.byStem[stemKey] = name
		}
		if len(name) >= truncatedSidecarLength {
			idx.truncated = append(idx.truncated, truncatedSidecar{key: key, name: name})
		}
	}
	return idx
}

// parseSidecarName reads a sidecar's name: IMG_1.jpg.json,
// IMG_1.jpg(1).json, IMG_1.jpg.supplemental-metadata(1).json and their
// truncated forms all name IMG_1.jpg, the last two as its duplicate (1).
func parseSidecarName(name string) sidecarKey {
	s := name[:len(name)-len(path.Ext(name))]
	var key sidecarKey
	if m := sidecarDuplicate.FindStringSubmatch(s); m != nil {
		s, key.dup = m[1], m[2]
	}
	if i := strings.LastIndex(s, "."); i >= 0 {
		if seg := strings.ToLower(s[i+1:]); seg != "" && strings.HasPrefix(supplementalSuffix, seg) {
			s = s[:i]
		}
	}
	key.ref = s
	return key
}

// find returns the name of the sidecar describing the photo or video name,
// "" when the folder holds none. It tries, in order: the whole name; the name
// with its duplicate mark moved to the sidecar's end; the name without its
// extension, as older exports wrote it; each of those for the original of an
// edited copy; a sidecar sharing the stem, as a Live Photo's video shares its
// photo's; and last, a sidecar whose name was cut short and is the start of
// this one.
func (idx sidecarIndex) find(name string) string {
	if found, ok := idx.byRef[sidecarKey{ref: name}]; ok {
		return found
	}
	base, dup := name, ""
	if m := mediaDuplicate.FindStringSubmatch(name); m != nil {
		base, dup = m[1]+m[3], m[2]
	}
	candidates := []string{base}
	if original := unedited(base); original != base {
		candidates = append(candidates, original)
	}
	for _, c := range candidates {
		if found, ok := idx.byRef[sidecarKey{ref: c, dup: dup}]; ok {
			return found
		}
		if found, ok := idx.byRef[sidecarKey{ref: stem(c), dup: dup}]; ok {
			return found
		}
	}
	for _, c := range candidates {
		if found, ok := idx.byStem[sidecarKey{ref: stem(c), dup: dup}]; ok {
			return found
		}
	}
	best := ""
	bestLen := 0
	for _, t := range idx.truncated {
		if t.key.dup != dup || len(t.key.ref) <= bestLen {
			continue
		}
		for _, c := range candidates {
			if strings.HasPrefix(c, t.key.ref) {
				best, bestLen = t.name, len(t.key.ref)
				break
			}
		}
	}
	return best
}

// stem is name without its extension.
func stem(name string) string {
	return strings.TrimSuffix(name, path.Ext(name))
}

// unedited is the name of the original an edited copy was made from:
// IMG_1-edited.jpg is IMG_1.jpg. Any other name is returned as it is.
func unedited(name string) string {
	ext := path.Ext(name)
	s := strings.TrimSuffix(name, ext)
	lower := strings.ToLower(s)
	for _, suffix := range editedSuffixes {
		if strings.HasSuffix(lower, suffix) {
			return s[:len(s)-len(suffix)] + ext
		}
	}
	return name
}

// sidecarFile is the part of a Takeout sidecar the import reads.
type sidecarFile struct {
	Title          string `json:"title"`
	PhotoTakenTime struct {
		// Timestamp is Unix seconds, written as a string.
		Timestamp json.RawMessage `json:"timestamp"`
	} `json:"photoTakenTime"`
}

// readSidecar reads a sidecar's capture date: the zero time when it has none,
// or when it is not a sidecar at all.
func readSidecar(r io.Reader) time.Time {
	var file sidecarFile
	if !decodeBounded(r, &file) {
		return time.Time{}
	}
	raw := strings.Trim(string(file.PhotoTakenTime.Timestamp), `"`)
	seconds, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || seconds == 0 {
		return time.Time{}
	}
	return time.Unix(seconds, 0).UTC()
}

// readAlbumTitle reads an album folder's metadata file for the album's name,
// "" when it gives none.
func readAlbumTitle(r io.Reader) string {
	var file struct {
		Title string `json:"title"`
	}
	if !decodeBounded(r, &file) {
		return ""
	}
	return strings.TrimSpace(file.Title)
}

// decodeBounded decodes at most maxJSONBytes of r into v, and reports whether
// it held a whole JSON value that fit.
func decodeBounded(r io.Reader, v any) bool {
	limited := &io.LimitedReader{R: r, N: maxJSONBytes + 1}
	if err := json.NewDecoder(limited).Decode(v); err != nil {
		return false
	}
	return limited.N > 0
}
