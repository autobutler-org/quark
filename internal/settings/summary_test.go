package settings_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

func TestGetSummaryUnauthenticated(t *testing.T) {
	deps := settingspkg.Deps{}
	engine := testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewRouter(deps)))

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/summary", nil)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d, want 401", w.Code)
	}
}

func TestGetSummaryMemberGetsHealthOnly(t *testing.T) {
	protectionCalled := false
	updatesCalled := false
	deps := settingspkg.Deps{
		SummaryHealth: func(context.Context) *settingspkg.SummaryHealth {
			return &settingspkg.SummaryHealth{
				Healthy:        true,
				Alerts:         []string{},
				DiskFreeBytes:  1_200_000_000_000,
				DiskTotalBytes: 2_000_000_000_000,
			}
		},
		SummaryProtection: func(context.Context) (string, error) {
			protectionCalled = true
			return "protected", nil
		},
		SummaryUpdates: func(context.Context) *settingspkg.SummaryUpdates {
			updatesCalled = true
			return &settingspkg.SummaryUpdates{Available: true, State: "up_to_date"}
		},
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 2, IsAdmin: false})
		}),
		testkit.WithRouter(settingspkg.NewRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/summary", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", w.Code, w.Body.String())
	}

	var got settingspkg.SettingsSummaryResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if !got.Healthy || len(got.Alerts) != 0 {
		t.Errorf("health = (%v, %v), want (true, [])", got.Healthy, got.Alerts)
	}
	if got.DiskFreeBytes != 1_200_000_000_000 {
		t.Errorf("diskFreeBytes = %d, want 1200000000000", got.DiskFreeBytes)
	}
	if got.PendingRequests != 0 || got.ActiveUsers != 0 || got.ProtectionLevel != "" || got.UpdateState != "" {
		t.Errorf("member received admin fields: %+v", got)
	}
	if protectionCalled || updatesCalled {
		t.Errorf("admin hooks called for member: protection=%v updates=%v", protectionCalled, updatesCalled)
	}
}

func TestGetSummaryAdminIncludesCountsProtectionAndUpdates(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if _, err := database.Db.ExecContext(ctx,
		`INSERT INTO users (username, password_hash, recovery_phrase_hash, is_admin, status) VALUES
		 ('ada', 'h', 'r', 1, 'active'),
		 ('bob', 'h', 'r', 0, 'active'),
		 ('cara', 'h', 'r', 0, 'pending')`,
	); err != nil {
		t.Fatalf("seed users: %v", err)
	}

	deps := settingspkg.Deps{
		Database: database,
		SummaryHealth: func(context.Context) *settingspkg.SummaryHealth {
			return &settingspkg.SummaryHealth{
				Healthy:        false,
				Alerts:         []string{"Disk is almost full"},
				DiskFreeBytes:  50_000_000_000,
				DiskTotalBytes: 1_000_000_000_000,
			}
		},
		SummaryProtection: func(context.Context) (string, error) {
			return "protected", nil
		},
		SummaryUpdates: func(context.Context) *settingspkg.SummaryUpdates {
			return &settingspkg.SummaryUpdates{
				Available:     true,
				State:         "staged",
				StagedVersion: "v0.73.0",
			}
		},
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 1, IsAdmin: true})
		}),
		testkit.WithRouter(settingspkg.NewRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/summary", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", w.Code, w.Body.String())
	}

	var got settingspkg.SettingsSummaryResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if got.Healthy || len(got.Alerts) != 1 || got.Alerts[0] != "Disk is almost full" {
		t.Errorf("health = (%v, %v), want unhealthy with 1 alert", got.Healthy, got.Alerts)
	}
	if got.PendingRequests != 1 {
		t.Errorf("pendingRequests = %d, want 1", got.PendingRequests)
	}
	if got.ActiveUsers != 2 {
		t.Errorf("activeUsers = %d, want 2", got.ActiveUsers)
	}
	if got.ProtectionLevel != "protected" {
		t.Errorf("protectionLevel = %q, want protected", got.ProtectionLevel)
	}
	if got.UpdateState != "staged" || got.StagedVersion != "v0.73.0" {
		t.Errorf("updates = (%q, %q), want (staged, v0.73.0)", got.UpdateState, got.StagedVersion)
	}
}

func TestGetSummaryToleratesHookErrorsAndUnavailableUpdates(t *testing.T) {
	deps := settingspkg.Deps{
		SummaryProtection: func(context.Context) (string, error) {
			return "", errors.New("boom")
		},
		SummaryUpdates: func(context.Context) *settingspkg.SummaryUpdates {
			return &settingspkg.SummaryUpdates{Available: false, State: "unavailable"}
		},
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 1, IsAdmin: true})
		}),
		testkit.WithRouter(settingspkg.NewRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/summary", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", w.Code)
	}
	var got settingspkg.SettingsSummaryResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if !got.Healthy || got.ProtectionLevel != "" || got.UpdateState != "" {
		t.Errorf("got = %+v, want healthy with empty protection/updateState", got)
	}
}
