package auth_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/totputil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

func newTotpTestEngine(t *testing.T, database *db.DatabaseSqlc, guard *ratelimitutil.LoginGuard, now *time.Time, caller *db.User) *gin.Engine {
	t.Helper()
	opts := []testkit.EngineOption{
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database:   database,
			LoginGuard: guard,
			Now:        func() time.Time { return *now },
			Settings:   settingsutil.NewStore(database.Queries),
		})),
	}
	if caller != nil {
		opts = append(opts, testkit.WithUser(caller.ID, caller.Username))
	}
	return testkit.NewTestEngine(opts...)
}

func doAuthedJSON(engine *gin.Engine, method, path string, body any) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, method, path, body)
}

func TestTotpLifecycleLoginReplayLockoutAndDisable(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	authKey := dbtest.AuthKey("alice-password")
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "alice",
		AuthKey:    authKey,
		SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatal(err)
	}
	alice := userByName(t, database.Queries, "alice")

	now := time.Unix(1_700_000_010, 0).UTC()
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Now:           func() time.Time { return now },
		PairThreshold: 3,
		BaseLockout:   60 * time.Second,
	})
	publicEngine := newTotpTestEngine(t, database, guard, &now, nil)
	authedEngine := newTotpTestEngine(t, database, guard, &now, &alice)

	// Unauthenticated calls are rejected.
	if w := getPath(publicEngine, "/api/v0/auth/totp"); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated GET /auth/totp = %d, want 401", w.Code)
	}
	if w := postJSON(publicEngine, "/api/v0/auth/totp/setup", map[string]string{"password": authKey}); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated POST /auth/totp/setup = %d, want 401", w.Code)
	}

	// Initially disabled, never exposing secret.
	statusResp := getPath(authedEngine, "/api/v0/auth/totp")
	if statusResp.Code != http.StatusOK {
		t.Fatalf("GET /auth/totp = %d: %s", statusResp.Code, statusResp.Body.String())
	}
	statusBody := decodeBody(t, statusResp)
	if statusBody["enabled"] != false {
		t.Fatalf("initial status = %v, want enabled=false", statusBody)
	}
	if _, hasSecret := statusBody["secret"]; hasSecret {
		t.Fatal("GET /auth/totp must never return secret")
	}

	// Verify before setup fails with 400.
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/verify", map[string]string{"code": "123456"}); w.Code != http.StatusBadRequest {
		t.Fatalf("verify without setup = %d, want 400", w.Code)
	}

	// Setup rejects wrong password (403) and raw password (426).
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/setup", map[string]string{"password": dbtest.AuthKey("wrong")}); w.Code != http.StatusForbidden {
		t.Fatalf("setup wrong password = %d, want 403", w.Code)
	}
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/setup", map[string]string{"password": "alice-password"}); w.Code != http.StatusUpgradeRequired {
		t.Fatalf("setup raw password = %d, want 426", w.Code)
	}

	// Setup succeeds and returns secret + otpauthUri once.
	setupResp := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/setup", map[string]string{"password": authKey})
	if setupResp.Code != http.StatusOK {
		t.Fatalf("POST /auth/totp/setup = %d: %s", setupResp.Code, setupResp.Body.String())
	}
	setupBody := decodeBody(t, setupResp)
	secret, _ := setupBody["secret"].(string)
	otpauthURI, _ := setupBody["otpauthUri"].(string)
	if len(secret) != 32 || setupBody["issuer"] != "Quark" || setupBody["accountName"] != "alice" {
		t.Fatalf("unexpected setup payload: %v", setupBody)
	}
	if !strings.HasPrefix(otpauthURI, "otpauth://totp/Quark:alice?secret="+secret) {
		t.Fatalf("unexpected otpauthUri: %q", otpauthURI)
	}

	// Pending setup does not yet require 2FA on login and GET /auth/totp still says false.
	if w := getPath(authedEngine, "/api/v0/auth/totp"); decodeBody(t, w)["enabled"] != false {
		t.Fatalf("pending setup reported enabled=true")
	}

	// Wrong verify code fails with 400.
	code0, err := totputil.CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	wrongCode := "000000"
	if code0 == wrongCode {
		wrongCode = "999999"
	}
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/verify", map[string]string{"code": wrongCode}); w.Code != http.StatusBadRequest {
		t.Fatalf("verify wrong code = %d, want 400", w.Code)
	}

	// Valid verify code enables TOTP atomically.
	verifyResp := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/verify", map[string]string{"code": code0})
	if verifyResp.Code != http.StatusOK {
		t.Fatalf("POST /auth/totp/verify = %d: %s", verifyResp.Code, verifyResp.Body.String())
	}
	verifyBody := decodeBody(t, verifyResp)
	if verifyBody["enabled"] != true || verifyBody["enabledAt"] == "" {
		t.Fatalf("unexpected verify response: %v", verifyBody)
	}

	// Status now reports enabled=true with enabledAt and no secret.
	statusAfter := decodeBody(t, getPath(authedEngine, "/api/v0/auth/totp"))
	if statusAfter["enabled"] != true || statusAfter["enabledAt"] == "" {
		t.Fatalf("GET /auth/totp after verify = %v", statusAfter)
	}
	if _, hasSecret := statusAfter["secret"]; hasSecret {
		t.Fatal("GET /auth/totp exposed secret after enable")
	}

	// Setup and verify while already enabled both return 409 Conflict.
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/setup", map[string]string{"password": authKey}); w.Code != http.StatusConflict {
		t.Fatalf("setup while enabled = %d, want 409", w.Code)
	}
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/verify", map[string]string{"code": code0}); w.Code != http.StatusConflict {
		t.Fatalf("verify while enabled = %d, want 409", w.Code)
	}

	// Wrong password on login does NOT reveal totpRequired.
	wrongPwResp := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": dbtest.AuthKey("wrong")})
	if wrongPwResp.Code != http.StatusUnauthorized {
		t.Fatalf("wrong password = %d, want 401", wrongPwResp.Code)
	}
	if wrongPwBody := decodeBody(t, wrongPwResp); wrongPwBody["totpRequired"] == true {
		t.Fatal("wrong password leaked totpRequired=true")
	}

	// Right password without totpCode returns 401 with totpRequired=true and code=totp_required, and NO token or cookie.
	challengeResp := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey})
	if challengeResp.Code != http.StatusUnauthorized {
		t.Fatalf("login without totpCode = %d, want 401: %s", challengeResp.Code, challengeResp.Body.String())
	}
	challengeBody := decodeBody(t, challengeResp)
	if challengeBody["totpRequired"] != true || challengeBody["code"] != "totp_required" {
		t.Fatalf("challenge body = %v, want totpRequired=true code=totp_required", challengeBody)
	}
	if _, hasToken := challengeBody["token"]; hasToken || len(challengeResp.Result().Cookies()) != 0 {
		t.Fatal("totp challenge issued a session token or cookie")
	}

	// HTTP Basic auth cannot bypass enabled TOTP.
	if _, err := authutil.AuthenticateBasic(ctx, authutil.AuthenticateBasicParams{
		Queries:  database.Queries,
		Username: "alice",
		Password: authKey,
	}); err != authutil.ErrTotpRequired {
		t.Fatalf("AuthenticateBasic with TOTP enabled = %v, want ErrTotpRequired", err)
	}

	// Replaying the enrollment code (same step) is rejected and counts toward LoginGuard.
	replayResp := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey, "totpCode": code0})
	if replayResp.Code != http.StatusUnauthorized || decodeBody(t, replayResp)["code"] != "invalid_totp_code" {
		t.Fatalf("replayed enrollment code = %d %s, want 401 invalid_totp_code", replayResp.Code, replayResp.Body.String())
	}

	// Advance to next step so a fresh code is valid; first trigger lockout with wrong TOTP codes.
	// Note: wrongPwResp (1) + replayResp (2) + 1 more wrong TOTP (3) reaches PairThreshold=3.
	now = now.Add(30 * time.Second)
	code1, err := totputil.CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	badCode1 := "000000"
	if code1 == badCode1 {
		badCode1 = "111111"
	}
	if w := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey, "totpCode": badCode1}); w.Code != http.StatusUnauthorized {
		t.Fatalf("3rd failure = %d, want 401", w.Code)
	}
	// Now locked out: even valid credentials + valid TOTP returns 429 with Retry-After and no token.
	lockedResp := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey, "totpCode": code1})
	if lockedResp.Code != http.StatusTooManyRequests || lockedResp.Header().Get("Retry-After") == "" {
		t.Fatalf("locked out login = %d Retry-After=%q, want 429 with Retry-After", lockedResp.Code, lockedResp.Header().Get("Retry-After"))
	}
	if _, hasToken := decodeBody(t, lockedResp)["token"]; hasToken {
		t.Fatal("locked out login returned token")
	}

	// Advance past lockout (60s -> +2 steps) and sign in with valid TOTP code.
	now = now.Add(60 * time.Second)
	code2, err := totputil.CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	loginOK := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey, "totpCode": code2})
	if loginOK.Code != http.StatusOK {
		t.Fatalf("login with valid TOTP = %d: %s", loginOK.Code, loginOK.Body.String())
	}
	if tok, _ := decodeBody(t, loginOK)["token"].(string); tok == "" {
		t.Fatal("successful TOTP login returned empty token")
	}

	// Replaying code2 immediately fails atomically (ConsumeTotpStep updates 0 rows).
	replay2 := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey, "totpCode": code2})
	if replay2.Code != http.StatusUnauthorized || decodeBody(t, replay2)["code"] != "invalid_totp_code" {
		t.Fatalf("replayed login code = %d %s, want 401 invalid_totp_code", replay2.Code, replay2.Body.String())
	}

	// Disable requires valid password AND unplayed valid TOTP code.
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/disable", map[string]string{"password": dbtest.AuthKey("wrong"), "code": code2}); w.Code != http.StatusForbidden {
		t.Fatalf("disable wrong password = %d, want 403", w.Code)
	}
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/disable", map[string]string{"password": authKey, "code": code2}); w.Code != http.StatusForbidden {
		t.Fatalf("disable replayed code = %d, want 403", w.Code)
	}

	now = now.Add(30 * time.Second)
	code3, err := totputil.CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	disableResp := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/disable", map[string]string{"password": authKey, "code": code3})
	if disableResp.Code != http.StatusOK || decodeBody(t, disableResp)["enabled"] != false {
		t.Fatalf("POST /auth/totp/disable = %d %s, want 200 enabled=false", disableResp.Code, disableResp.Body.String())
	}

	// Second disable returns 404.
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/disable", map[string]string{"password": authKey, "code": code3}); w.Code != http.StatusNotFound {
		t.Fatalf("disable when not enabled = %d, want 404", w.Code)
	}

	// Password-only login works again once disabled.
	afterDisable := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{"username": "alice", "authKey": authKey})
	if afterDisable.Code != http.StatusOK || decodeBody(t, afterDisable)["token"] == "" {
		t.Fatalf("login after disable = %d: %s", afterDisable.Code, afterDisable.Body.String())
	}
}

