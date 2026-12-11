package playbackutil

import (
	"context"
	"database/sql"
	"errors"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// cleanRelPath spells a path one way, slash-separated with no leading slash,
// so "/a.mp4" and "a.mp4" share a row and ".." cannot leave the files root.
func cleanRelPath(p string) string {
	return strings.TrimPrefix(path.Clean("/"+p), "/")
}

func load(ctx context.Context, queries db.Querier, userID int64, serial, relPath string) (State, error) {
	row, err := queries.GetPlaybackState(ctx, db.GetPlaybackStateParams{
		UserID:       userID,
		DeviceSerial: serial,
		RelPath:      cleanRelPath(relPath),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return State{}, nil
	}
	if err != nil {
		return State{}, err
	}
	return State{
		PositionMs: row.PositionMs,
		DurationMs: row.DurationMs,
		Watched:    row.Watched,
		UpdatedAt:  row.UpdatedAt.UTC().Format(time.RFC3339),
	}, nil
}

// save stamps state with the current time, writes it, and returns it as
// written.
func save(ctx context.Context, queries db.Querier, userID int64, serial, relPath string, state State) (State, error) {
	now := time.Now().UTC().Truncate(time.Second)
	err := queries.UpsertPlaybackState(ctx, db.UpsertPlaybackStateParams{
		UserID:       userID,
		DeviceSerial: serial,
		RelPath:      cleanRelPath(relPath),
		PositionMs:   state.PositionMs,
		DurationMs:   state.DurationMs,
		Watched:      state.Watched,
		UpdatedAt:    now,
	})
	if err != nil {
		return State{}, err
	}
	state.UpdatedAt = now.Format(time.RFC3339)
	return state, nil
}
