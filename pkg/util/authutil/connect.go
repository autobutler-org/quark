package authutil

import (
	"context"
	"database/sql"
	"errors"

	"github.com/autobutler-org/quark/internal/db"
)

// ErrSessionEnded is returned by NewSessionFrom when the session it was asked
// to copy has ended.
var ErrSessionEnded = errors.New("the session that made this code has ended")

// NewSessionFrom creates a new session for the account whose live session has
// the id sessionID (see SessionID), and returns its raw token and the account's
// username. A phone that scans the connect code a signed-in browser shows lands
// signed in as that account (#2345).
//
// The code holds only the browser session's id, which is checked here: a code
// whose browser has signed out, had the session revoked, or whose account has
// been turned off, deleted or had its password changed since is
// ErrSessionEnded, and signs nobody in. A lookup the database could not answer
// is ErrUnavailable.
func NewSessionFrom(ctx context.Context, queries db.Querier, sessionID string) (token, username string, err error) {
	session, err := queries.GetSession(ctx, sessionID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", ErrSessionEnded
	}
	if err != nil {
		return "", "", unavailable("session", err)
	}
	token, err = newSession(ctx, queries, session.UserID)
	if err != nil {
		return "", "", err
	}
	return token, session.Username, nil
}