func TestRecoverAccountDisablesTotp(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	authKey := dbtest.AuthKey("original-password")
	recoveryKey := dbtest.AuthKey("apple-bread-cloud-delta-eagle-flame")
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:            database,
		Files:               vfstest.NewMemVFS("files"),
		Username:            "alice",
		AuthKey:             authKey,
		RecoveryKey:         recoveryKey,
		RecoveryPhraseWords: 16,
		SaltSecret:          dbtest.SaltSecret,
	}); err != nil {
		t.Fatal(err)
	}
	alice := userByName(t, database.Queries, "alice")
	now := time.Unix(1_700_000_010, 0).UTC()
	publicEngine := newTotpTestEngine(t, database, nil, &now, nil)
	authedEngine := newTotpTestEngine(t, database, nil, &now, &alice)

	// Enable TOTP on alice.
	setupBody := decodeBody(t, doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/setup", map[string]string{"password": authKey}))
	secret, _ := setupBody["secret"].(string)
	code, err := totputil.CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	if w := doAuthedJSON(authedEngine, http.MethodPost, "/api/v0/auth/totp/verify", map[string]string{"code": code}); w.Code != http.StatusOK {
		t.Fatalf("verify TOTP = %d: %s", w.Code, w.Body.String())
	}

	// Recover account via recoveryKey -> should clear user_totp.
	newAuthKey := dbtest.AuthKey("brand-new-password")
	recoverResp := postJSON(publicEngine, "/api/v0/auth/recover", map[string]string{
		"username":    "alice",
		"recoveryKey": recoveryKey,
		"newAuthKey":  newAuthKey,
	})
	if recoverResp.Code != http.StatusOK || decodeBody(t, recoverResp)["token"] == "" {
		t.Fatalf("POST /auth/recover = %d: %s", recoverResp.Code, recoverResp.Body.String())
	}

	// TOTP is now disabled and password-only login works with the new password.
	statusAfter := decodeBody(t, getPath(authedEngine, "/api/v0/auth/totp"))
	if statusAfter["enabled"] != false {
		t.Fatalf("GET /auth/totp after recover = %v, want enabled=false", statusAfter)
	}
	loginResp := postJSON(publicEngine, "/api/v0/auth/login", map[string]string{
		"username": "alice",
		"authKey":  newAuthKey,
	})
	if loginResp.Code != http.StatusOK || decodeBody(t, loginResp)["token"] == "" {
		t.Fatalf("login after recover = %d: %s", loginResp.Code, loginResp.Body.String())
	}
}
