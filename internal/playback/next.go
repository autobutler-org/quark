package playback

import (
	"context"
	"errors"
	"path"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// NextEpisode is the episode that follows a video in its show.
type NextEpisode struct {
	// DeviceSerial is the drive the file is on, empty for the internal one.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the file's files-relative path.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	// Show is the show's title.
	Show string `json:"show"`
	// Season is the episode's season number; 0 is Specials.
	Season int `json:"season"`
	// Number is the episode's number in its season, 0 when its name gives
	// none.
	Number int `json:"number"`
	// Title is the episode title its name gives, empty when it gives none.
	Title string `json:"title,omitempty"`
}

// UpNext is what plays after a video: the next episode of its show, or
// nothing.
type UpNext struct {
	// Next is the next episode, null when the video is not an episode in a
	// TV library, is its show's last, or the next one is not readable.
	Next *NextEpisode `json:"next"`
}

// FindNextEpisode returns the episode after the video at relPath on a drive,
// in the order the theater lists its show: by season and episode number,
// Specials last. The video counts as an episode when a folder above it, at
// the top of the drive or up to two folders down, is a TV library (see
// LibraryKindOf). Only the video's own show is read: its folder under the
// library, walked by name alone, or the library's loose files for a show
// that has no folder. Playback moves from one season to the next but never
// on into Specials. readable reports whether the caller may read a path on
// the drive; an episode they cannot read is skipped. nil when nothing
// follows.
func FindNextEpisode(ctx context.Context, fsys vfs.VFS, serial, relPath string, readable func(string) bool) (*NextEpisode, error) {
	video := accessutil.Canonical(relPath)
	parts := strings.Split(video, "/")
	library := -1
	for i := 0; i < len(parts)-1 && i <= maxLibraryDepth; i++ {
		if strings.HasPrefix(parts[i], ".") {
			return nil, nil
		}
		if kind, ok := LibraryKindOf(parts[i]); ok {
			if kind != LibraryTV {
				return nil, nil
			}
			library = i
			break
		}
	}
	if library < 0 {
		return nil, nil
	}
	root := path.Join(parts[:library+1]...)
	inside := parts[library+1:]
	var files []libraryFile
	var err error
	if len(inside) == 1 {
		files, err = looseLibraryFiles(ctx, fsys, root)
	} else {
		show := inside[0]
		files, err = walkLibrary(ctx, fsys, path.Join(root, show))
		for i := range files {
			files[i].dirs = append([]string{show}, files[i].dirs...)
		}
	}
	if err != nil {
		return nil, err
	}
	shows := groupShows(Library{Kind: LibraryTV, DeviceSerial: serial, RelPath: root}, files, readable, func(relPath string) Video {
		return Video{DeviceSerial: serial, RelPath: relPath, Name: path.Base(relPath)}
	})
	for _, show := range shows {
		for s, season := range show.Seasons {
			for e, episode := range season.Episodes {
				if episode.RelPath != video {
					continue
				}
				var next Episode
				switch {
				case e+1 < len(season.Episodes):
					next = season.Episodes[e+1]
				case s+1 < len(show.Seasons) && show.Seasons[s+1].Number != 0 && len(show.Seasons[s+1].Episodes) > 0:
					season = show.Seasons[s+1]
					next = season.Episodes[0]
				default:
					return nil, nil
				}
				return &NextEpisode{
					DeviceSerial: serial,
					RelPath:      next.RelPath,
					Name:         next.Name,
					Show:         show.Title,
					Season:       season.Number,
					Number:       next.Number,
					Title:        next.Title,
				}, nil
			}
		}
	}
	return nil, nil
}

// looseLibraryFiles is the videos that sit in a library folder itself, not
// in a show's folder, as walkLibrary would list them.
func looseLibraryFiles(ctx context.Context, fsys vfs.VFS, root string) ([]libraryFile, error) {
	entries, err := fsys.List(ctx, root, &vfs.ListFilter{SkipFolderSizes: true})
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	files := []libraryFile{}
	for _, entry := range entries {
		if entry.IsDir || strings.HasPrefix(entry.Name, ".") || !isLibraryFile(entry.Name) {
			continue
		}
		files = append(files, libraryFile{relPath: path.Join(root, entry.Name), name: entry.Name})
	}
	return files, nil
}
