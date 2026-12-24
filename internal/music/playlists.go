package music

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// PlaylistSummary is one entry in a caller's playlist listing.
type PlaylistSummary struct {
	// Name is the playlist's display name (the .m3u8 or .nsp file stem).
	Name string `json:"name"`
	// Kind is "static" for .m3u8 playlists or "smart" for .nsp rule playlists.
	Kind string `json:"kind"`
	// RuleSummary is a plain-English description of a smart playlist's rules,
	// empty for static playlists.
	RuleSummary string `json:"ruleSummary,omitempty"`
	// TrackCount is the total number of entries in a static playlist, including
	// missing tracks (0 for smart playlists, which are evaluated lazily on open).
	TrackCount int `json:"trackCount"`
	// MissingCount is how many entries no longer resolve to a readable audio file.
	MissingCount int `json:"missingCount"`
	// DurationMs is the sum of known track durations in milliseconds.
	DurationMs int64 `json:"durationMs"`
	// CoverSerial and CoverPath name a readable track to ask the thumbnail endpoint for.
	CoverSerial string `json:"coverSerial"`
	CoverPath   string `json:"coverPath"`
	// UpdatedAt is the playlist file's last modification time.
	UpdatedAt time.Time `json:"updatedAt"`
}

// PlaylistTrack is one ordered entry inside a playlist.
type PlaylistTrack struct {
	// Serial is the device holding the track, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the canonical path within the device's files namespace, or
	// RawPath when the entry cannot be resolved inside files.
	RelPath string `json:"relPath"`
	// RawPath is the path line as stored in the .m3u8 file.
	RawPath string `json:"rawPath"`
	// Missing is true when the track file does not exist or is not readable by the caller.
	Missing bool `json:"missing"`
	// Title is the library track's title when available, else #EXTINF title or file stem.
	Title       string `json:"title"`
	Artist      string `json:"artist"`
	AlbumArtist string `json:"albumArtist"`
	Album       string `json:"album"`
	AlbumKey    string `json:"albumKey"`
	Genre       string `json:"genre"`
	DurationMs  int64  `json:"durationMs"`
	HasCover    bool   `json:"hasCover"`
}

// Playlist is one user-owned playlist with its ordered tracks.
type Playlist struct {
	Name         string          `json:"name"`
	TrackCount   int             `json:"trackCount"`
	MissingCount int             `json:"missingCount"`
	DurationMs   int64           `json:"durationMs"`
	UpdatedAt    time.Time       `json:"updatedAt"`
	Tracks       []PlaylistTrack `json:"tracks"`
}

// PlaylistTrackRef identifies a track in create, update, or add requests.
type PlaylistTrackRef struct {
	// Serial is the device holding the track, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the track's path within the device's files namespace (or the
	// preserved raw path of an existing missing entry).
	RelPath string `json:"relPath"`
}

// ListPlaylistsParams lists one account's .m3u8 playlists.
type ListPlaylistsParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Access   accessutil.Access
	Username string
}

