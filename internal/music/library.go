// Package music owns audio tag parsing, music library indexing/browsing/search, and HTTP routes.
package music

import (
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"io/fs"
	"path"
	"slices"
	"strings"
	"time"
)

// ScannerVersion is stored on every row. Raise it when tag reading or
// filtering improves: a backfill re-reads every row stored under an older
// version. 2 excludes .m4b files and detected audiobook folders (#4932);
// 3 indexes classical metadata tags and track credits (#2995).
const ScannerVersion = 3

// RescanKind is the jobutil kind of a full library scan: every device,
// through BackfillDevice. The server registers its handler; Rescan queues it.
const RescanKind = "music_rescan"

// FileTimeout bounds the work on one file during a backfill.
const FileTimeout = 5 * time.Second

// DefaultLimit is the page a listing or search returns when the caller names
// none.
const DefaultLimit = 50

// MaxLimit is the largest page a listing or search returns.
const MaxLimit = 200

// ErrInvalidSort is returned for a TrackSort that is not one of the named
// ones.
var ErrInvalidSort = errors.New("musicutil: unknown track sort")

// IsAudioPath reports whether a path names a recognized audio file by its
// extension: mp3, aac, flac, ogg, opus, m4a, m4b, wav and wma. Note that .m4b
// audiobooks and detected audiobook folders are excluded from the music library
// by [IndexTrack] and [DeviceScan].
func IsAudioPath(p string) bool {
	return isAudioPath(p)
}

// Track is one song in the library.
type Track struct {
	// ID is the stable identity ID from music_tracks.id.
	ID int64 `json:"id,omitempty"`
	// Serial is the device holding the file, '' for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
	// Title is the tagged title, or the file name without its extension.
	Title string `json:"title"`
	// Artist is the track artist.
	Artist string `json:"artist"`
	// AlbumArtist is the album artist, the track artist when untagged.
	AlbumArtist string `json:"albumArtist"`
	// Album is the album title.
	Album string `json:"album"`
	// AlbumKey identifies the album: album artist, album, device and folder.
	AlbumKey string `json:"albumKey"`
	// Genre is the genre.
	Genre string `json:"genre"`
	// TrackNo is the track number, 0 when untagged.
	TrackNo int `json:"trackNo"`
	// DiscNo is the disc number, 0 when untagged.
	DiscNo int `json:"discNo"`
	// Year is the release year, 0 when untagged.
	Year int `json:"year"`
	// DurationMs is the playing time, 0 when unknown.
	DurationMs int64 `json:"durationMs"`
	// DurationExact is false when DurationMs is a bitrate estimate.
	DurationExact bool `json:"durationExact"`
	// HasCover reports embedded or folder cover art.
	HasCover bool `json:"hasCover"`
	// Composer is the credited composer(s), empty when untagged.
	Composer string `json:"composer,omitempty"`
	// WorkKey is the canonical cross-album work key, empty when untagged.
	WorkKey string `json:"workKey,omitempty"`
	// RecordingKey groups movements of one performance, empty when untagged.
	RecordingKey string `json:"recordingKey,omitempty"`
	// WorkTitle is the work title from WORK or confirmed GROUPING.
	WorkTitle string `json:"workTitle,omitempty"`
	// CatalogNo is an extracted composition catalog number (e.g. "Op. 67", "BWV 1007").
	CatalogNo string `json:"catalogNo,omitempty"`
	// MovementName is the movement name when tagged.
	MovementName string `json:"movementName,omitempty"`
	// MovementNo is the movement number, 0 when untagged.
	MovementNo int `json:"movementNo,omitempty"`
	// MovementTotal is the total number of movements, 0 when untagged.
	MovementTotal int `json:"movementTotal,omitempty"`
	// Conductor is the credited conductor(s), empty when untagged.
	Conductor string `json:"conductor,omitempty"`
	// Ensemble is the credited orchestra/ensemble(s), empty when untagged.
	Ensemble string `json:"ensemble,omitempty"`
	// Soloist is the credited soloist(s), empty when untagged.
	Soloist string `json:"soloist,omitempty"`
}

// Album is a group of tracks sharing an AlbumKey.
type Album struct {
	AlbumKey    string `json:"albumKey"`
	Title       string `json:"title"`
	AlbumArtist string `json:"albumArtist"`
	// Year is the earliest tagged year among the tracks, 0 when none is.
	Year       int   `json:"year"`
	TrackCount int   `json:"trackCount"`
	DurationMs int64 `json:"durationMs"`
	// CoverSerial and CoverPath name the track to ask the thumbnail endpoint
	// for: one with cover art when any has it, otherwise the first.
	CoverSerial string `json:"coverSerial"`
	CoverPath   string `json:"coverPath"`
}

// Artist is an album artist and what the caller can see of their tracks.
type Artist struct {
	Name        string `json:"name"`
	AlbumCount  int    `json:"albumCount"`
	TrackCount  int    `json:"trackCount"`
	CoverSerial string `json:"coverSerial"`
	CoverPath   string `json:"coverPath"`
}

// Genre is a genre and how many visible tracks carry it.
type Genre struct {
	Name       string `json:"name"`
	TrackCount int    `json:"trackCount"`
}

// IndexTrackParams names one file to read into the library.
type IndexTrackParams struct {
	Ctx context.Context
	DB  *sql.DB
	// FS is the device's files namespace.
	FS vfs.VFS
	// Serial is the device's serial, '' for the internal drive.
	Serial  string
	RelPath string
}

// IndexTrackResult says what IndexTrack did.
type IndexTrackResult struct {
	// Indexed is true when a row was written. A path that is not audio, is an
	// audiobook, or lies in the trash or an internal folder, writes none.
	Indexed bool
	// Deleted is true when stale music_tracks rows were removed because the
	// file or its folder was recognized as an audiobook.
	Deleted bool
	// TagsUnreadable is true when the tags were malformed or too large. The
	// row is still written, titled from the file name, so the file stays
	// playable from the library.
	TagsUnreadable bool
}

// IndexTrack reads the file's tags and upserts its row. It always reads: an
// upload event says the file changed, whatever its size and mtime say.
func IndexTrack(params IndexTrackParams) (IndexTrackResult, error) {
	return indexTrack(params)
}

// BackfillDeviceParams names the device to scan.
type BackfillDeviceParams struct {
	Ctx context.Context
	DB  *sql.DB
	// FS is the device's files namespace.
	FS     vfs.VFS
	Serial string
	// Progress, when set, is called after every audio file with the counts
	// so far.
	Progress func(BackfillDeviceResult)
}

