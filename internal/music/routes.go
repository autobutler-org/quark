package music

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"sync"
)

// Deps holds the dependencies used by the music router.
type Deps struct {
	Database *db.DatabaseSqlc
	JobQueue *jobutil.Queue
	Storage  *storageutil.StorageService
	// NowPlaying holds what each account is playing, for its photo frame
	// (#4720). The thumbnail router reads the same store.
	NowPlaying *NowPlayingStore
	// EventBus carries a photo frame's play/pause and next to the account's
	// player (#4730).
	EventBus *eventbus.Bus
	// VFSRegistry opens a track and the lyrics files beside it.
	VFSRegistry vfs.Registry
	// FileVersions snapshots an internal-drive audio file before rewriting its
	// embedded tags (#4370), and a lyrics file before replacing it.
	FileVersions *versions.Store
	// Background tracks the cleanup that follows trashing a lyrics file, so
	// shutdown waits for it; nil runs it untracked.
	Background *sync.WaitGroup
}

// AdminDeps holds the dependencies used by the admin music router.
type AdminDeps struct {
	JobQueue *jobutil.Queue
}

func NewRouter(deps Deps) serverutil.Router {
	if deps.NowPlaying == nil {
		deps.NowPlaying = NewNowPlayingStore()
	}
	if deps.EventBus == nil {
		deps.EventBus = eventbus.New()
	}
	if deps.FileVersions == nil {
		deps.FileVersions = versions.NewStore(versions.NewStoreParams{})
	}
	return &router{deps: deps}
}

// NewAdminRouter returns the route that queues a full library scan. Mount it
// behind middleware.RequireAdmin: a scan reads every device.
func NewAdminRouter(deps AdminDeps) serverutil.Router {
	return &adminRouter{deps: deps}
}

// TracksResponse is a page of tracks and how many the caller can see.
type TracksResponse struct {
	Tracks []Track `json:"tracks"`
	Total  int     `json:"total"`
}

// AlbumsResponse is a page of albums and how many the caller can see.
type AlbumsResponse struct {
	Albums []Album `json:"albums"`
	Total  int     `json:"total"`
}

// ArtistsResponse is a page of album artists and how many the caller can see.
type ArtistsResponse struct {
	Artists []Artist `json:"artists"`
	Total   int      `json:"total"`
}

// GenresResponse is every genre the caller can see.
type GenresResponse struct {
	Genres []Genre `json:"genres"`
}

// NowPlayingResponse is what the caller is playing, Playing null when nothing.
type NowPlayingResponse struct {
	Playing *NowPlaying `json:"playing"`
}

// nowPlayingRequest is a player's report of the track it has open.
type nowPlayingRequest struct {
	// Serial is the device holding the file, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
	// PositionMs is where playback is.
	PositionMs int64 `json:"positionMs"`
	// DurationMs is the playing time, 0 when the player does not know it.
	DurationMs int64 `json:"durationMs"`
	// Paused is true when the player is paused.
	Paused bool `json:"paused"`
}

// nowPlayingCommandRequest is a command for the caller's player and the track
// it is for.
type nowPlayingCommandRequest struct {
	// Action is toggle (play or pause) or next.
	Action string `json:"action" enum:"toggle,next"`
	// Serial is the device holding the track, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the track the caller sees playing.
	RelPath string `json:"relPath"`
}

// LyricsResponse is a track's lyrics, Lyrics null when it has none, plus
// whether the caller may edit lyrics for the track and whether the file's
// format supports embedding lyrics in its tags.
type LyricsResponse struct {
	Lyrics   *Lyrics `json:"lyrics"`
	Editable bool    `json:"editable"`
	CanEmbed bool    `json:"canEmbed"`
}

// GainResponse is a track's ReplayGain values, Gain null when its tags carry
// none.
type GainResponse struct {
	Gain *Gain `json:"gain"`
}

// SearchResponse is the readable matches, best ranked first.
type SearchResponse struct {
	Results []SearchResult `json:"results"`
}

// recordPlayRequest is a player's report that a track crossed its play threshold.
type recordPlayRequest struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// HistoryResponse is the caller's play history listing.
type HistoryResponse struct {
	Tracks []HistoryEntry `json:"tracks"`
}

// PlaylistsResponse is the caller's own music playlists.
type PlaylistsResponse struct {
	Playlists []PlaylistSummary `json:"playlists"`
}

// createPlaylistRequest creates one of the caller's .m3u8 playlists.
type createPlaylistRequest struct {
	Name   string             `json:"name"`
	Tracks []PlaylistTrackRef `json:"tracks,omitempty"`
}

// updatePlaylistRequest renames a playlist and/or replaces its track order.
type updatePlaylistRequest struct {
	NewName string              `json:"newName,omitempty"`
	Tracks  *[]PlaylistTrackRef `json:"tracks,omitempty"`
}

// addPlaylistTracksRequest appends tracks to an existing playlist.
type addPlaylistTracksRequest struct {
	Tracks []PlaylistTrackRef `json:"tracks"`
}