// ListPlaylists returns every valid .m3u8 playlist in users/<username>/Playlists,
// sorted case-insensitively by name.
func ListPlaylists(params ListPlaylistsParams) ([]PlaylistSummary, error) {
	if !validUsernameSegment(params.Username) {
		return nil, ErrInvalidPlaylistName
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return nil, err
	}
	dir := PlaylistsDir(params.Username)
	infos, err := files.List(params.Ctx, dir, nil)
	if errors.Is(err, vfs.ErrNotFound) {
		return []PlaylistSummary{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("list playlists: %w", err)
	}

	summaries := make([]PlaylistSummary, 0, len(infos))
	for _, info := range infos {
		if info.IsDir || strings.HasPrefix(info.Name, ".") {
			continue
		}
		if smartName, ok := smartPlaylistNameFromFilename(info.Name); ok {
			spec, err := readSmartPlaylistFile(params.Ctx, files, path.Join(dir, info.Name))
			if err != nil {
				if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, ErrSmartPlaylistTooLarge) || errors.Is(err, ErrInvalidSmartPlaylist) {
					continue
				}
				return nil, err
			}
			summaries = append(summaries, PlaylistSummary{
				Name:        smartName,
				Kind:        PlaylistKindSmart,
				RuleSummary: FormatSmartPlaylistSummary(spec),
				UpdatedAt:   info.ModTime.UTC(),
			})
			continue
		}
		name, ok := playlistNameFromFilename(info.Name)
		if !ok {
			continue
		}
		entries, err := readPlaylistFile(params.Ctx, files, dir, path.Join(dir, info.Name))
		if err != nil {
			// Skip unreadable or oversized user-dropped files rather than breaking the whole list.
			if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, ErrPlaylistTooLarge) || errors.Is(err, ErrTooManyPlaylistEntries) {
				continue
			}
			return nil, err
		}
		resolved, missingCount, durationMs, coverSerial, coverPath := resolvePlaylistEntries(
			params.Ctx, params.DB, params.Registry, params.Access, entries,
		)
		summaries = append(summaries, PlaylistSummary{
			Name:         name,
			Kind:         PlaylistKindStatic,
			TrackCount:   len(resolved),
			MissingCount: missingCount,
			DurationMs:   durationMs,
			CoverSerial:  coverSerial,
			CoverPath:    coverPath,
			UpdatedAt:    info.ModTime.UTC(),
		})
	}
	slices.SortFunc(summaries, func(a, b PlaylistSummary) int {
		return cmp.Or(
			cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)),
			cmp.Compare(a.Name, b.Name),
		)
	})
	return summaries, nil
}

// GetPlaylistParams reads one of the caller's playlists.
type GetPlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Access   accessutil.Access
	Username string
	Name     string
}

// GetPlaylist loads username's playlist named Name and resolves each entry
// against the caller's access and music library, keeping missing entries.
func GetPlaylist(params GetPlaylistParams) (Playlist, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return Playlist{}, err
	}
	filePath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return Playlist{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return Playlist{}, err
	}
	info, err := files.Stat(params.Ctx, filePath)
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		return Playlist{}, ErrPlaylistNotFound
	}
	if err != nil {
		return Playlist{}, fmt.Errorf("stat playlist: %w", err)
	}
	dir := PlaylistsDir(params.Username)
	entries, err := readPlaylistFile(params.Ctx, files, dir, filePath)
	if err != nil {
		return Playlist{}, err
	}
	tracks, missingCount, durationMs, _, _ := resolvePlaylistEntries(
		params.Ctx, params.DB, params.Registry, params.Access, entries,
	)
	return Playlist{
		Name:         cleanName,
		TrackCount:   len(tracks),
		MissingCount: missingCount,
		DurationMs:   durationMs,
		UpdatedAt:    info.ModTime.UTC(),
		Tracks:       tracks,
	}, nil
}

// CreatePlaylistParams creates a new .m3u8 playlist for Username.
type CreatePlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Access   accessutil.Access
	Username string
	Name     string
	Tracks   []PlaylistTrackRef
}

// CreatePlaylist writes a new .m3u8 playlist in users/<username>/Playlists.
func CreatePlaylist(params CreatePlaylistParams) (Playlist, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return Playlist{}, err
	}
	if len(params.Tracks) > MaxPlaylistEntries {
		return Playlist{}, ErrTooManyPlaylistEntries
	}
	filePath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return Playlist{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return Playlist{}, err
	}
	dir := PlaylistsDir(params.Username)
	conflict, err := hasPlaylistConflict(params.Ctx, files, dir, cleanName, "")
	if err != nil {
		return Playlist{}, err
	}
	if conflict {
		return Playlist{}, ErrPlaylistExists
	}
	entries, err := buildNewEntries(params.Ctx, params.DB, params.Access, params.Tracks)
	if err != nil {
		return Playlist{}, err
	}
	if err := files.MkdirAll(params.Ctx, dir); err != nil {
		return Playlist{}, fmt.Errorf("create playlists folder: %w", err)
	}
	if err := writePlaylistFile(params.Ctx, files, dir, filePath, entries, "*"); err != nil {
		if errors.Is(err, vfs.ErrConflict) {
			return Playlist{}, ErrPlaylistExists
		}
		return Playlist{}, err
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: filePath})
	return GetPlaylist(GetPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		Username: params.Username,
		Name:     cleanName,
	})
}

// UpdatePlaylistParams renames a playlist and/or replaces its track order.
type UpdatePlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Access   accessutil.Access
	Username string
	Name     string
	// NewName renames the playlist when non-empty.
	NewName string
	// Tracks replaces the ordered tracks when non-nil.
	Tracks *[]PlaylistTrackRef
}