// BackfillDeviceResult counts what a pass did.
type BackfillDeviceResult struct {
	// Scanned is the audio files the walk visited.
	Scanned int
	// Indexed is the files read and written.
	Indexed int
	// Unchanged is the files skipped because their row still matched.
	Unchanged int
	// Unreadable is the indexed files whose tags could not be read.
	Unreadable int
	// Failed is the files that could not be read at all.
	Failed int
	// Deleted is the rows dropped because the walk did not see their file.
	Deleted int
}

// BackfillDevice brings a device's rows in step with its files. A file whose
// size, mtime and ScannerVersion match its row is not opened. Rows the walk
// did not see are deleted at the end, but only after a walk that finished: a
// canceled pass, or a device that is not mounted, deletes nothing.
func BackfillDevice(params BackfillDeviceParams) (BackfillDeviceResult, error) {
	return backfillDevice(params)
}

// DeviceScanParams configures an incremental per-device scan fed by an
// external walker (such as the unified file ingestion pipeline).
type DeviceScanParams struct {
	Ctx      context.Context
	DB       *sql.DB
	FS       vfs.VFS
	Serial   string
	Progress func(BackfillDeviceResult)
}

// DeviceScan tracks one device's incremental music scan across entries visited
// by a caller's walk, skipping unchanged tracks and pruning unseen rows when
// [DeviceScan.Finish] runs after a complete walk.
type DeviceScan struct {
	db            *sql.DB
	fsys          vfs.VFS
	serial        string
	progress      func(BackfillDeviceResult)
	unseen        map[string]scanState
	covers        *folderCovers
	audiobookDirs map[string]bool
	result        BackfillDeviceResult
}

// NewDeviceScan preloads the device's existing scan states so Visit can skip
// unchanged audio files without opening them.
func NewDeviceScan(params DeviceScanParams) (*DeviceScan, error) {
	return newDeviceScan(params)
}

// Visit processes one directory or file discovered by the caller's walk.
func (s *DeviceScan) Visit(ctx context.Context, fi vfs.FileInfo) error {
	return s.visit(ctx, fi)
}

// Finish prunes rows for tracks not seen during the walk when completed is
// true, and returns the accumulated counts.
func (s *DeviceScan) Finish(ctx context.Context, completed bool) (BackfillDeviceResult, error) {
	return s.finish(ctx, completed)
}

// DeletePathParams names a deleted file or folder.
type DeletePathParams struct {
	Ctx     context.Context
	DB      *sql.DB
	Serial  string
	RelPath string
}

// DeletePathResult is empty; DeletePath reports only failure.

// DeletePath drops the track at RelPath and every track under it, since a
// folder delete names only the folder.
func DeletePath(params DeletePathParams) error {
	return deletePath(params)
}

// MovePathParams names a move within one device.
type MovePathParams struct {
	Ctx     context.Context
	DB      *sql.DB
	Serial  string
	OldPath string
	NewPath string
}

// MovePathResult counts the rows that moved.
type MovePathResult struct {
	Moved int
}

// MovePath rewrites the path of the track at OldPath and of every track under
// it, and recomputes their album keys, without reading a file. Rows already
// at the destination are replaced. A move between devices is a DeletePath
// on one and an IndexTrack on the other; a rename that changes whether the
// name is audio is the caller's to follow with IndexTrack or DeletePath.
func MovePath(params MovePathParams) (MovePathResult, error) {
	return movePath(params)
}

// DropDeviceParams names a device that went away.
type DropDeviceParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Serial string
}

// DropDeviceResult is empty; DropDevice reports only failure.

// DropDevice deletes every row of a device.
func DropDevice(params DropDeviceParams) error {
	return dropDevice(params)
}

// TrackSort orders a track listing.
type TrackSort string

// The track sorts. The zero value is album order: album artist, album, disc,
// track. Every sort falls back to album order for ties.
const (
	SortAlbumOrder TrackSort = ""
	SortTitle      TrackSort = "title"
	SortArtist     TrackSort = "artist"
	SortAlbum      TrackSort = "album"
	SortYear       TrackSort = "year"
	SortAdded      TrackSort = "added"
)

// ListTracksParams is a page of tracks for one caller.
type ListTracksParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// AlbumKey keeps one album's tracks when set.
	AlbumKey string
	// Artist keeps one album artist's tracks when set, compared without
	// case. It may point at "", the untagged artist.
	Artist *string
	// Genre keeps one genre's tracks when set, compared without case.
	Genre *string
	// WorkKey keeps one work's tracks when set.
	WorkKey string
	// RecordingKey keeps one recording's tracks when set.
	RecordingKey string
	// Composer keeps one composer's tracks when set, compared without case.
	Composer   *string
	Sort       TrackSort
	Descending bool
	Offset     int
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// ListTracksResult is a page and the number of tracks the caller can see.
type ListTracksResult struct {
	Tracks []Track
	Total  int
}

// ListTracks returns a sorted page of the tracks the caller can read.
func ListTracks(params ListTracksParams) (ListTracksResult, error) {
	return listTracks(params)
}

// ListAlbumsParams is a page of albums for one caller.
type ListAlbumsParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// Artist keeps one album artist's albums, and only their tracks in the
	// counts, when set.
	Artist *string
	Offset int
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// ListAlbumsResult is a page and the number of albums the caller can see.
type ListAlbumsResult struct {
	Albums []Album
	Total  int
}

// ListAlbums returns albums ordered by album artist and title. A non-admin
// sees an album only when they can read one of its tracks, and its counts,
// year and cover come from those tracks alone.
func ListAlbums(params ListAlbumsParams) (ListAlbumsResult, error) {
	return listAlbums(params)
}

// ListArtistsParams is a page of album artists for one caller.
type ListArtistsParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	Offset int
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// ListArtistsResult is a page and the number of artists the caller can see.
type ListArtistsResult struct {
	Artists []Artist
	Total   int
}

// ListArtists returns album artists by name, counted over the tracks the
// caller can read.
func ListArtists(params ListArtistsParams) (ListArtistsResult, error) {
	return listArtists(params)
}

// ListGenresParams lists the genres for one caller.
type ListGenresParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
}

// ListGenresResult is every genre the caller can see.
type ListGenresResult struct {
	Genres []Genre
}

// ListGenres returns genres by name, counted over the tracks the caller can
// read.
func ListGenres(params ListGenresParams) (ListGenresResult, error) {
	return listGenres(params)
}

