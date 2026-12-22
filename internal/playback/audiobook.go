package playback

import (
	"context"
	"errors"
	"path"
	"strings"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// AudiobookManifest describes one audiobook ready to play: a single file (such
// as an .m4b) or a one-book-per-folder audiobook of ordered chapter files,
// with unified chapters and cumulative timestamps across all tracks.
type AudiobookManifest struct {
	// RelPath is the book's files-relative path: the folder path for a folder
	// audiobook, or the file path for a single-file audiobook.
	RelPath string `json:"relPath"`
	// DeviceSerial is the drive holding the audiobook; empty for internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// Title is the book's display title.
	Title string `json:"title"`
	// Authors lists the book's authors (album artist / artist tag).
	Authors []string `json:"authors"`
	// IsFolder is true when the audiobook spans multiple files in a folder.
	IsFolder bool `json:"isFolder"`
	// HasCover reports whether the book has embedded or folder cover art.
	HasCover bool `json:"hasCover"`
	// CoverVersion names a cover someone chose (#5229), for the v of its
	// thumbnail's address; absent for the book's own cover.
	CoverVersion string `json:"coverVersion,omitempty"`
	// DurationMs is the total playing time across all tracks in milliseconds.
	DurationMs int64 `json:"durationMs"`
	// Tracks are the playable audio files in deterministic playback order.
	Tracks []AudiobookTrack `json:"tracks"`
	// Chapters are the book's unified chapters in playback order.
	Chapters []AudiobookChapter `json:"chapters"`
}

// AudiobookTrack is one audio file within an [AudiobookManifest].
type AudiobookTrack struct {
	// RelPath is the audio file's files-relative path.
	RelPath string `json:"relPath"`
	// Title is the track's title tag or filename stem.
	Title string `json:"title"`
	// StartMs is where this track begins from the start of the whole book.
	StartMs int64 `json:"startMs"`
	// DurationMs is this track's length in milliseconds, 0 when unknown.
	DurationMs int64 `json:"durationMs"`
}

// AudiobookChapter is one chapter in an [AudiobookManifest], addressing both
// its track-local offset and its cumulative offset in the whole book.
type AudiobookChapter struct {
	// Title is the chapter's display name.
	Title string `json:"title"`
	// TrackIndex is the 0-based index into [AudiobookManifest.Tracks].
	TrackIndex int `json:"trackIndex"`
	// StartMs is where the chapter starts inside Tracks[TrackIndex].
	StartMs int64 `json:"startMs"`
	// BookMs is where the chapter starts from the beginning of the whole book.
	BookMs int64 `json:"bookMs"`
	// DurationMs is the chapter's length in milliseconds, 0 when unknown.
	DurationMs int64 `json:"durationMs"`
}

// BuildAudiobookManifest resolves relPath in fsys into an [AudiobookManifest].
// relPath may name a folder audiobook, a single audio file (such as an .m4b),
// or a chapter file inside a folder audiobook (in which case its parent folder
// audiobook is returned when readable). ok is false when relPath does not name
// a playable audiobook.
func BuildAudiobookManifest(
	ctx context.Context,
	fsys vfs.VFS,
	serial, relPath string,
	readable func(relPath string) bool,
) (AudiobookManifest, bool, error) {
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return AudiobookManifest{}, false, nil
	}
	info, err := fsys.Stat(ctx, relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return AudiobookManifest{}, false, nil
	}
	if err != nil {
		return AudiobookManifest{}, false, err
	}
	if info.IsDir {
		return buildFolderAudiobookManifest(ctx, fsys, serial, relPath, readable)
	}
	if !music.IsAudioPath(relPath) {
		return AudiobookManifest{}, false, nil
	}
	// If the caller opened a non-.m4b chapter file inside a detected audiobook
	// folder, promote it to the enclosing folder audiobook when readable.
	if !audiobookutil.IsM4B(relPath) {
		if parent := audiobookutil.FolderOf(relPath); parent != "" && readable(parent) {
			if manifest, ok, err := buildFolderAudiobookManifest(ctx, fsys, serial, parent, readable); err != nil || ok {
				return manifest, ok, err
			}
		}
	}
	return buildSingleFileAudiobookManifest(ctx, fsys, serial, relPath, info, readable)
}

func buildFolderAudiobookManifest(
	ctx context.Context,
	fsys vfs.VFS,
	serial, dir string,
	readable func(relPath string) bool,
) (AudiobookManifest, bool, error) {
	folder, err := audiobookutil.ClassifyFolder(ctx, fsys, dir, func(c context.Context, fi vfs.FileInfo) string {
		return music.ReadGenre(c, fsys, fi)
	})
	if err != nil || !folder.IsAudiobook {
		return AudiobookManifest{}, false, err
	}
	manifest := AudiobookManifest{
		RelPath:      dir,
		DeviceSerial: serial,
		Title:        path.Base(dir),
		Authors:      []string{},
		IsFolder:     true,
		Tracks:       make([]AudiobookTrack, 0, len(folder.Files)),
		Chapters:     make([]AudiobookChapter, 0, len(folder.Files)),
	}
	var offsetMs int64
	for _, fi := range folder.Files {
		if !readable(fi.Path) {
			continue
		}
		tags := readAudioTagsBestEffort(ctx, fsys, fi)
		if len(manifest.Tracks) == 0 {
			if album := strings.TrimSpace(tags.Album); album != "" {
				manifest.Title = album
			}
			if author := firstNonEmpty(tags.AlbumArtist, tags.Artist); author != "" {
				manifest.Authors = []string{author}
			}
			if tags.Picture != nil {
				manifest.HasCover = true
			}
		}
		trackTitle := firstNonEmpty(tags.Title, stemOf(fi.Name))
		durMs := tags.Duration.Milliseconds()
		if durMs < 0 {
			durMs = 0
		}
		idx := len(manifest.Tracks)
		manifest.Tracks = append(manifest.Tracks, AudiobookTrack{
			RelPath:    fi.Path,
			Title:      clipTitle(trackTitle),
			StartMs:    offsetMs,
			DurationMs: durMs,
		})
		manifest.Chapters = append(manifest.Chapters, AudiobookChapter{
			Title:      clipTitle(trackTitle),
			TrackIndex: idx,
			StartMs:    0,
			BookMs:     offsetMs,
			DurationMs: durMs,
		})
		offsetMs += durMs
	}
	if len(manifest.Tracks) == 0 {
		return AudiobookManifest{}, false, nil
	}
	manifest.DurationMs = offsetMs
	if !manifest.HasCover {
		manifest.HasCover = hasFolderCoverImage(ctx, fsys, dir)
	}
	return manifest, true, nil
}

