package playback

import (
	"cmp"
	"context"
	"errors"
	"io/fs"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Library is a folder whose name makes it a theater library: "Movies" or
// "TV Shows" at the top of a drive or up to two folders down, so an account's
// home ("users/bob/Movies") and a group's folder count as well as the top.
type Library struct {
	// Kind is what the folder holds.
	Kind LibraryKind `json:"kind"`
	// DeviceSerial is the drive the folder is on, empty for the internal one.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the folder's files-relative path.
	RelPath string `json:"relPath"`
}

// Video is one playable file in the theater with the caller's state for it.
type Video struct {
	// DeviceSerial is the drive the file is on, empty for the internal one.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the file's files-relative path.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	// State is the caller's playback state for the file, zero when they have
	// not started it.
	State State `json:"state"`
}

// Movie is one film title in a Movies library.
type Movie struct {
	Video
	// Title is the film's title, read from its file or folder name.
	Title string `json:"title"`
	// Year is the release year the name gives, 0 when it gives none.
	Year int `json:"year,omitempty"`
	// PosterRelPath is a poster.jpg or folder.jpg in the film's own folder,
	// on the film's drive; empty when there is none and the client draws a
	// frame instead.
	PosterRelPath string `json:"posterRelPath,omitempty"`
}

// Episode is one episode of a show.
type Episode struct {
	Video
	// Number is the episode's number in its season, 0 when its name gives
	// none; those come after the numbered ones, in name order.
	Number int `json:"number"`
	// Title is the episode title its name gives, empty when it gives none.
	Title string `json:"title,omitempty"`
}

// Season is one season of a show, its episodes in order.
type Season struct {
	// Number is the season number; 0 is Specials.
	Number int `json:"number"`
	// PosterRelPath is the season folder's poster, else the show's; empty
	// when neither has one.
	PosterRelPath string `json:"posterRelPath,omitempty"`
	// Episodes are in episode order.
	Episodes []Episode `json:"episodes"`
}

// Show is one show in a TV library.
type Show struct {
	// Title is the show's title, from its folder or its files' names.
	Title string `json:"title"`
	// DeviceSerial is the drive the show is on, empty for the internal one.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the show's folder, or the library folder for a show whose
	// files sit loose in it.
	RelPath string `json:"relPath"`
	// PosterRelPath is a poster.jpg or folder.jpg in the show's folder; empty
	// when there is none.
	PosterRelPath string `json:"posterRelPath,omitempty"`
	// Seasons are in season order, Specials last.
	Seasons []Season `json:"seasons"`
}

// Theater is everything in the caller's theater libraries.
type Theater struct {
	// Libraries are the folders the films and shows came from.
	Libraries []Library `json:"libraries"`
	// Movies are in title order.
	Movies []Movie `json:"movies"`
	// Shows are in title order.
	Shows []Show `json:"shows"`
}

// maxTheaterEntries bounds how many entries one library's walk reads, so a
// folder that happens to be called "Movies" but holds a whole drive cannot
// pin the request.
const maxTheaterEntries = 50000

// stateKey names a video's playback row.
type stateKey struct{ deviceSerial, relPath string }

// TheaterParams is what BuildTheater reads.
type TheaterParams struct {
	// Drives are the attached drives' files namespaces, by serial.
	Drives map[string]vfs.VFS
	// Readable reports whether the caller may read a path on a drive.
	Readable func(deviceSerial, relPath string) bool
	// Queries reads the caller's playback state.
	Queries db.Querier
	// UserID is the caller.
	UserID int64
}

// BuildTheater finds the library folders on every drive, walks them, and
// groups what they hold into films and shows with the caller's playback state
// on each. Nothing here opens a file: names are all it reads.
func BuildTheater(ctx context.Context, params TheaterParams) (Theater, error) {
	rows, err := params.Queries.ListPlaybackStates(ctx, params.UserID)
	if err != nil {
		return Theater{}, err
	}
	states := make(map[stateKey]State, len(rows))
	for _, row := range rows {
		states[stateKey{row.DeviceSerial, row.RelPath}] = State{
			PositionMs: row.PositionMs,
			DurationMs: row.DurationMs,
			Watched:    row.Watched,
			UpdatedAt:  row.UpdatedAt.UTC().Format(time.RFC3339),
		}
	}
	theater := Theater{Libraries: []Library{}, Movies: []Movie{}, Shows: []Show{}}
	serials := make([]string, 0, len(params.Drives))
	for serial := range params.Drives {
		serials = append(serials, serial)
	}
	slices.Sort(serials)
	for _, serial := range serials {
		fsys := params.Drives[serial]
		libraries, err := findLibraries(ctx, fsys, serial, params.Readable)
		if err != nil {
			return Theater{}, err
		}
		for _, library := range libraries {
			files, err := walkLibrary(ctx, fsys, library.RelPath)
			if err != nil {
				return Theater{}, err
			}
			readable := func(relPath string) bool { return params.Readable(serial, relPath) }
			video := func(relPath string) Video {
				return Video{DeviceSerial: serial, RelPath: relPath, Name: path.Base(relPath), State: states[stateKey{serial, relPath}]}
			}
			theater.Libraries = append(theater.Libraries, library)
			if library.Kind == LibraryMovies {
				theater.Movies = append(theater.Movies, groupMovies(library.RelPath, files, readable, video)...)
			} else {
				theater.Shows = append(theater.Shows, groupShows(library, files, readable, video)...)
			}
		}
	}
	slices.SortStableFunc(theater.Movies, func(a, b Movie) int {
		return cmp.Or(compareTitles(a.Title, b.Title), cmp.Compare(a.Year, b.Year))
	})
	slices.SortStableFunc(theater.Shows, func(a, b Show) int { return compareTitles(a.Title, b.Title) })
	return theater, nil
}

// compareTitles orders titles as a shelf does: case ignored, a leading "The"
// or "A" skipped.
func compareTitles(a, b string) int {
	key := func(title string) string {
		lower := strings.ToLower(title)
		for _, article := range []string{"the ", "a ", "an "} {
			if trimmed, ok := strings.CutPrefix(lower, article); ok && trimmed != "" {
				return trimmed
			}
		}
		return lower
	}
	return cmp.Compare(key(a), key(b))
}

// maxLibraryDepth is how many folders down from the top of a drive a library
// can sit: 2 reaches "users/<name>/Movies" and "groups/everyone/TV".
const maxLibraryDepth = 2

// findLibraries lists a drive's top three levels for folders whose name makes
// them a library, the caller can read, and that are not inside another
// library. Hidden folders are skipped.
func findLibraries(ctx context.Context, fsys vfs.VFS, serial string, readable func(string, string) bool) ([]Library, error) {
	libraries := []Library{}
	var visit func(dir string, depth int) error
	visit = func(dir string, depth int) error {
		entries, err := fsys.List(ctx, dir, &vfs.ListFilter{SkipFolderSizes: true})
		if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
			return nil
		}
		if err != nil {
			return err
		}
		for _, entry := range entries {
			// A listed folder's name ends in a slash.
			name := strings.TrimSuffix(entry.Name, "/")
			if !entry.IsDir || strings.HasPrefix(name, ".") {
				continue
			}
			relPath := path.Join(dir, name)
			if storageutil.IsBackupPath(relPath) {
				continue
			}
			if kind, ok := LibraryKindOf(name); ok {
				if readable(serial, relPath) {
					libraries = append(libraries, Library{Kind: kind, DeviceSerial: serial, RelPath: relPath})
				}
				continue
			}
			if depth < maxLibraryDepth {
				if err := visit(relPath, depth+1); err != nil {
					return err
				}
			}
		}
		return nil
	}
	return libraries, visit("", 0)
}

