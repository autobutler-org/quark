package admin_test

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

func TestInvitations_AdminLifecycle(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	registry, files := testkit.NewMemRegistry(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", files)
	bus, events := testkit.NewEventBus(t)

	certDER := []byte("invite-test-certificate")
	router := admin.NewRouter(admin.Deps{
		Database:    database,
		EventBus:    bus,
		VFSRegistry: registry,
		Settings:    settingsutil.NewStore(database.Queries),
		Certificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
			return &tls.Certificate{Certificate: [][]byte{certDER}}, nil
		},
		LANAddresses: func() []string { return []string{"kitchen.local", "192.168.1.42"} },
		QuarkName:    func(context.Context) string { return "kitchen" },
	})

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, middleware.Config{Database: database, Policies: policies})
	adminGroup := engine.Group("/api/v0", middleware.RequireAdmin(database))
	policies.RegisterRouter(adminGroup, router)

	// Create invitation.
	w := testkit.DoBearer(engine, http.MethodPost, "/api/v0/admin/invitations", setup.SessionToken, map[string]any{
		"username": "grandma",
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create invitation = %d: %s", w.Code, w.Body.String())
	}
	var created struct {
		ID                int64    `json:"id"`
		Username          string   `json:"username"`
		Code              string   `json:"code"`
		Hosts             []string `json:"hosts"`
		CertificateSHA256 string   `json:"certificateSha256"`
		QuarkName         string   `json:"quarkName"`
		ExpiresAt         string   `json:"expiresAt"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if created.ID == 0 || created.Username != "grandma" || created.Code == "" || created.QuarkName != "kitchen" {
		t.Fatalf("created = %+v", created)
	}
	if len(created.Hosts) != 2 || created.Hosts[0] != "kitchen.local" {
		t.Errorf("hosts = %v", created.Hosts)
	}
	sum := sha256.Sum256(certDER)
	if want := hex.EncodeToString(sum[:]); created.CertificateSHA256 != want {
		t.Errorf("certificateSha256 = %q, want %q", created.CertificateSHA256, want)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventAccountChanged {
			t.Errorf("event = %v, want account_changed", evt.Kind)
		}
	default:
		t.Error("expected account_changed event after creating invitation")
	}

	// List returns the pending invitation without exposing the secret code.
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v0/admin/invitations", setup.SessionToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list invitations = %d: %s", w.Code, w.Body.String())
	}
	var listed []map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed) != 1 || listed[0]["username"] != "grandma" {
		t.Fatalf("listed = %v", listed)
	}
	if _, hasCode := listed[0]["code"]; hasCode {
		t.Error("list response must never expose invitation code")
	}

	// Cancel deletes the invitation and announces account_changed.
	w = testkit.DoBearer(engine, http.MethodDelete, "/api/v0/admin/invitations/"+strconv.FormatInt(created.ID, 10), setup.SessionToken, nil)
	if w.Code != http.StatusNoContent {
		t.Fatalf("cancel invitation = %d: %s", w.Code, w.Body.String())
	}
	w = testkit.DoBearer(engine, http.MethodDelete, "/api/v0/admin/invitations/"+strconv.FormatInt(created.ID, 10), setup.SessionToken, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("cancel missing invitation = %d, want 404", w.Code)
	}

	// Non-admin is refused with 403.
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database:   database,
		Username:   "bob",
		AuthKey:    dbtest.AuthKey("bob-password"),
		SaltSecret: dbtest.SaltSecret,
		Files:      files,
	}); err != nil {
		t.Fatal(err)
	}
	login, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-password"),
	})
	if err != nil {
		t.Fatal(err)
	}
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v0/admin/invitations", login.SessionToken, nil)
	if w.Code != http.StatusForbidden {
		t.Fatalf("non-admin list = %d, want 403", w.Code)
	}
	w = testkit.DoBearer(engine, http.MethodPost, "/api/v0/admin/invitations", login.SessionToken, map[string]any{"username": "carol"})
	if w.Code != http.StatusForbidden {
		t.Fatalf("non-admin create = %d, want 403", w.Code)
	}
}
