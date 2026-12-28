package chat

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// slowModeQuerier answers checkSlowMode's queries: a channel with a minute of
// slow mode, last posted to at previous.
type slowModeQuerier struct {
	db.Querier
	previous time.Time
}

func (q slowModeQuerier) GetChatChannel(context.Context, int64) (db.ChatChannel, error) {
	return db.ChatChannel{SlowModeSeconds: 60}, nil
}

func (q slowModeQuerier) GetPreviousChatMessageTime(context.Context, db.GetPreviousChatMessageTimeParams) (time.Time, error) {
	return q.previous, nil
}

// TestSlowModeWaitIgnoresServerClock checks Retry-After comes from the
// database's times alone (#5825): they are years from the server's clock
// here, and the header is still what is left of the minute, never more.
func TestSlowModeWaitIgnoresServerClock(t *testing.T) {
	past := time.Date(2001, 1, 1, 0, 0, 0, 0, time.UTC)
	future := time.Now().AddDate(10, 0, 0)
	for _, previous := range []time.Time{past, future} {
		for _, tc := range []struct {
			since time.Duration
			want  string
		}{
			// Concurrent posts can be stored in the other order than their times.
			{-5 * time.Second, "60"},
			{0, "60"},
			{time.Millisecond, "60"},
			{20 * time.Second, "40"},
			{59*time.Second + 900*time.Millisecond, "1"},
		} {
			message := db.ChatMessage{ID: 2, ChannelID: 1, CreatedAt: previous.Add(tc.since)}
			err := checkSlowMode(context.Background(), slowModeQuerier{previous: previous}, accessutil.Principal{UserID: 1}, 0, message)
			slow := new(SlowModeError)
			if !errors.As(err, &slow) {
				t.Fatalf("a post %v after one at %v = %v, want a *SlowModeError", tc.since, previous, err)
			}
			if got := retryAfter(slow.Wait); got != tc.want {
				t.Errorf("Retry-After %v after a post at %v = %s, want %s", tc.since, previous, got, tc.want)
			}
		}
	}
}