// libraryFile is one video or poster found under a library, as a path
// relative to the library folder split into its folders and its name.
type libraryFile struct {
	// relPath is the file's files-relative path.
	relPath string
	// dirs are the folders between the library and the file.
	dirs []string
	// name is the file's name.
	name string
}

// walkLibrary returns every video and poster file under a library folder,
// skipping hidden entries and the folders that hold extras.
func walkLibrary(ctx context.Context, fsys vfs.VFS, root string) ([]libraryFile, error) {
	files := []libraryFile{}
	seen := 0
	err := vfs.Walk(ctx, fsys, root, func(info vfs.FileInfo) error {
		seen++
		if seen > maxTheaterEntries {
			return fs.SkipAll
		}
		name := strings.TrimSuffix(info.Name, "/")
		if strings.HasPrefix(name, ".") || (info.IsDir && isExtraFolder(name)) {
			if info.IsDir {
				return fs.SkipDir
			}
			return nil
		}
		if info.IsDir {
			return nil
		}
		if !isLibraryFile(name) {
			return nil
		}
		relPath := strings.TrimPrefix(path.Clean("/"+info.Path), "/")
		inside := strings.TrimPrefix(relPath, root+"/")
		dirs := strings.Split(inside, "/")
		files = append(files, libraryFile{relPath: relPath, dirs: dirs[:len(dirs)-1], name: name})
		return nil
	})
	if errors.Is(err, vfs.ErrNotFound) {
		return files, nil
	}
	return files, err
}

// isLibraryFile reports whether a file named name is one a library keeps: a
// poster, or a video that is not a release sample.
func isLibraryFile(name string) bool {
	if _, poster := posterRank(name); poster {
		return true
	}
	return storageutil.DetermineFileTypeFromPath(name) == storageutil.FileTypeVideo && !isSampleVideo(stemOf(name))
}

// postersByFolder picks the preferred poster in each folder, by the folder's
// files-relative path.
func postersByFolder(files []libraryFile, readable func(string) bool) map[string]string {
	best := map[string]string{}
	ranks := map[string]int{}
	for _, file := range files {
		rank, ok := posterRank(file.name)
		if !ok || !readable(file.relPath) {
			continue
		}
		dir := path.Dir(file.relPath)
		if current, seen := ranks[dir]; !seen || rank < current {
			best[dir], ranks[dir] = file.relPath, rank
		}
	}
	return best
}