// UpdatePlaylist renames a playlist and/or rewrites its ordered tracks (used
// for drag-to-reorder and track removal). Existing missing entries stay intact
// when preserved in Tracks.
func UpdatePlaylist(params UpdatePlaylistParams) (Playlist, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return Playlist{}, err
	}
	oldPath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return Playlist{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return Playlist{}, err
	}
	dir := PlaylistsDir(params.Username)
	existing, err := readPlaylistFile(params.Ctx, files, dir, oldPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return Playlist{}, ErrPlaylistNotFound
	}
	if err != nil {
		return Playlist{}, err
	}

	targetName := cleanName
	if strings.TrimSpace(params.NewName) != "" {
		validated, err := ValidatePlaylistName(params.NewName)
		if err != nil {
			return Playlist{}, err
		}
		targetName = validated
	}
	targetPath, err := PlaylistPath(params.Username, targetName)
	if err != nil {
		return Playlist{}, err
	}
	if targetName != cleanName {
		conflict, err := hasPlaylistConflict(params.Ctx, files, dir, targetName, cleanName)
		if err != nil {
			return Playlist{}, err
		}
		if conflict {
			return Playlist{}, ErrPlaylistExists
		}
	}

	var nextEntries []M3U8Entry
	if params.Tracks != nil {
		if len(*params.Tracks) > MaxPlaylistEntries {
			return Playlist{}, ErrTooManyPlaylistEntries
		}
		nextEntries, err = mergeUpdatedEntries(params.Ctx, params.DB, params.Access, existing, *params.Tracks)
		if err != nil {
			return Playlist{}, err
		}
	}

	if targetName != cleanName {
		if err := files.Move(params.Ctx, oldPath, targetPath); err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				return Playlist{}, ErrPlaylistNotFound
			}
			return Playlist{}, fmt.Errorf("rename playlist: %w", err)
		}
		publishPlaylistEvent(params.Bus, eventbus.Event{
			Kind:    eventbus.EventMove,
			Path:    oldPath,
			NewPath: targetPath,
		})
	}

	if params.Tracks != nil {
		if err := writePlaylistFile(params.Ctx, files, dir, targetPath, nextEntries, ""); err != nil {
			return Playlist{}, err
		}
		publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: targetPath})
	}

	return GetPlaylist(GetPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		Username: params.Username,
		Name:     targetName,
	})
}

// AddPlaylistTracksParams appends one or more tracks to a playlist.
type AddPlaylistTracksParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Access   accessutil.Access
	Username string
	Name     string
	Tracks   []PlaylistTrackRef
}

// AddPlaylistTracks appends Tracks to username's playlist named Name.
func AddPlaylistTracks(params AddPlaylistTracksParams) (Playlist, error) {
	if len(params.Tracks) == 0 {
		return Playlist{}, ErrInvalidPlaylistTrack
	}
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return Playlist{}, err
	}
	filePath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return Playlist{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return Playlist{}, err
	}
	dir := PlaylistsDir(params.Username)
	existing, err := readPlaylistFile(params.Ctx, files, dir, filePath)
	if errors.Is(err, vfs.ErrNotFound) {
		return Playlist{}, ErrPlaylistNotFound
	}
	if err != nil {
		return Playlist{}, err
	}
	if len(existing)+len(params.Tracks) > MaxPlaylistEntries {
		return Playlist{}, ErrTooManyPlaylistEntries
	}
	added, err := buildNewEntries(params.Ctx, params.DB, params.Access, params.Tracks)
	if err != nil {
		return Playlist{}, err
	}
	combined := append(existing, added...)
	if err := writePlaylistFile(params.Ctx, files, dir, filePath, combined, ""); err != nil {
		return Playlist{}, err
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: filePath})
	return GetPlaylist(GetPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		Username: params.Username,
		Name:     cleanName,
	})
}

// DeletePlaylistParams removes one of the caller's playlists.
type DeletePlaylistParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Username string
	Name     string
}

