package calendar

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// GetCalendarLink reads userID's calendar link (#4872): whether it has one,
// when it was made and last read, and whether its old session link stopped
// working with no new one made since. It never has the key itself.
func GetCalendarLink(ctx context.Context, queries db.Querier, userID int64) (CalendarLinkJSON, error) {
	row, err := queries.GetCalendarLinkKey(ctx, userID)
	if errors.Is(err, sql.ErrNoRows) {
		return CalendarLinkJSON{}, nil
	}
	if err != nil {
		return CalendarLinkJSON{}, fmt.Errorf("read the calendar link: %w", err)
	}
	if !row.Enabled {
		return CalendarLinkJSON{Changed: true}, nil
	}
	link := CalendarLinkJSON{Enabled: true, CreatedAt: row.CreatedAt.UTC().Format(time.RFC3339)}
	if row.LastUsedAt.Valid {
		link.LastUsedAt = row.LastUsedAt.Time.UTC().Format(time.RFC3339)
	}
	return link, nil
}

// MakeCalendarLink makes userID a new calendar link key, replacing any it
// had, and returns the link: feed with the key as ?calendarKey=. This is the
// one time the link can be shown.
func MakeCalendarLink(ctx context.Context, queries db.Querier, userID int64, feed url.URL) (CalendarLinkJSON, error) {
	key, err := authutil.NewCalendarLinkKey(ctx, queries, userID)
	if err != nil {
		return CalendarLinkJSON{}, err
	}
	link, err := GetCalendarLink(ctx, queries, userID)
	if err != nil {
		return CalendarLinkJSON{}, err
	}
	feed.RawQuery = url.Values{"calendarKey": {key}}.Encode()
	link.URL = feed.String()
	return link, nil
}
