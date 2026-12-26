package auth_test

import (
	"context"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

func TestInvitations_CheckAndAcceptEndpoints(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	registry, files := testkit.NewMemRegistry(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", files)
	owner, err := database.Queries.GetUserByUsername(ctx, "owner")
	if err != nil {
		t.Fatal(err)
	}

	settings := settingsutil.NewStore(database.Queries)
	// Invitations keep working even when account requests are turned off (#4450).
	if err := settings.SetAccessRequestsEnabled(false); err != nil {
		t.Fatal(err)
	}

	created, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "grandma",
		CreatedBy: owner.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database},
		auth.NewRouter(auth.Deps{
			Database:    database,
			Settings:    settings,
			VFSRegistry: registry,
			QuarkName:   func(context.Context) string { return "kitchen" },
		}),
	)

	// Unknown code returns 404.
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/invitations/check", map[string]string{
		"code": "nonexistent",
	})
	if w.Code != http.StatusNotFound {
		t.Fatalf("check unknown = %d, want 404", w.Code)
	}

	// Valid code returns username and quarkName.
	w = testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/invitations/check", map[string]string{
		"code": created.Code,
	})
	if w.Code != http.StatusOK {
		t.Fatalf("check = %d: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	if body["username"] != "grandma" || body["quarkName"] != "kitchen" {
		t.Errorf("check body = %v", body)
	}

	// Raw password is refused with 426 without consuming the code.
	w = testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/invitations/accept", map[string]any{
		"code":     created.Code,
		"password": "plaintext-password",
	})
	if w.Code != http.StatusUpgradeRequired {
		t.Fatalf("accept raw password = %d, want 426", w.Code)
	}

	// Accept creates the account, signs the phone in, and defaults landingApp to photos.
	w = testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/invitations/accept", map[string]any{
		"code":                created.Code,
		"authKey":             dbtest.AuthKey("grandma-password"),
		"recoveryKey":         dbtest.AuthKey("grandma-recovery"),
		"recoveryPhraseWords": 16,
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("accept = %d: %s", w.Code, w.Body.String())
	}
	body = decodeBody(t, w)
	token, _ := body["token"].(string)
	if token == "" || body["username"] != "grandma" || body["landingApp"] != authutil.AppPhotos {
		t.Fatalf("accept body = %v", body)
	}

	// The issued token works immediately on GET /auth/status.
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v1/auth/status", token, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	statusBody := decodeBody(t, w)
	if statusBody["username"] != "grandma" || statusBody["landingApp"] != authutil.AppPhotos {
		t.Errorf("status body = %v", statusBody)
	}

	// A second accept with the same code fails with 404.
	w = testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/invitations/accept", map[string]any{
		"code":    created.Code,
		"authKey": dbtest.AuthKey("grandma-password"),
	})
	if w.Code != http.StatusNotFound {
		t.Fatalf("second accept = %d, want 404", w.Code)
	}
}