// SearchParams is a tag search for one caller.
type SearchParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// Query is the user's text. Plain words are one phrase; FTS5 syntax such
	// as artist:nina passes through (searchutil.SanitizeQuery).
	Query string
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// SearchResult is one matching track.
type SearchResult struct {
	Track Track `json:"track"`
	// Snippet is the best-matching tag with the matched terms in <b>…</b>.
	// It is tag text from a file: escape it before rendering as HTML.
	Snippet string `json:"snippet"`
}

// SearchResultPage is up to Limit readable matches, best ranked first.
type SearchResultPage struct {
	Results []SearchResult
}

// Search matches the query against title, artist, album artist, album and
// genre with PostgreSQL full-text search, ranked by ts_rank.
func Search(params SearchParams) (SearchResultPage, error) {
	return search(params)
}

// StatusParams asks how the library looks to one caller.
type StatusParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// Jobs is the queue the scans run on. When nil, the result names no scan.
	Jobs *jobutil.Queue
}

// StatusResult lets an empty Music page say "scanning" rather than "no
// music".
type StatusResult struct {
	// TrackCount is how many tracks the caller can read.
	TrackCount int `json:"trackCount"`
	// LastScanAt is when the newest finished scan completed, null when none
	// is on record.
	LastScanAt *time.Time `json:"lastScanAt"`
	// ScanJobID is the scan pending or running now, absent when there is
	// none.
	ScanJobID *int64 `json:"scanJobId,omitempty"`
	// HasClassical is true when the caller can read at least one track with a
	// composer credit or grouped work (#2995).
	HasClassical bool `json:"hasClassical"`
}

// Status counts the caller's tracks and reports the library's scans.
func Status(params StatusParams) (StatusResult, error) {
	return status(params)
}

// RescanParams queues a full scan.
type RescanParams struct {
	Ctx  context.Context
	Jobs *jobutil.Queue
	// UserID is the account asking, 0 for the server itself.
	UserID int64
}

// RescanResult is the queued scan.
type RescanResult struct {
	Job jobutil.Job
}

// Rescan queues a RescanKind job, which reads every changed file on every
// device and drops the rows of files that are gone.
func Rescan(params RescanParams) (RescanResult, error) {
	queued, err := params.Jobs.Enqueue(params.Ctx, jobutil.EnqueueParams{
		Kind: RescanKind, Name: "Scan the music library", Params: struct{}{}, UserID: params.UserID,
	})
	return RescanResult(queued), err
}

// folderCovers remembers the cover found for the last folder looked at, so a
// backfill walking an album lists and hashes its cover.jpg once rather than
// once per track. The walk visits a folder's files together, so one entry is
// enough.
type folderCovers struct {
	folder string
	found  bool
	cover  folderCover
}

// folderCover is a folder image chosen as cover art.
type folderCover struct {
	// name is the image's file name, stored as cover_source "folder:<name>".
	name string
	// key is the hex sha256 of its bytes; "" when no folder image qualifies.
	key string
}

// scanState is a stored row's unchanged-file check.
type scanState struct {
	size, mtime, version int64
}

// albumGroup accumulates one album from the rows a caller can read.
type albumGroup struct {
	album Album
	cover coverPick
}

// artistGroup accumulates one album artist from the rows a caller can read.
type artistGroup struct {
	artist Artist
	albums map[string]struct{}
	cover  coverPick
}

// coverPick is the track whose cover stands for a group: one with cover art
// first, then the lowest path, then the lowest serial. It is the order the
// admin's SQL aggregate uses.
type coverPick struct {
	set      bool
	hasCover bool
	serial   string
	relPath  string
}

// coverBaseNames are the folder images taken as cover art, in preference
// order, matched without case.
var coverBaseNames = []string{"cover", "folder", "front", "album"}

// coverExtensions are the image types a folder cover may have, in preference
// order.
var coverExtensions = []string{".jpg", ".jpeg", ".png"}

func isAudioPath(p string) bool {
	return storageutil.AudioMIMETypeFromExtension(path.Ext(p)) != "application/octet-stream"
}

// indexable reports whether a path is a music-library audio file outside the
// trash, backup runs, a home's computer backup, the version stores, in-flight writes, and single-file
// audiobooks (.m4b or files placed directly in an Audiobooks/Books root).
func indexable(relPath string) bool {
	if !isAudioPath(relPath) || !audiobookutil.IsIndexablePath(relPath) || storageutil.IsComputerBackupPath(relPath) {
		return false
	}
	if audiobookutil.IsSingleFileAudiobook(relPath) {
		return false
	}
	return !audiobookutil.InAudiobookLibraryDir(folderOf(relPath))
}

// folderOf is a path's parent, "" for the device root.
func folderOf(relPath string) string {
	dir := path.Dir(relPath)
	if dir == "." || dir == "/" {
		return ""
	}
	return dir
}

// albumKey identifies an album: album artist and album without case, plus
// the device and folder holding the track, so two "Greatest Hits" by one
// artist in different folders stay apart. Hex of the first 16 bytes of a
// sha256.
func albumKey(serial, relPath, albumArtist, album string) string {
	h := sha256.New()
	for _, part := range []string{strings.ToLower(albumArtist), strings.ToLower(album), serial, folderOf(relPath)} {
		_, _ = io.WriteString(h, part)
		_, _ = h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil)[:16])
}

// titleFromName is a file's name without its extension, an untagged track's
// title.
func titleFromName(relPath string) string {
	name := path.Base(relPath)
	return strings.TrimSuffix(name, path.Ext(name))
}

// coverRank orders a folder image among the cover candidates; ok is false
// for a name that is not one.
func coverRank(name string) (int, bool) {
	lower := strings.ToLower(name)
	ext := path.Ext(lower)
	for b, base := range coverBaseNames {
		for e, want := range coverExtensions {
			if ext == want && strings.TrimSuffix(lower, ext) == base {
				return b*len(coverExtensions) + e, true
			}
		}
	}
	return 0, false
}

func nullInt(n int) sql.NullInt64 {
	return sql.NullInt64{Int64: int64(n), Valid: n > 0}
}