// DeletePlaylist deletes users/<username>/Playlists/<Name>.m3u8 without
// touching any audio files.
func DeletePlaylist(params DeletePlaylistParams) error {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return err
	}
	filePath, err := PlaylistPath(params.Username, cleanName)
	if err != nil {
		return err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return err
	}
	if err := files.Delete(params.Ctx, filePath, vfs.DeleteOptions{}); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return ErrPlaylistNotFound
		}
		return fmt.Errorf("delete playlist: %w", err)
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventDelete, Path: filePath})
	return nil
}

// RewritePlaylistsOnMoveParams rewrites matching track paths in every account's
// .m3u8 playlists after a file or folder moves inside Quark.
type RewritePlaylistsOnMoveParams struct {
	Ctx       context.Context
	Registry  vfs.Registry
	OldSerial string
	NewSerial string
	OldPath   string
	NewPath   string
}

// RewritePlaylistsOnMove walks users/*/Playlists/*.m3u8 on the internal drive
// and updates any entry referencing (OldSerial, OldPath) or a file beneath it
// to (NewSerial, NewPath), recomputing relative M3U8 paths. Returns how many
// playlist files were updated.
func RewritePlaylistsOnMove(params RewritePlaylistsOnMoveParams) (int, error) {
	oldPath := accessutil.Canonical(params.OldPath)
	newPath := accessutil.Canonical(params.NewPath)
	if oldPath == "" || newPath == "" {
		return 0, nil
	}
	if params.OldSerial == params.NewSerial && oldPath == newPath {
		return 0, nil
	}
	if storageutil.IsTrashPath(newPath) || storageutil.IsBackupPath(newPath) {
		return 0, nil
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return 0, nil
	}
	users, err := files.List(params.Ctx, authutil.UsersDirName, nil)
	if errors.Is(err, vfs.ErrNotFound) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("list users for playlist rewrite: %w", err)
	}

	prefix := oldPath + "/"
	rewritten := 0
	for _, userDir := range users {
		username := strings.TrimSuffix(userDir.Name, "/")
		if !userDir.IsDir || !validUsernameSegment(username) {
			continue
		}
		dir := PlaylistsDir(username)
		entriesInfo, err := files.List(params.Ctx, dir, nil)
		if errors.Is(err, vfs.ErrNotFound) {
			continue
		}
		if err != nil {
			return rewritten, fmt.Errorf("list %s: %w", dir, err)
		}
		for _, info := range entriesInfo {
			if info.IsDir || strings.HasPrefix(info.Name, ".") {
				continue
			}
			if _, ok := playlistNameFromFilename(info.Name); !ok {
				continue
			}
			filePath := path.Join(dir, info.Name)
			entries, err := readPlaylistFile(params.Ctx, files, dir, filePath)
			if err != nil {
				continue
			}
			changed := false
			for i := range entries {
				e := &entries[i]
				if e.RelPath == "" || e.Serial != params.OldSerial {
					continue
				}
				if e.RelPath == oldPath {
					e.Serial = params.NewSerial
					e.RelPath = newPath
					changed = true
				} else if strings.HasPrefix(e.RelPath, prefix) {
					e.Serial = params.NewSerial
					e.RelPath = newPath + e.RelPath[len(oldPath):]
					changed = true
				}
			}
			if !changed {
				continue
			}
			if err := writePlaylistFile(params.Ctx, files, dir, filePath, entries, ""); err != nil {
				return rewritten, err
			}
			rewritten++
		}
	}
	return rewritten, nil
}

func playlistNameFromFilename(filename string) (string, bool) {
	if !strings.HasSuffix(strings.ToLower(filename), PlaylistExtension) {
		return "", false
	}
	name := filename[:len(filename)-len(PlaylistExtension)]
	if _, err := ValidatePlaylistName(name); err != nil {
		return "", false
	}
	return name, true
}

func hasPlaylistConflict(ctx context.Context, files vfs.VFS, dir, targetName, exceptName string) (bool, error) {
	infos, err := files.List(ctx, dir, nil)
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("list playlists: %w", err)
	}
	for _, info := range infos {
		if info.IsDir || strings.HasPrefix(info.Name, ".") {
			continue
		}
		existing, ok := playlistNameFromFilename(info.Name)
		if !ok {
			existing, ok = smartPlaylistNameFromFilename(info.Name)
		}
		if !ok {
			continue
		}
		if exceptName != "" && existing == exceptName {
			continue
		}
		if strings.EqualFold(existing, targetName) {
			return true, nil
		}
	}
	return false, nil
}

