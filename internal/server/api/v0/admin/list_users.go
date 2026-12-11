package v0_admin

import (
	"fmt"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listUsers godoc
// @Summary List all users
// @Description Returns all registered users. Admin-only. shortRecoveryPhrase is true for an account whose recovery key's phrase had fewer than 16 words or an unknown count (a key stored before #3183), the accounts still to rotate; an account with no recovery key reads false.
// @Tags admin
// @Produce json
// @Success 200 {array} userSummary
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/users [get]
func (r *router) listUsers(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	rows, err := r.deps.Database.Queries.ListUsers(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(fmt.Errorf("list users: %w", err))
	}

	summaries := make([]userSummary, 0, len(rows))
	for _, u := range rows {
		summaries = append(summaries, userSummary{
			ID:                  u.ID,
			Username:            u.Username,
			IsAdmin:             u.IsAdmin != 0,
			Status:              u.Status,
			CreatedAt:           u.CreatedAt.Format(time.RFC3339),
			ShortRecoveryPhrase: authutil.IsShortRecoveryPhrase(u.HasRecoveryKey, u.RecoveryPhraseWords),
		})
	}

	return serverutil.Ok().WithData(summaries)
}
