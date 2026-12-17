package playback

// cspell:ignore WEBVTT mkvextract ufeff

import (
	"bufio"
	"cmp"
	"encoding/xml"
	"errors"
	"io"
	"path"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// Chapter is one chapter marker of a video: where it starts and what it is
// called.
type Chapter struct {
	// StartMs is where the chapter starts, in milliseconds from the start of
	// the video.
	StartMs int64 `json:"startMs"`
	// Title is the chapter's name, empty when the file gives none.
	Title string `json:"title,omitempty"`
}

// ChapterFormats are the chapter file kinds ChapterSidecar finds, in the
// order one is preferred when a video has more than one: Matroska chapter
// XML (what mkvextract writes), OGM chapter text (CHAPTER01=00:00:00.000
// then CHAPTER01NAME=Intro), and WebVTT chapters.
var ChapterFormats = []string{"xml", "txt", "vtt"}

// maxChapterFileBytes bounds how much of a chapter file is read. A film's
// chapters are a few kilobytes; a file past this is not a chapter file.
const maxChapterFileBytes = 1 << 20

// maxChapters bounds how many chapters one file gives.
const maxChapters = 1000

// maxChapterTitleBytes bounds one chapter's title.
const maxChapterTitleBytes = 256

// maxChapterHours bounds a chapter time, well past any video, so the
// arithmetic never overflows.
const maxChapterHours = 100000

// ErrInvalidChapters is returned for a chapter file that cannot be read as
// its format, or is larger than a chapter file can be.
var ErrInvalidChapters = errors.New("invalid chapter file")

// ChapterSidecar picks the chapter file for the video named videoName out of
// the listing of its folder: "Movie.chapters.xml", "Movie.chapters.txt" or
// "Movie.chapters.vtt" for "Movie.mkv", ignoring case, in the order of
// ChapterFormats. ok is false when there is none.
func ChapterSidecar(videoName string, entries []vfs.FileInfo) (name, format string, ok bool) {
	base := strings.ToLower(strings.TrimSuffix(videoName, path.Ext(videoName))) + ".chapters."
	best := len(ChapterFormats)
	for _, entry := range entries {
		lower := strings.ToLower(entry.Name)
		if entry.IsDir || !strings.HasPrefix(lower, base) {
			continue
		}
		if rank := slices.Index(ChapterFormats, lower[len(base):]); rank >= 0 && rank < best {
			best, name = rank, entry.Name
		}
	}
	if best == len(ChapterFormats) {
		return "", "", false
	}
	return name, ChapterFormats[best], true
}

// isChapterVTT reports whether a .vtt file's tags (the part of its name
// between the video's name and the extension) make it a chapter file rather
// than subtitles, so Sidecars leaves it out.
func isChapterVTT(tags string) bool {
	return strings.EqualFold(tags, "chapters")
}

// ReadChapters reads at most maxChapterFileBytes of a chapter file in format
// (one of ChapterFormats) and returns its chapters in start order. A file
// larger than that, or that is not its format, is ErrInvalidChapters.
func ReadChapters(r io.Reader, format string) ([]Chapter, error) {
	limited := &io.LimitedReader{R: r, N: maxChapterFileBytes + 1}
	var chapters []Chapter
	var err error
	switch format {
	case "xml":
		chapters, err = parseMatroskaChapters(limited)
	case "txt":
		chapters, err = parseOGMChapters(limited)
	case "vtt":
		chapters, err = parseVTTChapters(limited)
	default:
		return nil, ErrInvalidChapters
	}
	if limited.N <= 0 {
		return nil, ErrInvalidChapters
	}
	if err != nil {
		return nil, errors.Join(ErrInvalidChapters, err)
	}
	return finishChapters(chapters)
}

// finishChapters refuses more than maxChapters, clips each title and puts
// the chapters in start order, never nil.
func finishChapters(chapters []Chapter) ([]Chapter, error) {
	if len(chapters) > maxChapters {
		return nil, ErrInvalidChapters
	}
	if chapters == nil {
		chapters = []Chapter{}
	}
	for i := range chapters {
		chapters[i].Title = clipTitle(chapters[i].Title)
	}
	slices.SortStableFunc(chapters, func(a, b Chapter) int { return cmp.Compare(a.StartMs, b.StartMs) })
	return chapters, nil
}

// clipTitle trims a chapter title and cuts it to maxChapterTitleBytes on a
// rune boundary.
func clipTitle(title string) string {
	title = strings.TrimSpace(strings.ToValidUTF8(title, ""))
	if len(title) <= maxChapterTitleBytes {
		return title
	}
	cut := maxChapterTitleBytes
	for cut > 0 && !utf8.RuneStart(title[cut]) {
		cut--
	}
	return strings.TrimSpace(title[:cut])
}

// parseClock reads a chapter time, "HH:MM:SS.fff" or "MM:SS.fff", with up to
// nine fraction digits (Matroska writes nanoseconds) and a comma accepted
// for the dot. Only the first three fraction digits count.
func parseClock(s string) (int64, bool) {
	s = strings.TrimSpace(s)
	whole, fraction, _ := strings.Cut(strings.Replace(s, ",", ".", 1), ".")
	parts := strings.Split(whole, ":")
	if len(parts) < 2 || len(parts) > 3 || len(fraction) > 9 {
		return 0, false
	}
	var fields [3]int64
	for i, part := range parts {
		if part == "" || len(part) > 6 {
			return 0, false
		}
		n, err := strconv.ParseInt(part, 10, 64)
		if err != nil || n < 0 || (i > 0 && n >= 60) {
			return 0, false
		}
		fields[3-len(parts)+i] = n
	}
	if fields[0] > maxChapterHours {
		return 0, false
	}
	ms := int64(0)
	if fraction != "" {
		digits := (fraction + "00")[:3]
		n, err := strconv.ParseInt(digits, 10, 64)
		if err != nil || n < 0 || strings.ContainsFunc(fraction, func(r rune) bool { return r < '0' || r > '9' }) {
			return 0, false
		}
		ms = n
	}
	return ((fields[0]*60+fields[1])*60+fields[2])*1000 + ms, true
}

// newLineScanner scans a chapter file's lines, refusing a line longer than
// maxChapterFileBytes rather than growing past it.
func newLineScanner(r io.Reader) *bufio.Scanner {
	scanner := bufio.NewScanner(r)
	scanner.Buffer(make([]byte, 0, 4096), maxChapterFileBytes+2)
	return scanner
}

// parseOGMChapters reads OGM chapter text: a CHAPTERnn=time line and a
// CHAPTERnnNAME=title line for each chapter, any number of digits in nn.
// Other lines are skipped. A chapter with a name and no time is left out.
func parseOGMChapters(r io.Reader) ([]Chapter, error) {
	type entry struct {
		start   int64
		hasTime bool
		title   string
	}
	entries := map[string]*entry{}
	var order []string
	scanner := newLineScanner(r)
	for scanner.Scan() {
		line := strings.TrimPrefix(strings.TrimSpace(scanner.Text()), "\ufeff")
		key, value, ok := strings.Cut(line, "=")
		upper := strings.ToUpper(strings.TrimSpace(key))
		if !ok || !strings.HasPrefix(upper, "CHAPTER") {
			continue
		}
		id, isName := strings.CutSuffix(upper[len("CHAPTER"):], "NAME")
		if id == "" || strings.ContainsFunc(id, func(r rune) bool { return r < '0' || r > '9' }) {
			continue
		}
		e, seen := entries[id]
		if !seen {
			if len(entries) >= maxChapters {
				return nil, errors.New("too many chapters")
			}
			e = &entry{}
			entries[id] = e
			order = append(order, id)
		}
		if isName {
			e.title = value
			continue
		}
		start, ok := parseClock(value)
		if !ok {
			return nil, errors.New("bad chapter time")
		}
		e.start, e.hasTime = start, true
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	chapters := []Chapter{}
	for _, id := range order {
		if e := entries[id]; e.hasTime {
			chapters = append(chapters, Chapter{StartMs: e.start, Title: e.title})
		}
	}
	return chapters, nil
}

// parseVTTChapters reads a WebVTT chapters file: each cue's start is a
// chapter's start and its text the chapter's title, lines joined by a space.
// Blocks with no timing line (the header, NOTE, STYLE) are skipped.
func parseVTTChapters(r io.Reader) ([]Chapter, error) {
	chapters := []Chapter{}
	scanner := newLineScanner(r)
	var current *Chapter
	var title []string
	flush := func() {
		if current != nil {
			current.Title = strings.Join(title, " ")
			chapters = append(chapters, *current)
		}
		current, title = nil, nil
	}
	for scanner.Scan() {
		line := strings.TrimSpace(strings.TrimPrefix(scanner.Text(), "\ufeff"))
		switch {
		case line == "":
			flush()
		case strings.Contains(line, "-->"):
			flush()
			if len(chapters) >= maxChapters {
				return nil, errors.New("too many chapters")
			}
			start, _, _ := strings.Cut(line, "-->")
			ms, ok := parseClock(start)
			if !ok {
				return nil, errors.New("bad cue time")
			}
			current = &Chapter{StartMs: ms}
		case current != nil:
			title = append(title, line)
		}
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	flush()
	return chapters, nil
}

// matroskaChapters is the part of a Matroska chapter XML file read here:
// each edition's top-level atoms. Nested atoms (sub-chapters) are skipped.
type matroskaChapters struct {
	Editions []struct {
		Hidden  string `xml:"EditionFlagHidden"`
		Default string `xml:"EditionFlagDefault"`
		Atoms   []struct {
			Start    string `xml:"ChapterTimeStart"`
			Hidden   string `xml:"ChapterFlagHidden"`
			Enabled  string `xml:"ChapterFlagEnabled"`
			Displays []struct {
				String string `xml:"ChapterString"`
			} `xml:"ChapterDisplay"`
		} `xml:"ChapterAtom"`
	} `xml:"EditionEntry"`
}

// parseMatroskaChapters reads Matroska chapter XML (<Chapters>, then
// <EditionEntry>, then <ChapterAtom>) and picks its chapters with
// pickMatroskaChapters. A title is the atom's first ChapterString. The
// decoder never fetches an external entity or DTD.
func parseMatroskaChapters(r io.Reader) ([]Chapter, error) {
	var doc matroskaChapters
	decoder := xml.NewDecoder(r)
	decoder.Strict = true
	if err := decoder.Decode(&doc); err != nil {
		return nil, err
	}
	flag := func(s string) bool { return strings.TrimSpace(s) == "1" }
	editions := make([]matroskaEdition, 0, len(doc.Editions))
	for _, e := range doc.Editions {
		edition := matroskaEdition{hidden: flag(e.Hidden), isDefault: flag(e.Default)}
		for _, atom := range e.Atoms {
			start, ok := parseClock(atom.Start)
			a := matroskaAtom{startMs: start, hasStart: ok, hidden: flag(atom.Hidden), enabled: strings.TrimSpace(atom.Enabled) != "0"}
			if len(atom.Displays) > 0 {
				a.title = atom.Displays[0].String
			}
			edition.atoms = append(edition.atoms, a)
		}
		editions = append(editions, edition)
	}
	return pickMatroskaChapters(editions)
}

// matroskaEdition is one EditionEntry of Matroska chapters, from chapter XML
// or from a Matroska file's own Chapters element.
type matroskaEdition struct {
	hidden, isDefault bool
	atoms             []matroskaAtom
}

// matroskaAtom is one top-level ChapterAtom of an edition. hasStart is false
// when its start is missing or cannot be read.
type matroskaAtom struct {
	startMs         int64
	hasStart        bool
	hidden, enabled bool
	title           string
}

// pickMatroskaChapters is the default edition's visible, enabled atoms, else
// the first visible edition's. An atom it keeps with no readable start fails
// the whole list.
func pickMatroskaChapters(editions []matroskaEdition) ([]Chapter, error) {
	edition := -1
	for i, e := range editions {
		if e.hidden {
			continue
		}
		if edition < 0 || e.isDefault {
			edition = i
		}
		if e.isDefault {
			break
		}
	}
	chapters := []Chapter{}
	if edition < 0 {
		return chapters, nil
	}
	for _, atom := range editions[edition].atoms {
		if atom.hidden || !atom.enabled {
			continue
		}
		if !atom.hasStart {
			return nil, errors.New("bad chapter time")
		}
		chapters = append(chapters, Chapter{StartMs: atom.startMs, Title: atom.title})
	}
	return chapters, nil
}
