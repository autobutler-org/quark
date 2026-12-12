package authutil

import (
	"context"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
)

// displayTokenPrefix starts the raw token of a display session: a view-only
// session a signed-in phone hands to a screen such as a photo frame (#3435).
// The session is an ordinary sessions row of the account that approved it, so
// disabling or deleting that account, changing its password, or revoking the
// session from the sessions list ends it like any other. What makes it view-only
// is the prefix, which requireAuth reads; the stored hash covers it, so it
// cannot be added to or removed from a token without the token matching no
// session.
const displayTokenPrefix = "display_"

// NewDisplaySession creates a view-only display session for userID and returns
// its raw token. See displayTokenPrefix.
func NewDisplaySession(ctx context.Context, queries db.Querier, userID int64) (string, error) {
	return newSessionWithPrefix(ctx, queries, userID, displayTokenPrefix)
}

// IsDisplaySession reports whether token is the raw token of a display
// session. It says nothing about whether the session is valid.
func IsDisplaySession(token string) bool {
	return strings.HasPrefix(token, displayTokenPrefix)
}
