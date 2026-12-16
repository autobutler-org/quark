package authutil

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// A calendar link key (#4872) is what the link another calendar app subscribes
// to carries in place of a session: "<selector>.<secret>", both base64url
// without padding. The selector finds the account's row; the secret is 32 random
// bytes of which only the SHA-256 is stored. It opens GET /calendar/ical and
// nothing else, outlives every session, and stops when its owner replaces or
// turns it off, or the account is disabled or deleted.
const (
	calendarKeySelectorBytes = 12
	calendarKeySecretBytes   = 32
	calendarKeySeparator     = "."
)

// calendarKeyTouchInterval is how stale last_used_at may get before a read
// writes it again, so a calendar app polling in a loop does not write the
// disk on every request.
const calendarKeyTouchInterval = time.Minute

// ErrInvalidCalendarKey is every calendar link key that opens nothing: a
// malformed one, one no account has, a replaced or turned-off one, and one
// whose account is disabled. They are not told apart.
var ErrInvalidCalendarKey = errors.New("invalid calendar link key")

// NewCalendarLinkKey makes userID's calendar link key, replacing any it had,
// and returns it. This is the only time the key exists outside the client:
// the Quark keeps its hash.
func NewCalendarLinkKey(ctx context.Context, queries db.Querier, userID int64) (string, error) {
	selector, err := randomBase64(calendarKeySelectorBytes)
	if err != nil {
		return "", err
	}
	secret, err := randomBase64(calendarKeySecretBytes)
	if err != nil {
		return "", err
	}
	hash := sha256.Sum256([]byte(secret))
	if err := queries.SetCalendarLinkKey(ctx, db.SetCalendarLinkKeyParams{
		UserID:     userID,
		Selector:   selector,
		SecretHash: hash[:],
	}); err != nil {
		return "", fmt.Errorf("store the calendar link key: %w", err)
	}
	return selector + calendarKeySeparator + secret, nil
}

// ValidateCalendarLinkKey returns the account key opens, and records the read
// for Sync's "Last read". Any key that opens nothing is ErrInvalidCalendarKey;
// a lookup the database could not answer is ErrUnavailable, which a caller must
// not treat as a bad key.
func ValidateCalendarLinkKey(ctx context.Context, queries db.Querier, key string) (string, int64, error) {
	selector, secret, ok := strings.Cut(key, calendarKeySeparator)
	if !ok || selector == "" || secret == "" {
		return "", 0, ErrInvalidCalendarKey
	}
	got := sha256.Sum256([]byte(secret))
	row, err := queries.GetCalendarLinkKeyBySelector(ctx, selector)
	if errors.Is(err, sql.ErrNoRows) {
		// Compare anyway, so an unknown selector costs what a wrong secret does.
		subtle.ConstantTimeCompare(got[:], make([]byte, sha256.Size))
		return "", 0, ErrInvalidCalendarKey
	}
	if err != nil {
		return "", 0, unavailable("calendar link key", err)
	}
	if subtle.ConstantTimeCompare(got[:], row.SecretHash) != 1 {
		return "", 0, ErrInvalidCalendarKey
	}
	now := time.Now().UTC()
	if !row.LastUsedAt.Valid || now.Sub(row.LastUsedAt.Time) >= calendarKeyTouchInterval {
		// A read the record could not be written for is still a good read.
		if err := queries.TouchCalendarLinkKey(ctx, db.TouchCalendarLinkKeyParams{
			LastUsedAt: now,
			UserID:     row.UserID,
			Selector:   selector,
		}); err != nil {
			slog.Warn("record a calendar link read", "error", err)
		}
	}
	return row.Username, row.UserID, nil
}

// randomBase64 is n random bytes as base64url without padding, safe in a URL as is.
func randomBase64(n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", fmt.Errorf("generate a calendar link key: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}