func readPlaylistFile(ctx context.Context, files vfs.VFS, playlistDir, filePath string) ([]M3U8Entry, error) {
	f, err := files.Open(ctx, filePath)
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	return ParseM3U8(f, playlistDir)
}

func writePlaylistFile(ctx context.Context, files vfs.VFS, playlistDir, filePath string, entries []M3U8Entry, ifNoneMatch string) error {
	var buf bytes.Buffer
	if err := FormatM3U8(&buf, playlistDir, entries); err != nil {
		return err
	}
	if buf.Len() > MaxPlaylistBytes {
		return ErrPlaylistTooLarge
	}
	return files.Write(ctx, filePath, bytes.NewReader(buf.Bytes()), vfs.WriteOptions{
		ContentType:  M3U8ContentType,
		IfNoneMatch:  ifNoneMatch,
		ExpectedSize: int64(buf.Len()),
	})
}

func publishPlaylistEvent(bus *eventbus.Bus, evt eventbus.Event) {
	if bus != nil {
		bus.Publish(evt)
	}
}

type trackKey struct {
	serial  string
	relPath string
}

func buildNewEntries(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, refs []PlaylistTrackRef) ([]M3U8Entry, error) {
	entries := make([]M3U8Entry, 0, len(refs))
	for _, ref := range refs {
		entry, err := entryForNewTrack(ctx, sqlDB, access, ref)
		if err != nil {
			return nil, err
		}
		entries = append(entries, entry)
	}
	return entries, nil
}

func mergeUpdatedEntries(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, existing []M3U8Entry, refs []PlaylistTrackRef) ([]M3U8Entry, error) {
	byCanonical := make(map[trackKey]M3U8Entry, len(existing))
	byRaw := make(map[string]M3U8Entry, len(existing))
	for _, e := range existing {
		if e.RelPath != "" {
			key := trackKey{serial: e.Serial, relPath: e.RelPath}
			if _, ok := byCanonical[key]; !ok {
				byCanonical[key] = e
			}
		}
		if e.RawPath != "" {
			if _, ok := byRaw[e.RawPath]; !ok {
				byRaw[e.RawPath] = e
			}
		}
	}

	out := make([]M3U8Entry, 0, len(refs))
	for _, ref := range refs {
		canonical := accessutil.Canonical(ref.RelPath)
		if canonical != "" {
			if prev, ok := byCanonical[trackKey{serial: ref.Serial, relPath: canonical}]; ok {
				if access.Check(ref.Serial, canonical, accessutil.Read).Allowed {
					out = append(out, enrichEntryFromDB(ctx, sqlDB, prev))
				} else {
					out = append(out, prev)
				}
				continue
			}
		}
		if ref.Serial == "" {
			if prev, ok := byRaw[ref.RelPath]; ok {
				out = append(out, prev)
				continue
			}
		}
		entry, err := entryForNewTrack(ctx, sqlDB, access, ref)
		if err != nil {
			return nil, err
		}
		out = append(out, entry)
	}
	return out, nil
}

func entryForNewTrack(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, ref PlaylistTrackRef) (M3U8Entry, error) {
	relPath := accessutil.Canonical(ref.RelPath)
	if relPath == "" {
		return M3U8Entry{}, ErrInvalidPlaylistTrack
	}
	if !access.Check(ref.Serial, relPath, accessutil.Read).Allowed {
		return M3U8Entry{}, errTrackNotFound
	}
	entry := M3U8Entry{
		Serial:      ref.Serial,
		RelPath:     relPath,
		DurationSec: -1,
	}
	entry.Title = fallbackTitle(entry)
	return enrichEntryFromDB(ctx, sqlDB, entry), nil
}

func enrichEntryFromDB(ctx context.Context, sqlDB *sql.DB, entry M3U8Entry) M3U8Entry {
	if sqlDB == nil || entry.RelPath == "" {
		return entry
	}
	row, err := db.NewQueries(sqlDB).GetMusicTrack(ctx, db.GetMusicTrackParams{
		Serial:  entry.Serial,
		RelPath: entry.RelPath,
	})
	if err != nil {
		return entry
	}
	tr := trackFromRow(row)
	if t := extInfTitle(tr.Artist, tr.Title); t != "" {
		entry.Title = t
	}
	if tr.DurationMs > 0 {
		entry.DurationSec = int(math.Round(float64(tr.DurationMs) / 1000.0))
	}
	return entry
}

