package v0_admin

import (
	"fmt"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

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