// groupMovies makes one Movie per title in a Movies library. A title comes
// from the file's name, or from its folder's when the file's gives no year
// and the folder's does ("Heist (2019)/heist-1080p.mkv"). Two files with one
// title and year are one film: the first in path order is the one it plays.
func groupMovies(root string, files []libraryFile, readable func(string) bool, video func(string) Video) []Movie {
	posters := postersByFolder(files, readable)
	type movieKey struct {
		title string
		year  int
	}
	movies := []Movie{}
	seen := map[movieKey]bool{}
	for _, file := range files {
		if _, poster := posterRank(file.name); poster || !readable(file.relPath) {
			continue
		}
		title, year := ParseTitle(stemOf(file.name))
		if len(file.dirs) > 0 && year == 0 {
			if folderTitle, folderYear := ParseTitle(file.dirs[len(file.dirs)-1]); folderYear != 0 {
				title, year = folderTitle, folderYear
			}
		}
		key := movieKey{strings.ToLower(title), year}
		if seen[key] {
			continue
		}
		seen[key] = true
		movie := Movie{Video: video(file.relPath), Title: title, Year: year}
		// A poster in the library folder itself belongs to the library, not
		// to a film that sits loose in it.
		if dir := path.Dir(file.relPath); dir != root {
			movie.PosterRelPath = posters[dir]
		}
		movies = append(movies, movie)
	}
	return movies
}

// groupShows groups a TV library's files into shows, seasons and episodes.
// The first folder under the library is the show; a file loose in the
// library names its show itself ("Show S01E03.mkv"). The season is the one
// the file name gives, else the nearest "Season N" folder, else 1.
func groupShows(library Library, files []libraryFile, readable func(string) bool, video func(string) Video) []Show {
	posters := postersByFolder(files, readable)
	type seasonKey struct {
		show   string
		season int
	}
	shows := map[string]*Show{}
	seasons := map[seasonKey]*Season{}
	var order []string
	for _, file := range files {
		if _, poster := posterRank(file.name); poster || !readable(file.relPath) {
			continue
		}
		seasonFolder, seasonPath := -1, ""
		for i := len(file.dirs) - 1; i >= 1; i-- {
			if n, ok := ParseSeasonFolder(file.dirs[i]); ok {
				seasonFolder = n
				seasonPath = path.Join(append([]string{library.RelPath}, file.dirs[:i+1]...)...)
				break
			}
		}
		ref := ParseEpisode(stemOf(file.name), len(file.dirs) > 0)
		title, showPath := ref.Show, library.RelPath
		if len(file.dirs) > 0 {
			title, _ = ParseTitle(file.dirs[0])
			showPath = path.Join(library.RelPath, file.dirs[0])
		}
		if title == "" {
			title = ref.Title
		}
		key := strings.ToLower(title)
		if _, ok := shows[key]; !ok {
			show := &Show{Title: title, DeviceSerial: library.DeviceSerial, RelPath: showPath, Seasons: []Season{}}
			if showPath != library.RelPath {
				show.PosterRelPath = posters[showPath]
			}
			shows[key] = show
			order = append(order, key)
		}
		number := ref.Season
		if number < 0 {
			number = seasonFolder
		}
		if number < 0 {
			number = 1
		}
		season, ok := seasons[seasonKey{key, number}]
		if !ok {
			season = &Season{Number: number, Episodes: []Episode{}}
			if seasonPath != "" {
				season.PosterRelPath = posters[seasonPath]
			}
			seasons[seasonKey{key, number}] = season
		}
		season.Episodes = append(season.Episodes, Episode{Video: video(file.relPath), Number: ref.Episode, Title: ref.Title})
	}
	for key, season := range seasons {
		slices.SortStableFunc(season.Episodes, func(a, b Episode) int {
			// Unnumbered episodes go after the numbered ones.
			return cmp.Or(zeroLast(a.Number, b.Number), cmp.Compare(a.Name, b.Name))
		})
		if season.PosterRelPath == "" {
			season.PosterRelPath = shows[key.show].PosterRelPath
		}
		shows[key.show].Seasons = append(shows[key.show].Seasons, *season)
	}
	result := make([]Show, 0, len(order))
	for _, key := range order {
		show := shows[key]
		slices.SortFunc(show.Seasons, func(a, b Season) int {
			// Specials (season 0) go last.
			return zeroLast(a.Number, b.Number)
		})
		result = append(result, *show)
	}
	return result
}

// zeroLast orders numbers ascending with 0, the number nothing gave, after
// every other.
func zeroLast(a, b int) int {
	if (a == 0) != (b == 0) {
		if a == 0 {
			return 1
		}
		return -1
	}
	return cmp.Compare(a, b)
}
