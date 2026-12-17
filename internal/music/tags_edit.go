package music

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// maxEditBatch caps how many tracks one tag-update call may rewrite at once.
const maxEditBatch = 500

var (
	// ErrEmptyTargets is returned when an update names neither tracks nor an album.
	ErrEmptyTargets = errors.New("music: at least one track or albumKey is required")
	// ErrTooManyTracks is returned when a batch exceeds maxEditBatch tracks.
	ErrTooManyTracks = errors.New("music: too many tracks in one edit")
	// ErrTrackAccessNotFound is returned when a target track is missing or unreadable.
	ErrTrackAccessNotFound = errors.New("track not found")
	// ErrTrackReadOnly is returned when the caller can read a track but lacks write access.
	ErrTrackReadOnly = errors.New("you do not have permission to change this")
)

// TrackRef identifies one audio file in a tag-edit request.
type TrackRef struct {
	// Serial is the device holding the file, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
}

// TrackTags is the live embedded metadata read directly from an audio file,
// without library fallbacks (such as filename-as-title), plus whether Quark
// supports editing its format.
type TrackTags struct {
	Serial      string `json:"serial"`
	RelPath     string `json:"relPath"`
	Title       string `json:"title"`
	Artist      string `json:"artist"`
	AlbumArtist string `json:"albumArtist"`
	Album       string `json:"album"`
	Genre       string `json:"genre"`
	TrackNo     int    `json:"trackNo"`
	DiscNo      int    `json:"discNo"`
	Year        int    `json:"year"`
	Editable    bool   `json:"editable"`
}

// ReadTrackTagsParams names one audio file whose live tags should be read.
type ReadTrackTagsParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	Serial  string
	RelPath string
}

// ReadTrackTags reads an audio file's embedded tags directly from FS without
// library fallbacks.
func ReadTrackTags(params ReadTrackTagsParams) (TrackTags, error) {
	if !isAudioPath(params.RelPath) {
		return TrackTags{}, ErrNotAudio
	}
	info, err := params.FS.Stat(params.Ctx, params.RelPath)
	if err != nil {
		return TrackTags{}, err
	}
	if info.IsDir {
		return TrackTags{}, ErrNotAudio
	}
	f, err := params.FS.Open(params.Ctx, params.RelPath)
	if err != nil {
		return TrackTags{}, err
	}
	defer func() { _ = f.Close() }()

	res, err := Read(ReadParams{File: f, Size: info.Size})
	if err != nil {
		return TrackTags{}, err
	}
	t := res.Tags
	return TrackTags{
		Serial:      params.Serial,
		RelPath:     params.RelPath,
		Title:       t.Title,
		Artist:      t.Artist,
		AlbumArtist: t.AlbumArtist,
		Album:       t.Album,
		Genre:       t.Genre,
		TrackNo:     t.TrackNo,
		DiscNo:      t.DiscNo,
		Year:        t.Year,
		Editable:    CanWriteTags(params.RelPath),
	}, nil
}

// UpdateTracksTagsParams configures an in-place tag update across one or more
// tracks (either listed explicitly or resolved from AlbumKey).
type UpdateTracksTagsParams struct {
	Ctx          context.Context
	DB           *sql.DB
	Access       accessutil.Access
	VFSRegistry  vfs.Registry
	FileVersions *versions.Store
	EventBus     *eventbus.Bus
	AuthorID     int64
	Tracks       []TrackRef
	AlbumKey     string
	Patch        TagPatch
	// DryRun validates access, parses every target file, and streams each
	// rewritten file to io.Discard without writing to VFS, snapshotting,
	// re-indexing, or publishing events.
	DryRun bool
}

// UpdateTracksTagsResult reports the freshly reindexed tracks after a save.
type UpdateTracksTagsResult struct {
	Updated []Track `json:"updated"`
}

