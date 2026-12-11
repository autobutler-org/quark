package v0_admin

import (
	"log/slog"
	"strconv"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/requestlogutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"

	"github.com/gin-gonic/gin"
)

// idParam reads a numeric id from the URL. One that is not a number names
// nothing, so it is notFound.
func idParam(c *gin.Context, name string, notFound error) (int64, error) {
	id, err := strconv.ParseInt(c.Param(name), 10, 64)
	if err != nil {
		return 0, notFound
	}
	return id, nil
}

// recordDecision adds an approval or a denial to the account request history
// (#2730). The decision has already been made and cannot be taken back, so a
// history that cannot be written is logged rather than failing the request.
func (r *router) recordDecision(c *gin.Context, username, outcome string) {
	decidedBy, _ := ctxutil.Get[string](c, "username")
	err := v0.ErrDatabaseUnavailable
	if r.deps.Database != nil {
		_, err = requestlogutil.Append(c.Request.Context(), requestlogutil.AppendParams{
			Queries: r.deps.Database.Queries,
			Entry: requestlogutil.Entry{
				Username:  username,
				Outcome:   outcome,
				DecidedBy: decidedBy,
				DecidedAt: time.Now().UTC(),
			},
		})
	}
	if err != nil {
		slog.Error("admin: could not record account request decision", "username", username, "outcome", outcome, "err", err)
	}
}

// copyCallerSettings starts a new account from the acting admin's settings
// (#1914). The account exists either way, so a copy that fails is logged
// rather than failing the request.
func (r *router) copyCallerSettings(c *gin.Context, toUserID int64) {
	fromUserID := v0.OptionalCallerID(c)
	if _, err := usersettingsutil.Copy(c.Request.Context(), usersettingsutil.CopyParams{
		Queries:    r.deps.Database.Queries,
		FromUserID: fromUserID,
		ToUserID:   toUserID,
	}); err != nil {
		slog.Warn("admin: could not copy the admin's settings to a new account", "from", fromUserID, "to", toUserID, "err", err)
	}
}