// updateTagsRequest edits embedded audio tags on one or more tracks, or every
// track in an album. Omitted fields are left untouched; empty string or 0
// clears that field.
type updateTagsRequest struct {
	Tracks      []TrackRef `json:"tracks,omitempty"`
	AlbumKey    string     `json:"albumKey,omitempty"`
	Title       *string    `json:"title,omitempty"`
	Artist      *string    `json:"artist,omitempty"`
	AlbumArtist *string    `json:"albumArtist,omitempty"`
	Album       *string    `json:"album,omitempty"`
	Genre       *string    `json:"genre,omitempty"`
	TrackNo     *int       `json:"trackNo,omitempty"`
	DiscNo      *int       `json:"discNo,omitempty"`
	Year        *int       `json:"year,omitempty"`
}

// UpdateTagsResponse is the tracks whose embedded tags were written and
// reindexed.
type UpdateTagsResponse struct {
	Updated []Track `json:"updated"`
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /music/albums": {
		Summary:     "List music albums",
		Description: "Returns a page of albums ordered by album artist and title, and how many there are. An album is listed when the caller can read one of its tracks, and its counts, year and cover come from those tracks alone. coverSerial and coverPath name the track to ask the thumbnail endpoint for.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "artist", In: "query", Description: "Keep one album artist's albums, compared without case; empty names the untagged artist"},
			{Name: "offset", In: "query", Type: "integer", Description: "Albums to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: AlbumsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/artists": {
		Summary:     "List music artists",
		Description: "Returns a page of album artists by name, and how many there are, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "offset", In: "query", Type: "integer", Description: "Artists to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: ArtistsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/genres": {
		Summary:     "List music genres",
		Description: "Returns every genre by name, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Response:    GenresResponse{},
		Errors:      []int{500},
	},
	"GET /music/history": {
		Summary:     "List the caller's music play history",
		Description: "Returns the caller's played tracks ordered most recent first or most played first. Tracks the caller can no longer read, or that are no longer indexed, are omitted.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "sort", In: "query", Description: "Sort order; recent when absent", Enum: []string{"recent", "most"}},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: HistoryResponse{},
		Errors:   []int{400, 401, 500},
	},
	"POST /music/plays": {
		Summary:         "Record a track play",
		Description:     "Increments the caller's play count and updates lastPlayedAt for a track. A client sends this once per play when playback crosses its threshold. Needs read access on the track.",
		Tags:            []string{"music"},
		Request:         recordPlayRequest{},
		RequestRequired: true,
		RequestDesc:     "The device serial and file path of the played track",
		ResponseStatus:  http.StatusNoContent,
		Errors:          []int{400, 401, 404, 500},
	},
	"GET /music/lyrics": {
		Summary:     "Get a track's lyrics",
		Description: "Returns the lyrics of an audio file, read from the Quark alone and never looked up online: a .lrc file beside it with the same name, then its own tags (ID3 synced or unsynced lyrics frames, a Vorbis LYRICS comment, an MP4 lyrics atom, WAV embedded ID3 tags, or WMA lyrics descriptors), then a .txt file beside it. Timed LRC lines and synced lyrics frames come back synced, each with the millisecond it starts at. A sidecar above 256 KiB is passed over. lyrics is null when the file has none. editable reports whether the caller has write access on the track, and canEmbed reports whether the file's format supports writing embedded tags too. Needs read access on the file, and on a sidecar for it to be read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "The audio file's path within the device's files namespace"},
			{Name: "serial", In: "query", Description: "The device holding the file; the internal drive when absent"},
		},
		Response: LyricsResponse{},
		Errors:   []int{400, 404, 500},
	},
	"GET /music/gain": {
		Summary:     "Get a track's ReplayGain values",
		Description: "Returns the loudness leveling an audio file's own tags carry, for a player to even out volume between tracks: the ReplayGain track and album gains and peaks in Vorbis comments, ID3 user text frames or MP4 freeform atoms, and the Opus R128 track and album gains converted to the ReplayGain reference loudness. Gains are in decibels and peaks in full scale. The Quark never decodes audio to measure loudness, so gain is null when the file carries no such tags or they cannot be read, and each field is null when that one tag is missing. Needs read access on the file.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "The audio file's path within the device's files namespace"},
			{Name: "serial", In: "query", Description: "The device holding the file; the internal drive when absent"},
		},
		Response: GainResponse{},
		Errors:   []int{400, 404, 500},
	},
	"GET /music/tags": {
		Summary:     "Read a track's embedded tags",
		Description: "Reads an audio file's embedded metadata tags directly from the file without library fallbacks (such as filename-as-title), and reports whether Quark supports writing tags back to its format (MP3, FLAC, Ogg, Opus, M4A, M4B). Needs read access on the file.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "The audio file's path within the device's files namespace"},
			{Name: "serial", In: "query", Description: "The device holding the file; the internal drive when absent"},
		},
		Response: TrackTags{},
		Errors:   []int{400, 404, 422, 500},
	},
	"PATCH /music/tags": {
		Summary:         "Edit embedded tags on one or more tracks",
		Description:     "Updates embedded metadata tags (title, artist, albumArtist, album, genre, trackNo, discNo, year) on the listed tracks or every track in albumKey. Omitted fields are left untouched, and all other tags (cover art, ReplayGain, lyrics, unknown frames) and audio bytes are preserved. Every target is validated before anything is written; internal-drive files are snapshotted into version history first, rewritten atomically via a temp file and rename, reindexed immediately, and announced with music_library_changed. Needs write access on every target file.",
		Tags:            []string{"music"},
		Request:         updateTagsRequest{},
		RequestRequired: true,
		RequestDesc:     "Target tracks or albumKey, plus only the tag fields to change",
		Response:        UpdateTagsResponse{},
		Errors:          []int{400, 403, 404, 422, 500},
	},
	"GET /music/now-playing": {
		Summary:     "Get what the caller is playing",
		Description: "Returns the track the caller's own player last reported, with its position moved on by the time since while it plays, or playing null when nothing is: no report, a stop, or a playing report older than two minutes (thirty when paused). Kept in memory only. A photo frame's display session may call it, and sees the account it is signed in as and no other.",
		Tags:        []string{"music"},
		Response:    NowPlayingResponse{},
		Errors:      []int{401, 500},
	},
	"PUT /music/now-playing": {
		Summary:         "Report what the caller is playing",
		Description:     "Records the track the caller's player has open, in place of the last report. A player sends it when a track opens, pauses, resumes or seeks, and every 15 seconds while it plays. Title, artist, album and cover come from the music library, the file name when it has not indexed the file. Needs read access on the file.",
		Tags:            []string{"music"},
		Request:         nowPlayingRequest{},
		RequestRequired: true,
		RequestDesc:     "The file, where playback is and whether it is paused",
		Response:        NowPlayingResponse{},
		Errors:          []int{400, 401, 404, 500},
	},
	"DELETE /music/now-playing": {
		Summary:        "Report that the caller stopped playing",
		Description:    "Forgets what the caller was playing, so a photo frame stops showing it.",
		Tags:           []string{"music"},
		ResponseStatus: 204,
		Errors:         []int{401},
	},
	"POST /music/now-playing/command": {
		Summary:         "Play, pause or skip what the caller is playing",
		Description:     "Asks the caller's own player to play or pause (toggle), or to move on to its next track (next), and answers 202 once the command is on its way. The body names the track the caller sees playing, from GET /music/now-playing; a track that is not playing now, because the player stopped or moved on, is a 409. The command goes to the caller's own sessions over /api/v0/events as music_command, never to another account's, an admin's included, and only the player playing that track acts on it. Its next report says what it did. A photo frame's display session may call it, as the account it is signed in as (#4730). Rate limited per address.",
		Tags:            []string{"music"},
		Request:         nowPlayingCommandRequest{},
		RequestRequired: true,
		RequestDesc:     "What to do and the track it is for",
		ResponseStatus:  202,
		Errors:          []int{400, 401, 409, 429},
	},
	"POST /music/rescan": {
		Summary:        "Rescan the music library",
		Description:    "Queues a full scan of every device, which reads each changed audio file and drops the tracks whose files are gone. Its progress shows as a music_rescan job. Admin only.",
		Tags:           []string{"music"},
		ResponseStatus: 202,
		Response:       jobutil.Job{},
		Errors:         []int{403, 500},
	},
	"GET /music/search": {
		Summary:     "Search the music library",
		Description: "Matches the query against title, work, movement, composer, artist, album artist, conductor, ensemble, soloist, album, catalog number, and genre, best ranked first, and returns only tracks the caller can read. The snippet is tag text with the matched terms in <b>\u2026</b>; escape it before rendering it as HTML.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "q", In: "query", Required: true, Description: "Search text; column filters such as artist:nina, composer:beethoven, work:symphony, conductor:karajan, or catalog:op67 pass through"},
			{Name: "limit", In: "query", Type: "integer", Description: "Most results: 50 when absent, at most 200"},
		},
		Response: SearchResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/status": {
		Summary:     "Get the music library's status",
		Description: "Returns how many tracks the caller can read, whether any readable tracks carry classical composer or work metadata (hasClassical), when the last full scan finished, and the scan pending or running now, so an empty Music page can say \"scanning\" rather than \"no music\".",
		Tags:        []string{"music"},
		Response:    StatusResult{},
		Errors:      []int{500},
	},
	"GET /music/tracks": {
		Summary:     "List music tracks",
		Description: "Returns a sorted page of the tracks the caller can read, and how many there are. The default order is album order: album artist, album, disc, track; every sort breaks ties that way.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "albumKey", In: "query", Description: "Keep one album's tracks"},
			{Name: "artist", In: "query", Description: "Keep one album artist's tracks, compared without case; empty names the untagged artist"},
			{Name: "genre", In: "query", Description: "Keep one genre's tracks, compared without case; empty names the untagged genre"},
			{Name: "workKey", In: "query", Description: "Keep one classical work's tracks"},
			{Name: "recordingKey", In: "query", Description: "Keep one classical recording's tracks"},
			{Name: "composer", In: "query", Description: "Keep one composer's tracks, compared without case"},
			{Name: "sort", In: "query", Description: "Sort key; album order when absent", Enum: []string{"title", "artist", "album", "added", "year"}},
			{Name: "order", In: "query", Description: "Sort direction", Enum: []string{"asc", "desc"}},
			{Name: "offset", In: "query", Type: "integer", Description: "Tracks to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: TracksResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/playlists": {
		Summary:     "List the caller's music playlists",
		Description: "Returns every static .m3u8 and smart .nsp playlist stored in the caller's own Playlists folder (users/<username>/Playlists), sorted by name. Smart playlists include their plain-English ruleSummary without evaluating SQL on list load. Another account's playlists are never listed.",
		Tags:        []string{"music"},
		Response:    PlaylistsResponse{},
		Errors:      []int{401, 500},
	},
	"POST /music/playlists": {
		Summary:         "Create a music playlist",
		Description:     "Writes a new UTF-8 .m3u8 playlist with relative track paths into the caller's own Playlists folder (users/<username>/Playlists). Rejects duplicate names ignoring case with 409.",
		Tags:            []string{"music"},
		Request:         createPlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Playlist name and optional initial tracks",
		ResponseStatus:  http.StatusCreated,
		Response:        Playlist{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"GET /music/playlists/{name}": {
		Summary:     "Get one of the caller's music playlists",
		Description: "Reads the named .m3u8 playlist from the caller's own Playlists folder and resolves each entry against the music library and the caller's read access. Missing or unreadable tracks remain in order with missing=true. Another account's playlists are never reachable.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Playlist name without the .m3u8 extension"},
		},
		Response: Playlist{},
		Errors:   []int{400, 401, 404, 413, 500},
	},
	"PUT /music/playlists/{name}": {
		Summary:     "Rename or update a music playlist",
		Description: "Renames one of the caller's playlists when newName is provided and/or replaces its ordered tracks when tracks is provided (for drag-to-reorder and track removal). Preserves missing entries kept in tracks.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Current playlist name without the .m3u8 extension"},
		},
		Request:         updatePlaylistRequest{},
		RequestRequired: true,
		RequestDesc:     "Optional newName and/or replacement ordered tracks",
		Response:        Playlist{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"DELETE /music/playlists/{name}": {
		Summary:     "Delete a music playlist",
		Description: "Deletes the named .m3u8 playlist from the caller's own Playlists folder without deleting any audio files.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Playlist name without the .m3u8 extension"},
		},
		ResponseStatus: http.StatusNoContent,
		Errors:         []int{400, 401, 404, 500},
	},
	"POST /music/playlists/{name}/tracks": {
		Summary:     "Add tracks to a music playlist",
		Description: "Appends one or more readable tracks to the end of one of the caller's playlists.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Playlist name without the .m3u8 extension"},
		},
		Request:         addPlaylistTracksRequest{},
		RequestRequired: true,
		RequestDesc:     "Tracks to append in order",
		Response:        Playlist{},
		Errors:          []int{400, 401, 404, 413, 500},
	},
	"GET /music/playlists/{name}/export": {
		Summary:     "Export a music playlist",
		Description: "Streams one of the caller's static or smart playlists as M3U8, M3U, PLS, or XSPF with POSIX relative paths for internal-drive tracks, or as portable .nsp rules for a smart playlist. Missing entries keep their preserved path and title. Another account's playlists are never reachable.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "Playlist name without the .m3u8 or .nsp extension"},
			{Name: "format", In: "query", Description: "Output format; m3u8 when absent (nsp valid for smart playlists)", Enum: []string{"m3u8", "m3u", "pls", "xspf", "nsp"}},
		},
		ResponseType: "application/vnd.apple.mpegurl; charset=utf-8",
		Errors:       []int{400, 401, 404, 413, 500},
	},
	"POST /music/playlists/import": {
		Summary:     "Import a music playlist file",
		Description: "Imports an M3U, M3U8, PLS, or XSPF playlist sent as the raw request body (capped at 4 MiB and 10,000 tracks), matches each entry against the caller's readable music library (exact relative path, relocated path suffix or filename with duration, then normalized tags and duration), saves the playlist as UTF-8 .m3u8 in the caller's Playlists folder, and reports how many tracks matched and which did not.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "query", Description: "Playlist name to save under; derived from the playlist title or filename when absent"},
			{Name: "filename", In: "query", Description: "Original playlist filename used for format detection and default naming"},
			{Name: "format", In: "query", Description: "Explicit input format override", Enum: []string{"m3u8", "m3u", "pls", "xspf"}},
			{Name: "keepMissing", In: "query", Type: "boolean", Description: "Keep unmatched local entries as missing placeholders (default true)"},
		},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "Raw M3U, M3U8, PLS, or XSPF playlist file bytes (at most 4 MiB)",
		RequestType:     "text/plain",
		ResponseStatus:  http.StatusCreated,
		Response:        ImportPlaylistResult{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	ops := make(map[string]serverutil.OperationSpec, len(routeOps)+len(classicalRouteOps)+len(smartPlaylistRouteOps))
	for k, v := range routeOps {
		ops[k] = v
	}
	for k, v := range classicalRouteOps {
		ops[k] = v
	}
	for k, v := range smartPlaylistRouteOps {
		ops[k] = v
	}
	for k, v := range lyricsEditRouteOps {
		ops[k] = v
	}
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/music/tracks", r.listTracks, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("PUT", "/music/tracks/rating", r.setTrackRating),
		serverutil.ApiRoute("GET", "/music/albums", r.listAlbums, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/music/artists", r.listArtists, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/music/genres", r.listGenres),
		serverutil.ApiRoute("GET", "/music/composers", r.listComposers),
		serverutil.ApiRoute("GET", "/music/works", r.listWorks),
		serverutil.ApiRoute("GET", "/music/works/:workKey", r.getWork),
		serverutil.ApiRoute("GET", "/music/people/:name", r.getPerson),
		serverutil.ApiRoute("GET", "/music/history", r.listHistory),
		serverutil.ApiRoute("POST", "/music/plays", r.recordPlay),
		serverutil.ApiRoute("GET", "/music/search", r.searchMusic),
		serverutil.ApiRoute("GET", "/music/status", r.getStatus),
		serverutil.ApiRoute("GET", "/music/lyrics", r.getLyrics),
		serverutil.ApiRoute("PUT", "/music/lyrics", r.saveLyrics),
		serverutil.ApiRoute("DELETE", "/music/lyrics", r.deleteLyrics),
		serverutil.ApiRoute("GET", "/music/gain", r.getGain, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/music/tags", r.getTags),
		serverutil.ApiRoute("PATCH", "/music/tags", r.updateTags),
		serverutil.ApiRoute("GET", "/music/now-playing", r.getNowPlaying, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("PUT", "/music/now-playing", r.putNowPlaying),
		serverutil.ApiRoute("DELETE", "/music/now-playing", r.deleteNowPlaying),
		serverutil.ApiRoute("POST", "/music/now-playing/command", r.commandNowPlaying,
			serverutil.WithDisplayAccess(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("GET", "/music/playlists", r.listPlaylists, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("POST", "/music/playlists", r.createPlaylist),
		serverutil.ApiRoute("POST", "/music/playlists/import", r.importPlaylist),
		serverutil.ApiRoute("GET", "/music/playlists/:name", r.getPlaylist, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/music/playlists/:name/export", r.exportPlaylist),
		serverutil.ApiRoute("PUT", "/music/playlists/:name", r.updatePlaylist),
		serverutil.ApiRoute("DELETE", "/music/playlists/:name", r.deletePlaylist),
		serverutil.ApiRoute("POST", "/music/playlists/:name/tracks", r.addPlaylistTracks),
		serverutil.ApiRoute("POST", "/music/smart-playlists", r.createSmartPlaylist),
		serverutil.ApiRoute("POST", "/music/smart-playlists/preview", r.previewSmartPlaylist),
		serverutil.ApiRoute("GET", "/music/smart-playlists/:name", r.getSmartPlaylist),
		serverutil.ApiRoute("PUT", "/music/smart-playlists/:name", r.updateSmartPlaylist),
		serverutil.ApiRoute("DELETE", "/music/smart-playlists/:name", r.deleteSmartPlaylist),
		serverutil.ApiRoute("POST", "/music/smart-playlists/:name/snapshot", r.snapshotSmartPlaylist),
	}, ops)
}

// adminRouter holds the route that queues a library scan.
type adminRouter struct {
	deps AdminDeps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/music/rescan", r.rescanLibrary),
	}, routeOps)
}

// queryInt reads a non-negative integer query parameter, 0 when absent.
func queryInt(c *gin.Context, name string) (int, error) {
	raw := c.Query(name)
	if raw == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("%s must be a non-negative integer", name)
	}
	return n, nil
}

// paging reads the offset and limit query parameters.
func paging(c *gin.Context) (offset, limit int, err error) {
	if offset, err = queryInt(c, "offset"); err != nil {
		return 0, 0, err
	}
	limit, err = queryInt(c, "limit")
	return offset, limit, err
}

// optionalQuery is a query parameter that filters when present, even when
// empty: artist= names the untagged artist.
func optionalQuery(c *gin.Context, name string) *string {
	if v, ok := c.GetQuery(name); ok {
		return &v
	}
	return nil
}

func (r *router) getStatus(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := Status(StatusParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Jobs:   r.deps.JobQueue,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) listAlbums(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListAlbums(ListAlbumsParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Artist: optionalQuery(c, "artist"),
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(AlbumsResponse(result))
}

func (r *router) listArtists(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListArtists(ListArtistsParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(ArtistsResponse(result))
}

func (r *router) listGenres(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListGenres(ListGenresParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(GenresResponse(result))
}

func (r *router) listTracks(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	var descending bool
	switch c.Query("order") {
	case "", "asc":
	case "desc":
		descending = true
	default:
		return serverutil.BadRequest(errors.New("order must be asc or desc"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListTracks(ListTracksParams{
		Ctx:          c.Request.Context(),
		DB:           r.deps.Database.Db,
		Access:       access,
		AlbumKey:     c.Query("albumKey"),
		Artist:       optionalQuery(c, "artist"),
		Genre:        optionalQuery(c, "genre"),
		WorkKey:      c.Query("workKey"),
		RecordingKey: c.Query("recordingKey"),
		Composer:     optionalQuery(c, "composer"),
		Sort:         TrackSort(c.Query("sort")),
		Descending:   descending,
		Offset:       offset,
		Limit:        limit,
	})
	if errors.Is(err, ErrInvalidSort) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(TracksResponse(result))
}

func (r *adminRouter) rescanLibrary(c *gin.Context) *serverutil.Response {
	result, err := Rescan(RescanParams{
		Ctx:    c.Request.Context(),
		Jobs:   r.deps.JobQueue,
		UserID: apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(result.Job)
}

func (r *router) searchMusic(c *gin.Context) *serverutil.Response {
	query := c.Query("q")
	if strings.TrimSpace(query) == "" {
		return serverutil.BadRequest(errors.New("q is required"))
	}
	limit, err := queryInt(c, "limit")
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := Search(SearchParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Query:  query,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(SearchResponse(result))
}

// openedTrack is an audio file a request names that the caller may read.
type openedTrack struct {
	// fs is the files namespace of the device holding it.
	fs      vfs.VFS
	relPath string
	serial  string
	access  accessutil.Access
}

// openTrack checks the caller may read the audio file a request names, or
// returns the response refusing it.
func (r *router) openTrack(c *gin.Context) (openedTrack, *serverutil.Response) {
	relPath := accessutil.Canonical(c.Query("relPath"))
	if relPath == "" {
		return openedTrack{}, serverutil.BadRequest(errors.New("relPath is required"))
	}
	serial := c.Query("serial")
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return openedTrack{}, resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return openedTrack{}, resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, errTrackNotFound); resp != nil {
		return openedTrack{}, resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return openedTrack{}, serverutil.ErrorResponse(err)
	}
	return openedTrack{fs: fsys, relPath: relPath, serial: serial, access: access}, nil
}

// trackError answers a FindLyrics or FindGain error.
func trackError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, ErrNotAudio):
		return serverutil.BadRequest(err)
	case errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(errTrackNotFound)
	}
	return serverutil.InternalServerError(err)
}

func (r *router) getLyrics(c *gin.Context) *serverutil.Response {
	track, resp := r.openTrack(c)
	if resp != nil {
		return resp
	}
	lyrics, err := FindLyrics(FindLyricsParams{
		Ctx:     c.Request.Context(),
		FS:      track.fs,
		RelPath: track.relPath,
		Readable: func(p string) bool {
			return track.access.Check(track.serial, p, accessutil.Read).Allowed
		},
	})
	if err != nil {
		return trackError(err)
	}
	editable := track.access.Check(track.serial, track.relPath, accessutil.Write).Allowed
	return serverutil.Ok().WithData(LyricsResponse{
		Lyrics:   lyrics,
		Editable: editable,
		CanEmbed: editable && CanWriteTags(track.relPath),
	})
}

func (r *router) getGain(c *gin.Context) *serverutil.Response {
	track, resp := r.openTrack(c)
	if resp != nil {
		return resp
	}
	gain, err := FindGain(FindGainParams{Ctx: c.Request.Context(), FS: track.fs, RelPath: track.relPath})
	if err != nil {
		return trackError(err)
	}
	return serverutil.Ok().WithData(GainResponse{Gain: gain})
}

func tagEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, ErrTrackAccessNotFound), errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(errTrackNotFound)
	case errors.Is(err, ErrTrackReadOnly):
		return serverutil.Forbidden(apiutil.ErrReadOnly)
	case errors.Is(err, ErrNotAudio),
		errors.Is(err, ErrEmptyPatch),
		errors.Is(err, ErrEmptyTargets),
		errors.Is(err, ErrTooManyTracks),
		errors.Is(err, ErrInvalidTagValue),
		errors.Is(err, ErrWriteUnsupported):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrMalformed), errors.Is(err, ErrTagTooLarge), errors.Is(err, ErrUnsupported):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnprocessableEntity).WithError(err)
	}
	return serverutil.InternalServerError(err)
}

func (r *router) getTags(c *gin.Context) *serverutil.Response {
	track, resp := r.openTrack(c)
	if resp != nil {
		return resp
	}
	tags, err := ReadTrackTags(ReadTrackTagsParams{
		Ctx:     c.Request.Context(),
		FS:      track.fs,
		Serial:  track.serial,
		RelPath: track.relPath,
	})
	if err != nil {
		return tagEditError(err)
	}
	return serverutil.Ok().WithData(tags)
}

func (r *router) updateTags(c *gin.Context) *serverutil.Response {
	var req updateTagsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	res, err := UpdateTracksTags(UpdateTracksTagsParams{
		Ctx:          c.Request.Context(),
		DB:           r.deps.Database.Db,
		Access:       access,
		VFSRegistry:  r.deps.VFSRegistry,
		FileVersions: r.deps.FileVersions,
		EventBus:     r.deps.EventBus,
		AuthorID:     apiutil.OptionalCallerID(c),
		Tracks:       req.Tracks,
		AlbumKey:     req.AlbumKey,
		Patch: TagPatch{
			Title:       req.Title,
			Artist:      req.Artist,
			AlbumArtist: req.AlbumArtist,
			Album:       req.Album,
			Genre:       req.Genre,
			TrackNo:     req.TrackNo,
			DiscNo:      req.DiscNo,
			Year:        req.Year,
		},
	})
	if err != nil {
		return tagEditError(err)
	}
	return serverutil.Ok().WithData(UpdateTagsResponse(res))
}

// nowPlayingResponse answers with what userID is playing, or playing null.
func (r *router) nowPlayingResponse(userID int64) *serverutil.Response {
	var body NowPlayingResponse
	if track, ok := r.deps.NowPlaying.Get(userID); ok {
		body.Playing = &track
	}
	return serverutil.Ok().WithData(body)
}

func (r *router) getNowPlaying(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	return r.nowPlayingResponse(userID)
}

func (r *router) putNowPlaying(c *gin.Context) *serverutil.Response {
	var req nowPlayingRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	relPath := strings.TrimPrefix(req.RelPath, "/")
	if relPath != "" {
		if resp := apiutil.CheckAccess(access, req.Serial, relPath, accessutil.Read, errTrackNotFound); resp != nil {
			return resp
		}
	}
	track, err := DescribeNowPlaying(DescribeNowPlayingParams{
		Ctx:        c.Request.Context(),
		DB:         r.deps.Database.Db,
		Serial:     req.Serial,
		RelPath:    relPath,
		PositionMs: req.PositionMs,
		DurationMs: req.DurationMs,
		Paused:     req.Paused,
	})
	if errors.Is(err, ErrInvalidNowPlaying) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	userID := access.Principal().UserID
	r.deps.NowPlaying.Set(userID, track)
	return r.nowPlayingResponse(userID)
}

func (r *router) deleteNowPlaying(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	r.deps.NowPlaying.Clear(userID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) recordPlay(c *gin.Context) *serverutil.Response {
	var req recordPlayRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	relPath := accessutil.Canonical(req.RelPath)
	if relPath == "" {
		return serverutil.BadRequest(ErrInvalidPlay)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, relPath, accessutil.Read, errTrackNotFound); resp != nil {
		return resp
	}
	if err := RecordPlay(RecordPlayParams{
		Ctx:     c.Request.Context(),
		DB:      r.deps.Database.Db,
		UserID:  userID,
		Serial:  req.Serial,
		RelPath: relPath,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) listHistory(c *gin.Context) *serverutil.Response {
	limit, err := queryInt(c, "limit")
	if err != nil {
		return serverutil.BadRequest(err)
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListHistory(ListHistoryParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		UserID: userID,
		Sort:   HistorySort(c.Query("sort")),
		Limit:  limit,
	})
	if errors.Is(err, ErrInvalidHistorySort) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(HistoryResponse(result))
}

func (r *router) commandNowPlaying(c *gin.Context) *serverutil.Response {
	var req nowPlayingCommandRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	err := SendNowPlayingCommand(SendNowPlayingCommandParams{
		Store:   r.deps.NowPlaying,
		Bus:     r.deps.EventBus,
		UserID:  userID,
		Action:  req.Action,
		Serial:  req.Serial,
		RelPath: req.RelPath,
	})
	switch {
	case errors.Is(err, ErrInvalidMusicCommand):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrNotPlaying):
		return serverutil.Conflict(err)
	}
	return serverutil.Accepted()
}

// errTrackNotFound is the answer for a file the caller cannot read, so the
// answer does not reveal that it exists.
var errTrackNotFound = errors.New("track not found")

// playlistCaller resolves the authenticated caller's username and filesystem
// access. It always scopes playlists to the caller's own account (never a
// username from the request path or query).
func (r *router) playlistCaller(c *gin.Context) (string, accessutil.Access, *serverutil.Response) {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return "", accessutil.Access{}, resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return "", accessutil.Access{}, resp
	}
	username, _ := ctxutil.Get[string](c, "username")
	if username == "" {
		user, err := r.deps.Database.Queries.GetUserByID(c.Request.Context(), userID)
		if err != nil {
			return "", accessutil.Access{}, serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
		}
		username = user.Username
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return "", accessutil.Access{}, resp
	}
	return username, access, nil
}

func playlistError(err error) *serverutil.Response {
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.ErrorResponse(serverutil.NewHttpError(http.StatusRequestEntityTooLarge, ErrPlaylistTooLarge.Error()))
	}
	switch {
	case errors.Is(err, ErrInvalidPlaylistName),
		errors.Is(err, ErrInvalidPlaylistTrack),
		errors.Is(err, ErrTooManyPlaylistEntries),
		errors.Is(err, ErrUnsupportedPlaylistFormat),
		errors.Is(err, ErrMalformedPlaylist),
		errors.Is(err, ErrEmptyPlaylistImport),
		errors.Is(err, ErrInvalidSmartPlaylist),
		errors.Is(err, ErrInvalidItemKey),
		errors.Is(err, ErrInvalidRating):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrPlaylistNotFound),
		errors.Is(err, ErrSmartPlaylistNotFound),
		errors.Is(err, errTrackNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrPlaylistExists):
		return serverutil.Conflict(err)
	case errors.Is(err, ErrPlaylistTooLarge),
		errors.Is(err, ErrSmartPlaylistTooLarge):
		return serverutil.ErrorResponse(serverutil.NewHttpError(http.StatusRequestEntityTooLarge, err.Error()))
	default:
		return serverutil.InternalServerError(err)
	}
}

func (r *router) listPlaylists(c *gin.Context) *serverutil.Response {
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlists, err := ListPlaylists(ListPlaylistsParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Access:   access,
		Username: username,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(PlaylistsResponse{Playlists: playlists})
}

func (r *router) createPlaylist(c *gin.Context) *serverutil.Response {
	var req createPlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlist, err := CreatePlaylist(CreatePlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Access:   access,
		Username: username,
		Name:     req.Name,
		Tracks:   req.Tracks,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(playlist)
}

func (r *router) getPlaylist(c *gin.Context) *serverutil.Response {
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlist, err := GetPlaylist(GetPlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Access:   access,
		Username: username,
		Name:     c.Param("name"),
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(playlist)
}

func (r *router) updatePlaylist(c *gin.Context) *serverutil.Response {
	var req updatePlaylistRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlist, err := UpdatePlaylist(UpdatePlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Access:   access,
		Username: username,
		Name:     c.Param("name"),
		NewName:  req.NewName,
		Tracks:   req.Tracks,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(playlist)
}

func (r *router) addPlaylistTracks(c *gin.Context) *serverutil.Response {
	var req addPlaylistTracksRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	playlist, err := AddPlaylistTracks(AddPlaylistTracksParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Access:   access,
		Username: username,
		Name:     c.Param("name"),
		Tracks:   req.Tracks,
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithData(playlist)
}

func (r *router) deletePlaylist(c *gin.Context) *serverutil.Response {
	username, _, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	if err := DeletePlaylist(DeletePlaylistParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Bus:      r.deps.EventBus,
		Username: username,
		Name:     c.Param("name"),
	}); err != nil {
		return playlistError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) exportPlaylist(c *gin.Context) *serverutil.Response {
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	prepared, err := PreparePlaylistExport(ExportPlaylistParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		Registry: r.deps.VFSRegistry,
		Access:   access,
		Username: username,
		Name:     c.Param("name"),
		Format:   PlaylistExportFormat(c.Query("format")),
	})
	if err != nil {
		return playlistError(err)
	}
	filename := sanitizeDownloadFilename(prepared.Name, prepared.Extension)
	disposition := mime.FormatMediaType("attachment", map[string]string{"filename": filename})
	if disposition == "" {
		disposition = `attachment; filename="playlist` + prepared.Extension + `"`
	}
	c.Header("Content-Type", prepared.ContentType)
	c.Header("Content-Disposition", disposition)
	if err := prepared.StreamTo(c.Writer); err != nil && !c.Writer.Written() {
		c.Writer.Header().Del("Content-Disposition")
		c.Writer.Header().Del("Content-Type")
		return playlistError(err)
	}
	return nil
}

func (r *router) importPlaylist(c *gin.Context) *serverutil.Response {
	username, access, resp := r.playlistCaller(c)
	if resp != nil {
		return resp
	}
	keepMissing := true
	if rawKeep := strings.TrimSpace(c.Query("keepMissing")); rawKeep != "" {
		parsedKeep, err := strconv.ParseBool(rawKeep)
		if err != nil {
			return serverutil.BadRequest(errors.New("keepMissing must be true or false"))
		}
		keepMissing = parsedKeep
	}
	result, err := ImportPlaylist(ImportPlaylistParams{
		Ctx:         c.Request.Context(),
		DB:          r.deps.Database.Db,
		Registry:    r.deps.VFSRegistry,
		Bus:         r.deps.EventBus,
		Access:      access,
		Username:    username,
		Name:        c.Query("name"),
		Filename:    c.Query("filename"),
		Format:      c.Query("format"),
		KeepMissing: keepMissing,
		Reader:      http.MaxBytesReader(c.Writer, c.Request.Body, MaxPlaylistBytes),
	})
	if err != nil {
		return playlistError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result)
}
