package gdrive_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/gin-gonic/gin"
)

func TestGDriveRoutesLifecycleAndRevocation(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	storage := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	user := testkit.CreateUser(t, database, "alice")
	tokenDir := filepath.Join(t.TempDir(), "gdrive-tokens")

	var (
		mu      sync.Mutex
		revoked []string
	)
	oauthSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/token":
			_ = r.ParseForm()
			if r.FormValue("code") == "blocked" {
				w.WriteHeader(http.StatusBadRequest)
				_ = json.NewEncoder(w).Encode(map[string]string{"error": "policy_enforced"})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"access_token":  "at-route",
				"refresh_token": "rt-route",
				"expires_in":    3600,
			})
		case "/revoke":
			_ = r.ParseForm()
			mu.Lock()
			revoked = append(revoked, r.FormValue("token"))
			mu.Unlock()
			w.WriteHeader(http.StatusOK)
		default:
			http.NotFound(w, r)
		}
	}))
	defer oauthSrv.Close()

	fixedNow := time.Date(2026, 12, 17, 10, 0, 0, 0, time.UTC)
	svc := gdrive.NewService(gdrive.Config{
		APIBaseURL:   oauthSrv.URL,
		OAuthBaseURL: oauthSrv.URL,
		TokenDir:     tokenDir,
		HTTPClient:   oauthSrv.Client(),
		Now:          func() time.Time { return fixedNow },
	})

	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: eventbus.New()})
	queue.Register(jobutil.RegisterParams{
		Kind: gdrive.Kind,
		Handler: gdrive.NewHandler(gdrive.NewHandlerParams{
			Database: database,
			Storage:  storage.Service,
			Registry: storage.Registry,
			Service:  svc,
		}),
	})

	principal := accessutil.System
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(gdrive.NewRouter(gdrive.Deps{
			Database:    database,
			JobQueue:    queue,
			Storage:     storage.Service,
			VFSRegistry: storage.Registry,
			Service:     svc,
		})),
	)

	// 1. GET /gdrive/config lists internal drive and relayConfigured=false.
	cfgW := testkit.DoJSON(engine, http.MethodGet, "/api/v0/gdrive/config", nil)
	if cfgW.Code != http.StatusOK {
		t.Fatalf("GET /gdrive/config = %d: %s", cfgW.Code, cfgW.Body.String())
	}
	cfg := testkit.DecodeJSON[gdrive.ConfigResponse](t, cfgW)
	if cfg.RelayConfigured {
		t.Error("RelayConfigured = true, want false")
	}
	if len(cfg.Drives) == 0 || !cfg.Drives[0].IsInternal {
		t.Fatalf("Drives = %+v, want internal drive first", cfg.Drives)
	}

	// 2. POST /gdrive/auth/start returns state + S256 authUrl.
	authW := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/auth/start", gdrive.StartAuthRequest{
		Mode:         gdrive.AuthModeDesktop,
		ClientID:     "desktop-cid",
		ClientSecret: "desktop-secret",
	})
	if authW.Code != http.StatusOK {
		t.Fatalf("POST /gdrive/auth/start = %d: %s", authW.Code, authW.Body.String())
	}
	authRes := testkit.DecodeJSON[gdrive.StartAuthResult](t, authW)
	if authRes.State == "" || !strings.Contains(authRes.AuthURL, "code_challenge_method=S256") {
		t.Fatalf("unexpected authRes: %+v", authRes)
	}

	// 3. POST /gdrive/imports creates dated folder, saves token, queues job.
	startW := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/imports", gdrive.StartImportRequest{
		DeviceSerial:      "",
		State:             authRes.State,
		CodeOrRedirectURL: fmt.Sprintf("http://127.0.0.1/?code=ok-code&state=%s", authRes.State),
	})
	if startW.Code != http.StatusAccepted {
		t.Fatalf("POST /gdrive/imports = %d: %s", startW.Code, startW.Body.String())
	}
	started := testkit.DecodeJSON[gdrive.ImportJobResponse](t, startW)
	if started.RelPath != "Google Drive 2026-12-17" || started.JobID == 0 {
		t.Fatalf("unexpected started response: %+v", started)
	}

	// Verify tokenId is redacted from public JobQueue.Get response.
	gotJob, err := queue.Get(context.Background(), jobutil.GetParams{ID: started.JobID})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(gotJob.Job.Params), "tok-") {
		t.Fatalf("tokenId leaked in Job.Params: %s", string(gotJob.Job.Params))
	}

	// 4. GET /gdrive/imports shows the queued import with HasToken=true.
	listW := testkit.DoJSON(engine, http.MethodGet, "/api/v0/gdrive/imports", nil)
	if listW.Code != http.StatusOK {
		t.Fatalf("GET /gdrive/imports = %d", listW.Code)
	}
	listed := testkit.DecodeJSON[[]gdrive.ImportJobView](t, listW)
	if len(listed) != 1 || listed[0].ID != started.JobID || !listed[0].HasToken {
		t.Fatalf("listed = %+v, want 1 job with HasToken=true", listed)
	}

	// 5. POST /gdrive/imports/:id/cancel cancels job, revokes at Google, deletes token.
	cancelW := testkit.DoJSON(engine, http.MethodPost, fmt.Sprintf("/api/v0/gdrive/imports/%d/cancel", started.JobID), nil)
	if cancelW.Code != http.StatusOK {
		t.Fatalf("POST /gdrive/imports/:id/cancel = %d: %s", cancelW.Code, cancelW.Body.String())
	}
	canceled := testkit.DecodeJSON[gdrive.ImportJobView](t, cancelW)
	if canceled.Status != string(jobutil.StatusCanceled) || canceled.HasToken {
		t.Fatalf("canceled = %+v, want canceled and HasToken=false", canceled)
	}
	mu.Lock()
	gotRevoked := append([]string(nil), revoked...)
	mu.Unlock()
	if len(gotRevoked) == 0 || gotRevoked[0] != "rt-route" {
		t.Errorf("revoked = %v, want rt-route", gotRevoked)
	}

	// 6. policy_enforced returns 403 with Takeout #904 guidance.
	authW2 := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/auth/start", gdrive.StartAuthRequest{
		Mode:     gdrive.AuthModeDesktop,
		ClientID: "desktop-cid",
	})
	authRes2 := testkit.DecodeJSON[gdrive.StartAuthResult](t, authW2)
	peW := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/imports", gdrive.StartImportRequest{
		State:             authRes2.State,
		CodeOrRedirectURL: "blocked",
	})
	if peW.Code != http.StatusForbidden || !strings.Contains(peW.Body.String(), "Advanced Protection") {
		t.Fatalf("policy_enforced response = %d %s, want 403 mentioning Advanced Protection", peW.Code, peW.Body.String())
	}

	// 7. Read-only user cannot start an import onto internal drive.
	principal = accessutil.Principal{UserID: user.ID}
	authW3 := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/auth/start", gdrive.StartAuthRequest{
		Mode:     gdrive.AuthModeDesktop,
		ClientID: "desktop-cid",
	})
	authRes3 := testkit.DecodeJSON[gdrive.StartAuthResult](t, authW3)
	forbW := testkit.DoJSON(engine, http.MethodPost, "/api/v0/gdrive/imports", gdrive.StartImportRequest{
		State:             authRes3.State,
		CodeOrRedirectURL: "ok-code",
	})
	if forbW.Code != http.StatusForbidden {
		t.Fatalf("non-writable user start = %d, want 403", forbW.Code)
	}
}