func buildSingleFileAudiobookManifest(
	ctx context.Context,
	fsys vfs.VFS,
	serial, relPath string,
	fi vfs.FileInfo,
	readable func(relPath string) bool,
) (AudiobookManifest, bool, error) {
	fi.Path = relPath
	tags := readAudioTagsBestEffort(ctx, fsys, fi)
	title := firstNonEmpty(tags.Title, tags.Album, stemOf(path.Base(relPath)))
	authors := []string{}
	if author := firstNonEmpty(tags.AlbumArtist, tags.Artist); author != "" {
		authors = []string{author}
	}
	durMs := tags.Duration.Milliseconds()
	if durMs < 0 {
		durMs = 0
	}
	rawChapters := readFileChaptersBestEffort(ctx, fsys, relPath, fi.Size, readable)
	chapters := make([]AudiobookChapter, 0, len(rawChapters))
	for i, ch := range rawChapters {
		var chDur int64
		if i+1 < len(rawChapters) && rawChapters[i+1].StartMs >= ch.StartMs {
			chDur = rawChapters[i+1].StartMs - ch.StartMs
		} else if durMs > ch.StartMs {
			chDur = durMs - ch.StartMs
		}
		chapters = append(chapters, AudiobookChapter{
			Title:      clipTitle(ch.Title),
			TrackIndex: 0,
			StartMs:    ch.StartMs,
			BookMs:     ch.StartMs,
			DurationMs: chDur,
		})
	}
	return AudiobookManifest{
		RelPath:      relPath,
		DeviceSerial: serial,
		Title:        clipTitle(title),
		Authors:      authors,
		IsFolder:     false,
		HasCover:     tags.Picture != nil,
		DurationMs:   durMs,
		Tracks: []AudiobookTrack{
			{
				RelPath:    relPath,
				Title:      clipTitle(title),
				StartMs:    0,
				DurationMs: durMs,
			},
		},
		Chapters: chapters,
	}, true, nil
}

func readAudioTagsBestEffort(ctx context.Context, fsys vfs.VFS, fi vfs.FileInfo) music.Tags {
	f, err := fsys.Open(ctx, fi.Path)
	if err != nil {
		return music.Tags{}
	}
	defer func() { _ = f.Close() }()
	res, err := music.Read(music.ReadParams{File: f, Size: fi.Size})
	if err != nil {
		return music.Tags{}
	}
	return res.Tags
}

func readFileChaptersBestEffort(ctx context.Context, fsys vfs.VFS, relPath string, size int64, readable func(string) bool) []Chapter {
	dir := audiobookutil.FolderOf(relPath)
	if entries, err := fsys.List(ctx, dir, &vfs.ListFilter{SkipFolderSizes: true}); err == nil {
		if name, format, ok := ChapterSidecar(path.Base(relPath), entries); ok {
			sidecar := path.Join(dir, name)
			if readable(sidecar) {
				if f, err := fsys.Open(ctx, sidecar); err == nil {
					chapters, err := ReadChapters(f, format)
					_ = f.Close()
					if err == nil {
						return chapters
					}
				}
			}
		}
	}
	f, err := fsys.Open(ctx, relPath)
	if err != nil {
		return nil
	}
	defer func() { _ = f.Close() }()
	found, err := music.ReadChapters(music.ReadParams{File: f, Size: size})
	if err != nil {
		return nil
	}
	out := make([]Chapter, 0, len(found))
	for _, ch := range found {
		out = append(out, Chapter{StartMs: ch.StartMs, Title: clipTitle(ch.Title)})
	}
	return out
}

func hasFolderCoverImage(ctx context.Context, fsys vfs.VFS, dir string) bool {
	entries, err := fsys.List(ctx, dir, &vfs.ListFilter{MaxResults: 65, SkipFolderSizes: true})
	if err != nil || len(entries) > 64 {
		return false
	}
	for _, e := range entries {
		if e.IsDir {
			continue
		}
		lower := strings.ToLower(e.Name)
		ext := path.Ext(lower)
		if ext != ".jpg" && ext != ".jpeg" && ext != ".png" {
			continue
		}
		switch strings.TrimSuffix(lower, ext) {
		case "cover", "folder", "front", "album":
			return true
		}
	}
	return false
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if trimmed := strings.TrimSpace(v); trimmed != "" {
			return trimmed
		}
	}
	return ""
}