func boolInt(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

// upsertParams builds a row from a file's tags, falling back to its name for
// the title and to the artist for the album artist.
func upsertParams(serial, relPath string, size, mtime int64, tags Tags, cover folderCover) db.UpsertMusicTrackParams {
	title := cmp.Or(strings.TrimSpace(tags.Title), titleFromName(relPath))
	artist := strings.TrimSpace(tags.Artist)
	albumArtist := cmp.Or(strings.TrimSpace(tags.AlbumArtist), artist)
	album := strings.TrimSpace(tags.Album)
	composer := joinStrings(tags.Composers)
	primaryComposer := ""
	if len(tags.Composers) > 0 {
		primaryComposer = tags.Composers[0]
	}
	conductor := joinStrings(tags.Conductors)
	ensemble := joinStrings(tags.Ensembles)
	soloist := joinCreditNames(tags.Soloists)
	workTitle := strings.TrimSpace(tags.Work)
	workKey := computeWorkKey(primaryComposer, workTitle, tags.MBWorkID)
	recordingKey := computeRecordingKey(
		serial, relPath, albumArtist, album, tags.DiscNo,
		workKey, conductor, ensemble, soloist,
	)
	params := db.UpsertMusicTrackParams{
		Serial:         serial,
		RelPath:        relPath,
		Size:           size,
		Mtime:          mtime,
		ScannerVersion: ScannerVersion,
		Title:          title,
		Artist:         artist,
		AlbumArtist:    albumArtist,
		Album:          album,
		AlbumKey:       albumKey(serial, relPath, albumArtist, album),
		Genre:          strings.TrimSpace(tags.Genre),
		TrackNo:        nullInt(tags.TrackNo),
		DiscNo:         nullInt(tags.DiscNo),
		Year:           nullInt(tags.Year),
		DurationMs:     sql.NullInt64{Int64: tags.Duration.Milliseconds(), Valid: tags.Duration > 0},
		DurationExact:  boolInt(tags.DurationExact),
		Composer:       composer,
		ComposerSort:   strings.TrimSpace(tags.ComposerSort),
		WorkTitle:      workTitle,
		WorkKey:        workKey,
		WorkSource:     tags.WorkSource,
		Grouping:       strings.TrimSpace(tags.Grouping),
		MbWorkID:       tags.MBWorkID,
		CatalogNo:      tags.CatalogNo,
		MovementName:   strings.TrimSpace(tags.MovementName),
		MovementNo:     nullInt(tags.MovementNo),
		MovementTotal:  nullInt(tags.MovementTotal),
		RecordingKey:   recordingKey,
		Conductor:      conductor,
		Ensemble:       ensemble,
		Soloist:        soloist,
	}
	switch {
	case tags.Picture != nil:
		params.CoverSource, params.CoverKey = "embedded", tags.Picture.SHA256
	case cover.key != "":
		params.CoverSource, params.CoverKey = "folder:"+cover.name, cover.key
	}
	return params
}

// trackFromRow is the public shape of a stored row.
func trackFromRow(row db.MusicTrack) Track {
	return Track{
		ID:            row.ID,
		Serial:        row.Serial,
		RelPath:       row.RelPath,
		Title:         row.Title,
		Artist:        row.Artist,
		AlbumArtist:   row.AlbumArtist,
		Album:         row.Album,
		AlbumKey:      row.AlbumKey,
		Genre:         row.Genre,
		TrackNo:       int(row.TrackNo.Int64),
		DiscNo:        int(row.DiscNo.Int64),
		Year:          int(row.Year.Int64),
		DurationMs:    row.DurationMs.Int64,
		DurationExact: row.DurationExact != 0,
		HasCover:      row.CoverSource != "",
		Composer:      row.Composer,
		WorkKey:       row.WorkKey,
		RecordingKey:  row.RecordingKey,
		WorkTitle:     row.WorkTitle,
		CatalogNo:     row.CatalogNo,
		MovementName:  row.MovementName,
		MovementNo:    int(row.MovementNo.Int64),
		MovementTotal: int(row.MovementTotal.Int64),
		Conductor:     row.Conductor,
		Ensemble:      row.Ensemble,
		Soloist:       row.Soloist,
	}
}

// clampLimit bounds a caller's page to (0, MaxLimit], DefaultLimit for zero
// or less.
func clampLimit(limit int) int {
	if limit <= 0 {
		return DefaultLimit
	}
	return min(limit, MaxLimit)
}

// pageOf cuts one page out of a whole list.
func pageOf[T any](all []T, offset, limit int) []T {
	offset = min(max(offset, 0), len(all))
	end := min(offset+clampLimit(limit), len(all))
	return all[offset:end]
}

// sqlLower lowercases ASCII letters only, as SQLite's LOWER() does, so a
// non-admin's groups and order match the admin's SQL aggregate.
func sqlLower(s string) string {
	return strings.Map(func(r rune) rune {
		if 'A' <= r && r <= 'Z' {
			return r + ('a' - 'A')
		}
		return r
	}, s)
}

// consider offers a track to a group's cover.
func (c *coverPick) consider(row db.MusicTrack) {
	hasCover := row.CoverSource != ""
	better := !c.set ||
		(hasCover && !c.hasCover) ||
		(hasCover == c.hasCover && (row.RelPath < c.relPath || (row.RelPath == c.relPath && row.Serial < c.serial)))
	if better {
		*c = coverPick{set: true, hasCover: hasCover, serial: row.Serial, relPath: row.RelPath}
	}
}

// ReadGenre returns the genre tag of the audio file fi in fsys, or "" when
// the file cannot be opened or its tags carry no genre. It is safe to pass as
// the genre callback to [audiobookutil.ClassifyFolder].
func ReadGenre(ctx context.Context, fsys vfs.VFS, fi vfs.FileInfo) string {
	f, err := fsys.Open(ctx, fi.Path)
	if err != nil {
		return ""
	}
	res, err := Read(ReadParams{File: f, Size: fi.Size})
	_ = f.Close()
	if err != nil {
		return ""
	}
	return res.Tags.Genre
}

func indexTrack(params IndexTrackParams) (IndexTrackResult, error) {
	relPath := accessutil.Canonical(params.RelPath)
	if !isAudioPath(relPath) || !audiobookutil.IsIndexablePath(relPath) {
		return IndexTrackResult{}, nil
	}
	if !indexable(relPath) {
		// Drop any stale music row if this path is now a single-file audiobook
		// or sits inside an Audiobooks/Books folder or a computer's backup.
		if err := deleteStaleTrack(params.Ctx, params.DB, params.Serial, relPath); err != nil {
			return IndexTrackResult{}, err
		}
		return IndexTrackResult{Deleted: true}, nil
	}
	fi, err := params.FS.Stat(params.Ctx, relPath)
	if err != nil {
		return IndexTrackResult{}, err
	}
	if fi.IsDir {
		return IndexTrackResult{}, nil
	}
	folder := folderOf(relPath)
	if folder != "" {
		info, err := audiobookutil.ClassifyFolder(params.Ctx, params.FS, folder, nil)
		if err != nil {
			return IndexTrackResult{}, err
		}
		if info.IsAudiobook {
			if err := deletePath(DeletePathParams{Ctx: params.Ctx, DB: params.DB, Serial: params.Serial, RelPath: folder}); err != nil {
				return IndexTrackResult{}, err
			}
			return IndexTrackResult{Deleted: true}, nil
		}
	}
	return indexFile(params.Ctx, params.DB, params.FS, params.Serial, relPath, fi, &folderCovers{}, nil)
}

func deleteStaleTrack(ctx context.Context, sqlDB *sql.DB, serial, relPath string) error {
	return db.NewQueries(sqlDB).DeleteMusicTrack(ctx, db.DeleteMusicTrackParams{
		Serial: serial, RelPath: relPath,
	})
}

// indexFile reads one audio file's tags and upserts its row. A tag the
// reader refuses still writes a row, titled from the file name; only a file
// that cannot be opened or read is an error. When the file's genre tags mark
// its folder as an audiobook, the folder's stale music rows are deleted and
// nothing is indexed.
func indexFile(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, relPath string, fi vfs.FileInfo, covers *folderCovers, audiobookDirs map[string]bool) (IndexTrackResult, error) {
	f, err := fsys.Open(ctx, relPath)
	if err != nil {
		return IndexTrackResult{}, err
	}
	read, err := Read(ReadParams{File: f, Size: fi.Size})
	_ = f.Close()
	var result IndexTrackResult
	switch {
	case errors.Is(err, ErrMalformed),
		errors.Is(err, ErrTagTooLarge),
		errors.Is(err, ErrUnsupported):
		result.TagsUnreadable = true
	case err != nil:
		return IndexTrackResult{}, err
	}
	if !result.TagsUnreadable && audiobookutil.IsAudiobookGenre(read.Tags.Genre) {
		folder := folderOf(relPath)
		if folder != "" {
			info, classErr := audiobookutil.ClassifyFolder(ctx, fsys, folder, func(c context.Context, entry vfs.FileInfo) string {
				if entry.Path == relPath {
					return read.Tags.Genre
				}
				return ReadGenre(c, fsys, entry)
			})
			if classErr == nil && info.IsAudiobook {
				if audiobookDirs != nil {
					audiobookDirs[folder] = true
				}
				if err := deletePath(DeletePathParams{Ctx: ctx, DB: sqlDB, Serial: serial, RelPath: folder}); err != nil {
					return IndexTrackResult{}, err
				}
				return IndexTrackResult{Deleted: true}, nil
			}
		}
	}
	var cover folderCover
	if read.Tags.Picture == nil {
		cover = covers.lookup(ctx, fsys, folderOf(relPath))
	}
	params := upsertParams(serial, relPath, fi.Size, fi.ModTime.Unix(), read.Tags, cover)
	err = db.InTx(ctx, sqlDB, func(q db.Querier) error {
		row, err := q.UpsertMusicTrack(ctx, params)
		if err != nil {
			return err
		}
		if err := syncTrackCredits(ctx, q, row.ID, read.Tags); err != nil {
			return err
		}
		if params.Grouping != "" && params.WorkSource != "work" {
			return reconcileAlbumGrouping(ctx, q, params.AlbumKey)
		}
		return nil
	})
	if err != nil {
		return IndexTrackResult{}, err
	}
	result.Indexed = true
	return result, nil
}

// lookup returns the folder's cover image, reading it only when the folder
// differs from the last one asked about.
func (c *folderCovers) lookup(ctx context.Context, fsys vfs.VFS, folder string) folderCover {
	if c.found && c.folder == folder {
		return c.cover
	}
	c.folder, c.found, c.cover = folder, true, findFolderCover(ctx, fsys, folder)
	return c.cover
}

// findFolderCover picks the best-ranked cover image in a folder and hashes
// it. An image above audiotagutil.MaxTagBytes is passed over, and any error
// means no cover: art is never worth failing a track for.
func findFolderCover(ctx context.Context, fsys vfs.VFS, folder string) folderCover {
	entries, err := fsys.List(ctx, folder, nil)
	if err != nil {
		return folderCover{}
	}
	best, bestRank := vfs.FileInfo{}, -1
	for _, entry := range entries {
		if entry.IsDir || entry.Size > MaxTagBytes {
			continue
		}
		if rank, ok := coverRank(entry.Name); ok && (bestRank < 0 || rank < bestRank) {
			best, bestRank = entry, rank
		}
	}
	if bestRank < 0 {
		return folderCover{}
	}
	f, err := fsys.Open(ctx, accessutil.Canonical(folder+"/"+best.Name))
	if err != nil {
		return folderCover{}
	}
	defer func() { _ = f.Close() }()
	h := sha256.New()
	if _, err := io.Copy(h, io.LimitReader(f, MaxTagBytes)); err != nil {
		return folderCover{}
	}
	return folderCover{name: best.Name, key: hex.EncodeToString(h.Sum(nil))}
}

func newDeviceScan(params DeviceScanParams) (*DeviceScan, error) {
	scan := &DeviceScan{
		db:            params.DB,
		fsys:          params.FS,
		serial:        params.Serial,
		progress:      params.Progress,
		unseen:        map[string]scanState{},
		covers:        &folderCovers{},
		audiobookDirs: map[string]bool{},
	}
	if params.FS == nil {
		return scan, nil
	}
	stored, err := db.NewQueries(params.DB).ListMusicTrackScanStates(params.Ctx, params.Serial)
	if err != nil {
		return nil, err
	}
	// unseen starts as every stored row and loses each one the walk reaches.
	scan.unseen = make(map[string]scanState, len(stored))
	for _, row := range stored {
		scan.unseen[row.RelPath] = scanState{size: row.Size, mtime: row.Mtime, version: row.ScannerVersion}
	}
	return scan, nil
}

func (s *DeviceScan) visit(ctx context.Context, fi vfs.FileInfo) error {
	if s.fsys == nil {
		return nil
	}
	relPath := accessutil.Canonical(fi.Path)
	if fi.IsDir {
		// A row at a path that is now a folder is stale. Drop it before
		// the walk reaches what is inside, which keeps its own rows.
		if _, ok := s.unseen[relPath]; ok {
			delete(s.unseen, relPath)
			if err := db.NewQueries(s.db).DeleteMusicTrack(ctx, db.DeleteMusicTrackParams{
				Serial: s.serial, RelPath: relPath,
			}); err != nil {
				return err
			}
			s.result.Deleted++
		}
		return nil
	}
	if !indexable(relPath) {
		return nil
	}
	if s.isAudiobookFolder(ctx, folderOf(relPath)) {
		return nil
	}
	s.result.Scanned++
	state, known := s.unseen[relPath]
	delete(s.unseen, relPath)
	if known && state == (scanState{size: fi.Size, mtime: fi.ModTime.Unix(), version: ScannerVersion}) {
		s.result.Unchanged++
	} else {
		fileCtx, cancel := context.WithTimeout(ctx, FileTimeout)
		indexed, err := indexFile(fileCtx, s.db, s.fsys, s.serial, relPath, fi, s.covers, s.audiobookDirs)
		cancel()
		switch {
		case err != nil:
			s.result.Failed++
		case indexed.Deleted:
			s.result.Deleted++
		case indexed.TagsUnreadable:
			s.result.Indexed++
			s.result.Unreadable++
		case indexed.Indexed:
			s.result.Indexed++
		}
	}
	if s.progress != nil {
		s.progress(s.result)
	}
	return nil
}

// isAudiobookFolder caches path- and filename-based folder classification per
// directory so unchanged music folders never open any audio files during a
// scan. Genre-tagged audiobook folders are detected when indexFile reads a
// changed file and cached in s.audiobookDirs as well.
func (s *DeviceScan) isAudiobookFolder(ctx context.Context, folder string) bool {
	if folder == "" {
		return false
	}
	if isBook, cached := s.audiobookDirs[folder]; cached {
		return isBook
	}
	info, err := audiobookutil.ClassifyFolder(ctx, s.fsys, folder, nil)
	if err != nil {
		return false
	}
	s.audiobookDirs[folder] = info.IsAudiobook
	return info.IsAudiobook
}

func (s *DeviceScan) finish(ctx context.Context, completed bool) (BackfillDeviceResult, error) {
	if !completed || s.fsys == nil {
		return s.result, nil
	}
	q := db.NewQueries(s.db)
	for relPath := range s.unseen {
		if err := q.DeleteMusicTrack(ctx, db.DeleteMusicTrackParams{Serial: s.serial, RelPath: relPath}); err != nil {
			return s.result, err
		}
		s.result.Deleted++
	}
	return s.result, nil
}

func backfillDevice(params BackfillDeviceParams) (BackfillDeviceResult, error) {
	if params.FS == nil {
		return BackfillDeviceResult{}, nil
	}
	scan, err := newDeviceScan(DeviceScanParams(params))
	if err != nil {
		return BackfillDeviceResult{}, err
	}
	walkErr := vfs.Walk(params.Ctx, params.FS, "", func(fi vfs.FileInfo) error {
		if fi.IsDir && storageutil.IsBackupPath(fi.Path) {
			return fs.SkipDir
		}
		return scan.visit(params.Ctx, fi)
	})
	switch {
	case errors.Is(walkErr, vfs.ErrNotFound):
		// A device that is not mounted keeps its rows; DropDevice is how a
		// drive that went away loses them.
		return scan.result, nil
	case walkErr != nil:
		return scan.result, fmt.Errorf("music backfill of serial %q: %w", params.Serial, walkErr)
	}
	return scan.finish(params.Ctx, true)
}

func deletePath(params DeletePathParams) error {
	return db.NewQueries(params.DB).DeleteMusicTracksUnder(params.Ctx, db.DeleteMusicTracksUnderParams{
		Serial:  params.Serial,
		RelPath: accessutil.Canonical(params.RelPath),
	})
}

func movePath(params MovePathParams) (MovePathResult, error) {
	oldPath, newPath := accessutil.Canonical(params.OldPath), accessutil.Canonical(params.NewPath)
	if oldPath == newPath || oldPath == "" || newPath == "" {
		return MovePathResult{}, nil
	}
	if storageutil.IsTrashPath(newPath) || storageutil.IsBackupPath(newPath) ||
		storageutil.IsComputerBackupPath(newPath) ||
		audiobookutil.IsSingleFileAudiobook(newPath) ||
		audiobookutil.InAudiobookLibraryDir(newPath) ||
		audiobookutil.InAudiobookLibraryDir(folderOf(newPath)) {
		return MovePathResult{}, deletePath(DeletePathParams{
			Ctx: params.Ctx, DB: params.DB, Serial: params.Serial, RelPath: oldPath,
		})
	}
	var result MovePathResult
	err := db.InTx(params.Ctx, params.DB, func(q db.Querier) error {
		// The destination now holds the moved file; whatever was indexed
		// there is gone.
		if err := q.DeleteMusicTracksUnder(params.Ctx, db.DeleteMusicTracksUnderParams{Serial: params.Serial, RelPath: newPath}); err != nil {
			return err
		}
		if err := q.MoveMusicTracks(params.Ctx, db.MoveMusicTracksParams{
			Serial: params.Serial, OldRelPath: oldPath, NewRelPath: newPath,
		}); err != nil {
			return err
		}
		// Keep per-user listening history, ratings, and favorites attached to
		// tracks across file/folder moves (#3001).
		if err := q.DeleteMusicPlayHistoryUnder(params.Ctx, db.DeleteMusicPlayHistoryUnderParams{Serial: params.Serial, RelPath: newPath}); err != nil {
			return err
		}
		if err := q.MoveMusicPlayHistory(params.Ctx, db.MoveMusicPlayHistoryParams{
			Serial: params.Serial, OldRelPath: oldPath, NewRelPath: newPath,
		}); err != nil {
			return err
		}
		if err := q.DeleteMusicTrackRatingsUnder(params.Ctx, db.DeleteMusicTrackRatingsUnderParams{Serial: params.Serial, RelPath: newPath}); err != nil {
			return err
		}
		if err := q.MoveMusicTrackRatings(params.Ctx, db.MoveMusicTrackRatingsParams{
			Serial: params.Serial, OldRelPath: oldPath, NewRelPath: newPath,
		}); err != nil {
			return err
		}
		if err := q.DeleteMusicTrackFavoritesUnder(params.Ctx, db.DeleteMusicTrackFavoritesUnderParams{Serial: params.Serial, RelPath: newPath}); err != nil {
			return err
		}
		if err := q.MoveMusicTrackFavorites(params.Ctx, db.MoveMusicTrackFavoritesParams{
			Serial: params.Serial, OldRelPath: oldPath, NewRelPath: newPath,
		}); err != nil {
			return err
		}
		moved, err := q.ListMusicTracksUnder(params.Ctx, db.ListMusicTracksUnderParams{Serial: params.Serial, RelPath: newPath})
		if err != nil {
			return err
		}
		for _, row := range moved {
			newAlbumKey := albumKey(params.Serial, row.RelPath, row.AlbumArtist, row.Album)
			newRecordingKey := computeRecordingKey(
				params.Serial, row.RelPath, row.AlbumArtist, row.Album,
				int(row.DiscNo.Int64), row.WorkKey, row.Conductor, row.Ensemble, row.Soloist,
			)
			if err := q.SetMusicTrackKeys(params.Ctx, db.SetMusicTrackKeysParams{
				ID:           row.ID,
				AlbumKey:     newAlbumKey,
				RecordingKey: newRecordingKey,
			}); err != nil {
				return err
			}
		}
		result.Moved = len(moved)
		return nil
	})
	return result, err
}

func dropDevice(params DropDeviceParams) error {
	return db.NewQueries(params.DB).DeleteMusicTracksBySerial(params.Ctx, params.Serial)
}

// streamBatch is how many rows a non-admin's browse reads at a time, which
// bounds what it holds besides the groups themselves.
const streamBatch = 500

// ponytail: a non-admin's browse reads every row and checks each one, so it
// costs one pass over the library per request. Join on path_access if it
// measures slow, as searchutil.SearchReadable notes for content search.

func listTracks(params ListTracksParams) (ListTracksResult, error) {
	switch params.Sort {
	case SortAlbumOrder, SortTitle, SortArtist, SortAlbum, SortYear, SortAdded:
	default:
		return ListTracksResult{}, ErrInvalidSort
	}
	q := db.NewQueries(params.DB)
	limit, offset := clampLimit(params.Limit), max(params.Offset, 0)
	list := db.ListMusicTracksParams{
		Sort:       string(params.Sort),
		Descending: boolInt(params.Descending),
	}
	list.FilterAlbumKey, list.AlbumKey = boolInt(params.AlbumKey != ""), params.AlbumKey
	if params.Artist != nil {
		list.FilterArtist, list.Artist = 1, *params.Artist
	}
	if params.Genre != nil {
		list.FilterGenre, list.Genre = 1, *params.Genre
	}
	list.FilterWorkKey, list.WorkKey = boolInt(params.WorkKey != ""), params.WorkKey
	list.FilterRecordingKey, list.RecordingKey = boolInt(params.RecordingKey != ""), params.RecordingKey
	if params.Composer != nil {
		list.FilterComposer, list.Composer = 1, *params.Composer
	}

	if params.Access.Principal().IsAdmin {
		list.Limit, list.Offset = int64(limit), int64(offset)
		rows, err := q.ListMusicTracks(params.Ctx, list)
		if err != nil {
			return ListTracksResult{}, err
		}
		total, err := q.CountMusicTracks(params.Ctx, db.CountMusicTracksParams{
			FilterAlbumKey: list.FilterAlbumKey, AlbumKey: list.AlbumKey,
			FilterArtist: list.FilterArtist, Artist: list.Artist,
			FilterGenre: list.FilterGenre, Genre: list.Genre,
			FilterWorkKey: list.FilterWorkKey, WorkKey: list.WorkKey,
			FilterRecordingKey: list.FilterRecordingKey, RecordingKey: list.RecordingKey,
			FilterComposer: list.FilterComposer, Composer: list.Composer,
		})
		if err != nil {
			return ListTracksResult{}, err
		}
		tracks := make([]Track, 0, len(rows))
		for _, row := range rows {
			tracks = append(tracks, trackFromRow(row.MusicTrack))
		}
		return ListTracksResult{Tracks: tracks, Total: int(total)}, nil
	}

	// Walk the sorted matches in batches, counting every readable one for
	// the total and keeping those that fall on the requested page. The
	// capacity is the constant MaxLimit: limit is already clamped to it,
	// and CodeQL does not treat min as a bound on a user-provided size.
	result := ListTracksResult{Tracks: make([]Track, 0, MaxLimit)}
	list.Limit = streamBatch
	for list.Offset = 0; ; list.Offset += streamBatch {
		rows, err := q.ListMusicTracks(params.Ctx, list)
		if err != nil {
			return ListTracksResult{}, err
		}
		for _, row := range rows {
			if !readable(params.Access, row.MusicTrack) {
				continue
			}
			if result.Total >= offset && len(result.Tracks) < limit {
				result.Tracks = append(result.Tracks, trackFromRow(row.MusicTrack))
			}
			result.Total++
		}
		if len(rows) < streamBatch {
			return result, nil
		}
	}
}

func listAlbums(params ListAlbumsParams) (ListAlbumsResult, error) {
	var albums []Album
	if params.Access.Principal().IsAdmin {
		list := db.ListMusicAlbumsParams{}
		if params.Artist != nil {
			list.FilterArtist, list.Artist = 1, *params.Artist
		}
		rows, err := db.NewQueries(params.DB).ListMusicAlbums(params.Ctx, list)
		if err != nil {
			return ListAlbumsResult{}, err
		}
		albums = make([]Album, 0, len(rows))
		for _, row := range rows {
			albums = append(albums, Album{
				AlbumKey: row.AlbumKey, Title: row.Title, AlbumArtist: row.AlbumArtist,
				Year: int(row.Year.Int64), TrackCount: int(row.TrackCount), DurationMs: row.DurationMs,
				CoverSerial: row.CoverSerial, CoverPath: row.CoverPath,
			})
		}
	} else {
		groups := map[string]*albumGroup{}
		err := streamReadable(params.Ctx, params.DB, params.Access, func(row db.MusicTrack) {
			if params.Artist != nil && sqlLower(row.AlbumArtist) != sqlLower(*params.Artist) {
				return
			}
			g, seen := groups[row.AlbumKey]
			if !seen {
				// Rows stream in id order, so the first is the lowest id,
				// the spelling the SQL shows.
				g = &albumGroup{album: Album{AlbumKey: row.AlbumKey, Title: row.Album, AlbumArtist: row.AlbumArtist}}
				groups[row.AlbumKey] = g
			}
			a := &g.album
			if row.Year.Valid && (a.Year == 0 || int(row.Year.Int64) < a.Year) {
				a.Year = int(row.Year.Int64)
			}
			a.TrackCount++
			a.DurationMs += row.DurationMs.Int64
			g.cover.consider(row)
		})
		if err != nil {
			return ListAlbumsResult{}, err
		}
		albums = make([]Album, 0, len(groups))
		for _, g := range groups {
			g.album.CoverSerial, g.album.CoverPath = g.cover.serial, g.cover.relPath
			albums = append(albums, g.album)
		}
		slices.SortFunc(albums, func(a, b Album) int {
			return cmp.Or(
				cmp.Compare(sqlLower(a.AlbumArtist), sqlLower(b.AlbumArtist)),
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	}
	return ListAlbumsResult{Albums: pageOf(albums, params.Offset, params.Limit), Total: len(albums)}, nil
}

func listArtists(params ListArtistsParams) (ListArtistsResult, error) {
	var artists []Artist
	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListMusicArtists(params.Ctx)
		if err != nil {
			return ListArtistsResult{}, err
		}
		artists = make([]Artist, 0, len(rows))
		for _, row := range rows {
			artists = append(artists, Artist{
				Name: row.Name, AlbumCount: int(row.AlbumCount), TrackCount: int(row.TrackCount),
				CoverSerial: row.CoverSerial, CoverPath: row.CoverPath,
			})
		}
	} else {
		groups := map[string]*artistGroup{}
		err := streamReadable(params.Ctx, params.DB, params.Access, func(row db.MusicTrack) {
			key := sqlLower(row.AlbumArtist)
			g, seen := groups[key]
			if !seen {
				g = &artistGroup{artist: Artist{Name: row.AlbumArtist}, albums: map[string]struct{}{}}
				groups[key] = g
			}
			g.artist.TrackCount++
			g.albums[row.AlbumKey] = struct{}{}
			g.cover.consider(row)
		})
		if err != nil {
			return ListArtistsResult{}, err
		}
		artists = make([]Artist, 0, len(groups))
		for _, g := range groups {
			g.artist.AlbumCount = len(g.albums)
			g.artist.CoverSerial, g.artist.CoverPath = g.cover.serial, g.cover.relPath
			artists = append(artists, g.artist)
		}
		slices.SortFunc(artists, func(a, b Artist) int {
			return cmp.Compare(sqlLower(a.Name), sqlLower(b.Name))
		})
	}
	return ListArtistsResult{Artists: pageOf(artists, params.Offset, params.Limit), Total: len(artists)}, nil
}

func listGenres(params ListGenresParams) (ListGenresResult, error) {
	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListMusicGenres(params.Ctx)
		if err != nil {
			return ListGenresResult{}, err
		}
		genres := make([]Genre, 0, len(rows))
		for _, row := range rows {
			genres = append(genres, Genre{Name: row.Name, TrackCount: int(row.TrackCount)})
		}
		return ListGenresResult{Genres: genres}, nil
	}
	groups := map[string]*Genre{}
	err := streamReadable(params.Ctx, params.DB, params.Access, func(row db.MusicTrack) {
		key := sqlLower(row.Genre)
		g, seen := groups[key]
		if !seen {
			g = &Genre{Name: row.Genre}
			groups[key] = g
		}
		g.TrackCount++
	})
	if err != nil {
		return ListGenresResult{}, err
	}
	genres := make([]Genre, 0, len(groups))
	for _, g := range groups {
		genres = append(genres, *g)
	}
	slices.SortFunc(genres, func(a, b Genre) int { return cmp.Compare(sqlLower(a.Name), sqlLower(b.Name)) })
	return ListGenresResult{Genres: genres}, nil
}

// streamReadable hands every row the caller can read to visit, reading the
// table in id order a batch at a time.
func streamReadable(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, visit func(db.MusicTrack)) error {
	q := db.NewQueries(sqlDB)
	var after int64
	for {
		rows, err := q.ListMusicTracksAfter(ctx, db.ListMusicTracksAfterParams{AfterID: after, Limit: streamBatch})
		if err != nil {
			return err
		}
		for _, row := range rows {
			if readable(access, row) {
				visit(row)
			}
		}
		if len(rows) < streamBatch {
			return nil
		}
		after = rows[len(rows)-1].ID
	}
}

// readable reports whether the caller may see a track.
func readable(access accessutil.Access, row db.MusicTrack) bool {
	return access.Check(row.Serial, row.RelPath, accessutil.Read).Readable
}

func search(params SearchParams) (SearchResultPage, error) {
	limit := clampLimit(params.Limit)
	if params.Access.Principal().IsAdmin {
		results, err := searchPage(params.Ctx, params.DB, params.Query, limit, 0)
		return SearchResultPage{Results: results}, err
	}
	page, err := searchutil.ReadablePage(searchutil.ReadablePageParams[SearchResult]{
		Limit: limit,
		Fetch: func(limit, offset int) ([]SearchResult, error) {
			return searchPage(params.Ctx, params.DB, params.Query, limit, offset)
		},
		Readable: func(r SearchResult) bool {
			return params.Access.Check(r.Track.Serial, r.Track.RelPath, accessutil.Read).Readable
		},
	})
	return SearchResultPage(page), err
}

// searchPage returns up to limit matches ranked after the first offset.
func searchPage(ctx context.Context, sqlDB *sql.DB, query string, limit, offset int) ([]SearchResult, error) {
	matches, err := db.SearchMusicTracks(ctx, sqlDB, db.SearchMusicParams{
		Query:  query,
		Limit:  limit,
		Offset: offset,
	})
	if err != nil {
		return nil, err
	}
	results := make([]SearchResult, len(matches))
	for i, m := range matches {
		results[i] = SearchResult{Track: trackFromRow(m.Track), Snippet: m.Snippet}
	}
	return results, nil
}

func status(params StatusParams) (StatusResult, error) {
	// A one-track page still counts every track the caller can read.
	tracks, err := listTracks(ListTracksParams{Ctx: params.Ctx, DB: params.DB, Access: params.Access, Limit: 1})
	if err != nil {
		return StatusResult{}, err
	}
	hasClassical, err := hasClassicalForAccess(params.Ctx, params.DB, params.Access)
	if err != nil {
		return StatusResult{}, err
	}
	result := StatusResult{TrackCount: tracks.Total, HasClassical: hasClassical}
	if params.Jobs == nil {
		return result, nil
	}
	listed, err := params.Jobs.List(params.Ctx, jobutil.ListParams{Kinds: []string{RescanKind}})
	if err != nil {
		return StatusResult{}, err
	}
	// Newest first: the first active job is the scan in progress, and the
	// first completed one the last scan.
	for _, job := range listed.Jobs {
		switch {
		case result.ScanJobID == nil && (job.Status == jobutil.StatusPending || job.Status == jobutil.StatusRunning):
			result.ScanJobID = &job.ID
		case result.LastScanAt == nil && job.Status == jobutil.StatusCompleted:
			result.LastScanAt = job.FinishedAt
		}
	}
	return result, nil
}