func resolvePlaylistEntries(
	ctx context.Context,
	sqlDB *sql.DB,
	registry vfs.Registry,
	access accessutil.Access,
	entries []M3U8Entry,
) (tracks []PlaylistTrack, missingCount int, durationMs int64, coverSerial, coverPath string) {
	tracks = make([]PlaylistTrack, 0, len(entries))
	fsCache := make(map[string]vfs.VFS)
	var queries db.Querier
	if sqlDB != nil {
		queries = db.NewQueries(sqlDB)
	}

	firstPlayableSerial := ""
	firstPlayablePath := ""

	for _, entry := range entries {
		pt := resolveOnePlaylistEntry(ctx, queries, registry, fsCache, access, entry)
		tracks = append(tracks, pt)
		if pt.DurationMs > 0 {
			durationMs += pt.DurationMs
		}
		if pt.Missing {
			missingCount++
			continue
		}
		if firstPlayablePath == "" {
			firstPlayableSerial = pt.Serial
			firstPlayablePath = pt.RelPath
		}
		if coverPath == "" && pt.HasCover {
			coverSerial = pt.Serial
			coverPath = pt.RelPath
		}
	}
	if coverPath == "" {
		coverSerial = firstPlayableSerial
		coverPath = firstPlayablePath
	}
	return tracks, missingCount, durationMs, coverSerial, coverPath
}

func resolveOnePlaylistEntry(
	ctx context.Context,
	queries db.Querier,
	registry vfs.Registry,
	fsCache map[string]vfs.VFS,
	access accessutil.Access,
	entry M3U8Entry,
) PlaylistTrack {
	missingTrack := func() PlaylistTrack {
		title := entry.Title
		if title == "" {
			title = fallbackTitle(entry)
		}
		rel := entry.RelPath
		if rel == "" {
			rel = entry.RawPath
		}
		var dur int64
		if entry.DurationSec > 0 {
			dur = int64(entry.DurationSec) * 1000
		}
		return PlaylistTrack{
			Serial:     entry.Serial,
			RelPath:    rel,
			RawPath:    entry.RawPath,
			Missing:    true,
			Title:      title,
			DurationMs: dur,
		}
	}

	if entry.RelPath == "" {
		return missingTrack()
	}
	if !access.Check(entry.Serial, entry.RelPath, accessutil.Read).Allowed {
		return missingTrack()
	}

	fsys, cached := fsCache[entry.Serial]
	if !cached {
		var err error
		fsys, err = vfs.FilesFS(registry, entry.Serial)
		if err != nil {
			fsys = nil
		}
		fsCache[entry.Serial] = fsys
	}
	if fsys == nil {
		return missingTrack()
	}
	info, err := fsys.Stat(ctx, entry.RelPath)
	if err != nil || info.IsDir {
		return missingTrack()
	}

	if queries != nil {
		row, err := queries.GetMusicTrack(ctx, db.GetMusicTrackParams{
			Serial:  entry.Serial,
			RelPath: entry.RelPath,
		})
		if err == nil {
			tr := trackFromRow(row)
			return PlaylistTrack{
				Serial:      tr.Serial,
				RelPath:     tr.RelPath,
				RawPath:     entry.RawPath,
				Missing:     false,
				Title:       tr.Title,
				Artist:      tr.Artist,
				AlbumArtist: tr.AlbumArtist,
				Album:       tr.Album,
				AlbumKey:    tr.AlbumKey,
				Genre:       tr.Genre,
				DurationMs:  tr.DurationMs,
				HasCover:    tr.HasCover,
			}
		}
	}

	// File exists and is readable, even if the indexer has not scanned it yet.
	title := entry.Title
	if title == "" {
		title = fallbackTitle(entry)
	}
	var dur int64
	if entry.DurationSec > 0 {
		dur = int64(entry.DurationSec) * 1000
	}
	return PlaylistTrack{
		Serial:     entry.Serial,
		RelPath:    entry.RelPath,
		RawPath:    entry.RawPath,
		Missing:    false,
		Title:      title,
		DurationMs: dur,
	}
}