// UpdateTracksTags validates access and container structure for every target
// track before modifying anything, then snapshots each internal-drive file,
// atomically rewrites its tags through VFS, reindexes it synchronously, and
// publishes music_library_changed per affected device.
func UpdateTracksTags(params UpdateTracksTagsParams) (UpdateTracksTagsResult, error) {
	patch, err := params.Patch.Validate()
	if err != nil {
		return UpdateTracksTagsResult{}, err
	}

	targets, err := resolveEditTargets(params)
	if err != nil {
		return UpdateTracksTagsResult{}, err
	}

	// Pre-flight EVERY target before touching ANY file on disk.
	type preparedTarget struct {
		ref  TrackRef
		fsys vfs.VFS
	}
	prepared := make([]preparedTarget, 0, len(targets))
	for _, ref := range targets {
		check := params.Access.Check(ref.Serial, ref.RelPath, accessutil.Write)
		if !check.Readable {
			return UpdateTracksTagsResult{}, ErrTrackAccessNotFound
		}
		if !check.Allowed {
			return UpdateTracksTagsResult{}, ErrTrackReadOnly
		}
		if !isAudioPath(ref.RelPath) {
			return UpdateTracksTagsResult{}, ErrNotAudio
		}
		if !CanWriteTags(ref.RelPath) {
			return UpdateTracksTagsResult{}, ErrWriteUnsupported
		}
		fsys, err := vfs.FilesFS(params.VFSRegistry, ref.Serial)
		if err != nil {
			return UpdateTracksTagsResult{}, err
		}
		if err := preflightRewrite(params.Ctx, fsys, ref.RelPath, patch, params.DryRun); err != nil {
			return UpdateTracksTagsResult{}, err
		}
		prepared = append(prepared, preparedTarget{ref: ref, fsys: fsys})
	}

	if params.DryRun {
		return UpdateTracksTagsResult{Updated: []Track{}}, nil
	}

	updated := make([]Track, 0, len(prepared))
	changedSerials := make(map[string]struct{}, 1)
	for _, target := range prepared {
		if err := rewriteAndCommitOne(params, target.fsys, target.ref, patch); err != nil {
			return UpdateTracksTagsResult{}, err
		}
		changedSerials[target.ref.Serial] = struct{}{}
		if params.DB != nil {
			if _, err := IndexTrack(IndexTrackParams{
				Ctx:     params.Ctx,
				DB:      params.DB,
				FS:      target.fsys,
				Serial:  target.ref.Serial,
				RelPath: target.ref.RelPath,
			}); err != nil {
				return UpdateTracksTagsResult{}, fmt.Errorf("reindex %s: %w", target.ref.RelPath, err)
			}
			row, err := db.New(params.DB).GetMusicTrack(params.Ctx, db.GetMusicTrackParams{
				Serial:  target.ref.Serial,
				RelPath: target.ref.RelPath,
			})
			if err == nil {
				updated = append(updated, trackFromRow(row))
			}
		}
	}

	if params.EventBus != nil {
		for serial := range changedSerials {
			params.EventBus.Publish(eventbus.Event{
				Kind:         eventbus.EventMusicLibraryChanged,
				DeviceSerial: serial,
			})
		}
	}

	return UpdateTracksTagsResult{Updated: updated}, nil
}

func resolveEditTargets(params UpdateTracksTagsParams) ([]TrackRef, error) {
	if params.AlbumKey != "" {
		if params.DB == nil {
			return nil, ErrTrackAccessNotFound
		}
		var out []TrackRef
		for offset := 0; ; {
			page, err := ListTracks(ListTracksParams{
				Ctx:      params.Ctx,
				DB:       params.DB,
				Access:   params.Access,
				AlbumKey: params.AlbumKey,
				Offset:   offset,
				Limit:    MaxLimit,
			})
			if err != nil {
				return nil, err
			}
			for _, tr := range page.Tracks {
				out = append(out, TrackRef{Serial: tr.Serial, RelPath: tr.RelPath})
				if len(out) > maxEditBatch {
					return nil, ErrTooManyTracks
				}
			}
			offset += len(page.Tracks)
			if len(page.Tracks) == 0 || offset >= page.Total {
				break
			}
		}
		if len(out) == 0 {
			return nil, ErrTrackAccessNotFound
		}
		return out, nil
	}

	if len(params.Tracks) == 0 {
		return nil, ErrEmptyTargets
	}
	if len(params.Tracks) > maxEditBatch {
		return nil, ErrTooManyTracks
	}
	seen := make(map[TrackRef]struct{}, len(params.Tracks))
	out := make([]TrackRef, 0, len(params.Tracks))
	for _, t := range params.Tracks {
		rel := accessutil.Canonical(t.RelPath)
		if rel == "" {
			return nil, ErrEmptyTargets
		}
		ref := TrackRef{Serial: t.Serial, RelPath: rel}
		if _, dup := seen[ref]; dup {
			continue
		}
		seen[ref] = struct{}{}
		out = append(out, ref)
	}
	return out, nil
}

func preflightRewrite(ctx context.Context, fsys vfs.VFS, relPath string, patch TagPatch, drain bool) error {
	info, err := fsys.Stat(ctx, relPath)
	if err != nil {
		return err
	}
	if info.IsDir {
		return ErrNotAudio
	}
	f, err := fsys.Open(ctx, relPath)
	if err != nil {
		return err
	}
	defer func() { _ = f.Close() }()

	res, err := RewriteTags(RewriteTagsParams{File: f, Size: info.Size, Patch: patch})
	if err != nil {
		return err
	}
	if drain {
		if _, err := io.Copy(io.Discard, res.Reader); err != nil {
			return err
		}
	}
	return nil
}

func rewriteAndCommitOne(params UpdateTracksTagsParams, fsys vfs.VFS, ref TrackRef, patch TagPatch) error {
	// Snapshot the internal-drive file before replacing it, holding the version
	// store's per-file lock across snapshot + atomic write so a concurrent
	// restore cannot race with the edit.
	if ref.Serial == "" && params.FileVersions != nil {
		before := params.FileVersions.BeforeSave(versions.BeforeSaveParams{
			Ctx:      params.Ctx,
			FS:       fsys,
			AuthorID: params.AuthorID,
			AllFiles: true,
			Force:    true,
		})
		release := before(ref.RelPath)
		defer release()
	}

	info, err := fsys.Stat(params.Ctx, ref.RelPath)
	if err != nil {
		return err
	}
	f, err := fsys.Open(params.Ctx, ref.RelPath)
	if err != nil {
		return err
	}
	defer func() { _ = f.Close() }()

	res, err := RewriteTags(RewriteTagsParams{File: f, Size: info.Size, Patch: patch})
	if err != nil {
		return err
	}
	return fsys.Write(params.Ctx, ref.RelPath, res.Reader, vfs.WriteOptions{})
}
