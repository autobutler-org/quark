package settings

import (
	"log/slog"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// SummaryHealth is the cached host health snapshot the server hands to
// GET /settings/summary (#5170).
type SummaryHealth struct {
	Healthy        bool
	Alerts         []string
	DiskFreeBytes  uint64
	DiskTotalBytes uint64
}

// SummaryUpdates is the compact automatic-update state the server hands to
// GET /settings/summary (#5170).
type SummaryUpdates struct {
	Available     bool
	State         string
	StagedVersion string
}

// SettingsSummaryResponse is the lightweight overview returned by
// GET /settings/summary for the Settings hub's summary card and live row
// status lines (#5170).
//
// Health is returned to every signed-in account. Admin-only fields
// (pendingRequests, activeUsers, protectionLevel, updateState, stagedVersion)
// are populated only when the caller is an admin.
type SettingsSummaryResponse struct {
	// Healthy is whether the Quark's health checks are currently clear.
	Healthy bool `json:"healthy"`
	// Alerts lists any active health alerts (empty array when healthy).
	Alerts []string `json:"alerts"`
	// DiskFreeBytes is the free space on the primary disk, in bytes.
	DiskFreeBytes uint64 `json:"diskFreeBytes"`
	// DiskTotalBytes is the total size of the primary disk, in bytes.
	DiskTotalBytes uint64 `json:"diskTotalBytes"`
	// PendingRequests is how many account requests are waiting for approval.
	// Admin-only; omitted for non-admins.
	PendingRequests int64 `json:"pendingRequests,omitempty"`
	// ActiveUsers is how many active accounts exist on this Quark.
	// Admin-only; omitted for non-admins.
	ActiveUsers int64 `json:"activeUsers,omitempty"`
	// ProtectionLevel is the overall backup protection level ("protected",
	// "basic", or "unprotected"). Admin-only; omitted when unavailable.
	ProtectionLevel string `json:"protectionLevel,omitempty"`
	// UpdateState is the automatic updates state ("up_to_date", "staged",
	// "checking", "disabled", "unavailable", "rolled_back", "failed", or
	// "deferred"). Admin-only; omitted when unavailable.
	UpdateState string `json:"updateState,omitempty"`
	// StagedVersion is the version ready to install when UpdateState is
	// "staged". Admin-only; omitted otherwise.
	StagedVersion string `json:"stagedVersion,omitempty"`
}

func (r *router) getSummary(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}

	ctx := c.Request.Context()
	summary := SettingsSummaryResponse{
		Healthy: true,
		Alerts:  []string{},
	}

	if r.deps.SummaryHealth != nil {
		if health := r.deps.SummaryHealth(ctx); health != nil {
			summary.Healthy = health.Healthy
			if health.Alerts != nil {
				summary.Alerts = health.Alerts
			}
			summary.DiskFreeBytes = health.DiskFreeBytes
			summary.DiskTotalBytes = health.DiskTotalBytes
		}
	}

	if !principal.IsAdmin {
		return serverutil.Ok().WithData(summary)
	}

	if r.deps.Database != nil && r.deps.Database.Queries != nil {
		if pending, err := r.deps.Database.Queries.CountPendingUsers(ctx); err != nil {
			slog.Warn("settings summary: count pending users failed", "error", err)
		} else {
			summary.PendingRequests = pending
		}
		if active, err := r.deps.Database.Queries.CountActiveUsers(ctx); err != nil {
			slog.Warn("settings summary: count active users failed", "error", err)
		} else {
			summary.ActiveUsers = active
		}
	}

	if r.deps.SummaryProtection != nil {
		if level, err := r.deps.SummaryProtection(ctx); err != nil {
			slog.Warn("settings summary: protection level failed", "error", err)
		} else {
			summary.ProtectionLevel = level
		}
	}

	if r.deps.SummaryUpdates != nil {
		if updates := r.deps.SummaryUpdates(ctx); updates != nil && updates.Available {
			summary.UpdateState = updates.State
			summary.StagedVersion = updates.StagedVersion
		}
	}

	return serverutil.Ok().WithData(summary)
}
