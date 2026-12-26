package music

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// A player reports at least this often while it plays (#4720), so a playing
// track not heard from for longer is a phone that went away mid-song.
const nowPlayingStalePlaying = 2 * time.Minute

// A paused track stays up this long after the last report, then is dropped.
const nowPlayingStalePaused = 30 * time.Minute

// NowPlaying is what one account is playing on one of its devices, for a photo
// frame signed in as that account to show (#4720).
type NowPlaying struct {
	// Serial is the device holding the file, '' for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace; ask the
	// thumbnail endpoint for it to get the cover.
	RelPath string `json:"relPath"`
	// Title is the tagged title, or the file name without its extension.
	Title string `json:"title"`
	// Artist is the track artist, empty when untagged.
	Artist string `json:"artist"`
	// Album is the album title, empty when untagged.
	Album string `json:"album"`
	// HasCover reports embedded or folder cover art.
	HasCover bool `json:"hasCover"`
	// PositionMs is where playback is now: the reported position plus the time
	// since, while playing.
	PositionMs int64 `json:"positionMs"`
	// DurationMs is the playing time, 0 when unknown.
	DurationMs int64 `json:"durationMs"`
	// Paused is true when the player is paused.
	Paused bool `json:"paused"`
}

// nowPlayingEntry is a report and when it arrived.
type nowPlayingEntry struct {
	track NowPlaying
	at    time.Time
}

// NowPlayingStore keeps each account's latest NowPlaying report in memory.
// Nothing is stored on disk: a restart forgets it, and the next report from the
// phone puts it back. The zero value is not usable; call NewNowPlayingStore.
type NowPlayingStore struct {
	mu     sync.Mutex
	byUser map[int64]nowPlayingEntry
	now    func() time.Time
}

// NewNowPlayingStore returns an empty store on the wall clock.
func NewNowPlayingStore() *NowPlayingStore {
	return &NowPlayingStore{byUser: map[int64]nowPlayingEntry{}, now: time.Now}
}

// Set records what userID is playing, in place of anything before.
func (s *NowPlayingStore) Set(userID int64, track NowPlaying) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.byUser[userID] = nowPlayingEntry{track: track, at: s.now()}
}

// Clear forgets what userID was playing.
func (s *NowPlayingStore) Clear(userID int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.byUser, userID)
}

// Get returns what userID is playing now, its position moved on by the time
// since the report while it plays. ok is false when nothing is, or the last
// report is too old to trust.
func (s *NowPlayingStore) Get(userID int64) (track NowPlaying, ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	entry, ok := s.byUser[userID]
	if !ok {
		return NowPlaying{}, false
	}
	since := s.now().Sub(entry.at)
	stale := nowPlayingStalePlaying
	if entry.track.Paused {
		stale = nowPlayingStalePaused
	}
	if since > stale {
		delete(s.byUser, userID)
		return NowPlaying{}, false
	}
	track = entry.track
	if !track.Paused && since > 0 {
		track.PositionMs += since.Milliseconds()
	}
	if track.DurationMs > 0 && track.PositionMs > track.DurationMs {
		track.PositionMs = track.DurationMs
	}
	return track, true
}

// Playing reports whether userID is playing the file at serial and relPath, so
// a frame signed in as that account may fetch its cover and no other track's.
func (s *NowPlayingStore) Playing(userID int64, serial, relPath string) bool {
	track, ok := s.Get(userID)
	return ok && track.Serial == serial && track.RelPath == strings.TrimPrefix(relPath, "/")
}

// ErrInvalidNowPlaying is a report with no file or a negative time.
var ErrInvalidNowPlaying = errors.New("relPath is required and times cannot be negative")

// DescribeNowPlayingParams is the file a player reports and where it is in it.
type DescribeNowPlayingParams struct {
	Ctx        context.Context
	DB         *sql.DB
	Serial     string
	RelPath    string
	PositionMs int64
	DurationMs int64
	Paused     bool
}

// DescribeNowPlaying fills in a report's title, artist, album and cover from
// the music library, so every player reports the same names. A file the
// library has not indexed is titled by its name. The caller has already checked
// that the account may read the file.
func DescribeNowPlaying(params DescribeNowPlayingParams) (NowPlaying, error) {
	relPath := strings.TrimPrefix(params.RelPath, "/")
	if relPath == "" || params.PositionMs < 0 || params.DurationMs < 0 {
		return NowPlaying{}, ErrInvalidNowPlaying
	}
	track := NowPlaying{
		Serial:     params.Serial,
		RelPath:    relPath,
		Title:      titleFromName(relPath),
		PositionMs: params.PositionMs,
		DurationMs: params.DurationMs,
		Paused:     params.Paused,
	}
	row, err := db.NewQueries(params.DB).GetMusicTrack(params.Ctx, db.GetMusicTrackParams{Serial: params.Serial, RelPath: relPath})
	if errors.Is(err, sql.ErrNoRows) {
		return track, nil
	}
	if err != nil {
		return NowPlaying{}, err
	}
	known := trackFromRow(row)
	track.Title = known.Title
	track.Artist = known.Artist
	track.Album = known.Album
	track.HasCover = known.HasCover
	if track.DurationMs == 0 {
		track.DurationMs = known.DurationMs
	}
	return track, nil
}

// Commands a photo frame may send the player it shows (#4730).
const (
	// CommandToggle plays a paused track and pauses a playing one.
	CommandToggle = "toggle"
	// CommandNext moves on to the next track in the player's queue.
	CommandNext = "next"
)

// ErrInvalidMusicCommand is a command that is neither toggle nor next.
var ErrInvalidMusicCommand = errors.New("action must be toggle or next")

// ErrNotPlaying is a command for a track the account is not playing now: the
// player stopped, or moved on to another track since the frame last asked.
var ErrNotPlaying = errors.New("that track is not playing now")

// SendNowPlayingCommandParams is a command for the player of one account.
type SendNowPlayingCommandParams struct {
	Store *NowPlayingStore
	Bus   *eventbus.Bus
	// UserID is the caller: a command only ever reaches the caller's own
	// player.
	UserID int64
	// Action is CommandToggle or CommandNext.
	Action string
	// Serial and RelPath name the track the caller sees playing.
	Serial  string
	RelPath string
}

// SendNowPlayingCommand publishes a command for the caller's own player,
// when it is playing the track the command names. The caller can only name a
// track it may already see, the one GET /music/now-playing shows it, so a
// photo frame controls what it shows and nothing else. The player is on the
// account's phone, which hears the command over /api/v1/events; the Quark only
// passes it on, and the player's next report says what it did.
func SendNowPlayingCommand(params SendNowPlayingCommandParams) error {
	if params.Action != CommandToggle && params.Action != CommandNext {
		return ErrInvalidMusicCommand
	}
	relPath := strings.TrimPrefix(params.RelPath, "/")
	if !params.Store.Playing(params.UserID, params.Serial, relPath) {
		return ErrNotPlaying
	}
	params.Bus.Publish(eventbus.Event{
		Kind: eventbus.EventMusicCommand,
		Data: eventbus.MusicCommand{Action: params.Action, Serial: params.Serial, RelPath: relPath, UserID: params.UserID},
	})
	return nil
}
