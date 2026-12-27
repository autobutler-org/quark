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
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// newSetupEngine mounts the auth router on a fresh Quark whose files
// namespace, when registry holds one, is where the founder's home goes.
func newSetupEngine(t *testing.T, registry vfs.Registry) *gin.Engine {
	t.Helper()
	database := dbtest.NewDB(t)
	return testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database:    database,
			Settings:    settingsutil.NewStore(database.Queries),
			VFSRegistry: registry,
		})),
	)
}

// TestSetupAuth_MakesTheFounderAHomeInTheFilesNamespace checks setup makes
// the founding admin's home through the files namespace, not a directory it
// looked up on its own (#2648).
func TestSetupAuth_MakesTheFounderAHomeInTheFilesNamespace(t *testing.T) {
	registry, files := testkit.NewMemRegistry(t)
	engine := newSetupEngine(t, registry)

	w := postJSON(engine, "/api/v1/auth/setup", map[string]string{"username": "owner", "authKey": dbtest.AuthKey("long-enough")})
	if w.Code != http.StatusOK {
		t.Fatalf("setup = %d: %s", w.Code, w.Body.String())
	}
	if info, err := files.Stat(context.Background(), "users/owner"); err != nil || !info.IsDir {
		t.Errorf("home of the founder: %+v, %v", info, err)
	}
}

// TestSetupAuth_NoFilesNamespaceIsAServerError checks setup with nowhere to
// put the founder's home fails before it makes an account.
func TestSetupAuth_NoFilesNamespaceIsAServerError(t *testing.T) {
	engine := newSetupEngine(t, vfs.NewRegistry())

	w := postJSON(engine, "/api/v1/auth/setup", map[string]string{"username": "owner", "authKey": dbtest.AuthKey("long-enough")})
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("setup = %d: %s, want 500", w.Code, w.Body.String())
	}
	status := getPath(engine, "/api/v1/auth/status")
	if status.Code != http.StatusOK || decodeBody(t, status)["setup"] != false {
		t.Errorf("status after a refused setup = %d %s, want setup false", status.Code, status.Body.String())
	}
}

// TestRequestAccount_Endpoint drives POST /auth/request-account through each
// outcome: refused before setup, created with an event and no phrase, refused
// for a taken or invalid name, and refused once an admin turns requests off.
// GET /auth/status reports the toggle as it changes.
func TestRequestAccount_Endpoint(t *testing.T) {
	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	ctx := context.Background()
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database: database,
			EventBus: bus,
			Settings: settings,
		})),
	)
	post := func(username, authKey string) int {
		t.Helper()
		return postJSON(engine, "/api/v1/auth/request-account", map[string]string{"username": username, "authKey": authKey, "recoveryKey": dbtest.AuthKey(username + "-phrase")}).Code
	}
	statusBody := func() map[string]any {
		t.Helper()
		w := getPath(engine, "/api/v1/auth/status")
		return decodeBody(t, w)
	}

	if got := post("bob", dbtest.AuthKey("bob-password")); got != http.StatusNotFound {
		t.Errorf("request before setup = %d, want 404", got)
	}
	if body := statusBody(); len(body) != 1 || body["setup"] != false {
		t.Errorf("status before setup = %v, want only setup=false", body)
	}

	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	if body := statusBody(); body["accessRequestsEnabled"] != true {
		t.Errorf("status after setup = %v, want accessRequestsEnabled=true", body)
	}

	w := postJSON(engine, "/api/v1/auth/request-account", map[string]string{"username": "bob", "authKey": dbtest.AuthKey("bob-password"), "recoveryKey": dbtest.AuthKey("bob-phrase")})
	if w.Code != http.StatusCreated {
		t.Fatalf("request = %d, want 201: %s", w.Code, w.Body.String())
	}
	if body := decodeBody(t, w); len(body) != 0 {
		t.Errorf("request body %s, want an empty object: the app made the phrase", w.Body.String())
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventAccountChanged {
			t.Errorf("event = %q, want account_changed", evt.Kind)
		}
	default:
		t.Error("a new request published no account_changed")
	}
	if user, err := database.Queries.GetUserByUsername(ctx, "bob"); err != nil || user.Status != authutil.StatusPending {
		t.Errorf("bob = %+v (err %v), want a pending row", user, err)
	}

	for _, tc := range []struct {
		name, username, authKey string
		want                    int
	}{
		{"pending name", "bob", dbtest.AuthKey("other-password"), http.StatusConflict},
		{"account name", "admin", dbtest.AuthKey("other-password"), http.StatusConflict},
		{"invalid name", "../x", dbtest.AuthKey("long-enough"), http.StatusBadRequest},
		{"malformed key", "carol", "short", http.StatusBadRequest},
		{"missing key", "carol", "", http.StatusBadRequest},
	} {
		if got := post(tc.username, tc.authKey); got != tc.want {
			t.Errorf("%s = %d, want %d", tc.name, got, tc.want)
		}
	}

	if err := settings.SetAccessRequestsEnabled(false); err != nil {
		t.Fatal(err)
	}
	if got := post("carol", dbtest.AuthKey("carol-password")); got != http.StatusNotFound {
		t.Errorf("request with requests off = %d, want 404", got)
	}
	if body := statusBody(); body["accessRequestsEnabled"] != false {
		t.Errorf("status with requests off = %v, want accessRequestsEnabled=false", body)
	}
}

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

// TestLoginUser_NoPhraseFromTheQuark checks POST /auth/login never hands out
// a recovery phrase (#2430): an admin-created account's sign-ins say
// legacyRecovery instead, so the app gives it a recovery key, and the body is
// only the token and that flag.
func TestLoginUser_NoPhraseFromTheQuark(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	files := vfstest.NewMemVFS("files")
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: files, Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), RecoveryKey: dbtest.AuthKey("admin-phrase"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: dbtest.AuthKey("initial-password"), SaltSecret: dbtest.SaltSecret, Files: files}); err != nil {
		t.Fatal(err)
	}
	engine := newPublicAuthEngine(t, database)
	login := func(username, password string) map[string]any {
		t.Helper()
		w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": username, "authKey": dbtest.AuthKey(password)})
		if w.Code != http.StatusOK {
			t.Fatalf("login %s = %d: %s", username, w.Code, w.Body.String())
		}
		return decodeBody(t, w)
	}

	for range 2 {
		if bob := login("bob", "initial-password"); len(bob) != 2 || bob["token"] == "" || bob["legacyRecovery"] != true {
			t.Errorf("bob's login body = %v, want only a token and legacyRecovery true", bob)
		}
	}
	if founder := login("admin", "admin-password"); len(founder) != 2 || founder["legacyRecovery"] != false {
		t.Errorf("founder login body = %v, want only a token and legacyRecovery false", founder)
	}
}
