package storage_test

// cspell:ignore backblazeb

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

const (
	offsiteAccessKeyID = "0041a2b3c4d5e6f0000000001"
	offsiteSecretKey   = "K004SecretSecretSecretSecretSecret"
	offsiteRecoveryKey = "abandon ability able about above absent absorb abstract absurd abuse access accident account accuse achieve acid"
)

// offsiteEngine serves the admin storage routes to an admin who signs in
// with adminPassword, over a fake bucket.
type offsiteEngine struct {
	*gin.Engine
	database *db.DatabaseSqlc
	fake     *backup.FakeResticRunner
	bucket   *vfstest.MemVFS
}

// offsiteAfternoon is 14:00 in the time zone [offsiteBody] sets, outside the
// overnight window; offsiteNight is 02:00 the next morning, inside it.
var (
	offsiteAfternoon = time.Date(2026, 11, 10, 20, 0, 0, 0, time.UTC)
	offsiteNight     = time.Date(2026, 11, 11, 8, 0, 0, 0, time.UTC)
)

// newOffsiteEngine serves the routes with the clock stopped at now, so the
// overnight schedule does not depend on when the test runs.
func newOffsiteEngine(t *testing.T, now time.Time) offsiteEngine {
	t.Helper()
	clock := func() time.Time { return now }
	// The machine key sealing the access keys goes in the data directory.
	dataDir := t.TempDir()
	database := dbtest.NewDB(t)
	hash, err := authutil.HashKey(dbtest.AuthKey(adminPassword))
	if err != nil {
		t.Fatal(err)
	}
	admin, err := database.Queries.CreateUser(context.Background(),
		db.CreateUserParams{Username: "admin", AuthKeyHash: hash, RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	// The queue queues copies and runs none.
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database})
	queue.Register(jobutil.RegisterParams{Kind: backup.Kind, Handler: backup.NewHandler(backup.NewHandlerParams{Database: database, Now: clock, DataDir: dataDir})})
	e := offsiteEngine{
		database: database,
		fake:     backup.NewFakeResticRunner(),
		bucket:   vfstest.NewMemVFS(vfs.FilesNamespace("the-bucket")),
	}
	e.Engine = testkit.NewTestEngine(
		testkit.WithUser(admin.ID, "admin"),
		testkit.WithPrincipal(accessutil.Principal{UserID: admin.ID, IsAdmin: true}),
		testkit.WithRouter(storage.NewAdminRouter(storage.Deps{
			Database: database,
			JobQueue: queue,
			Now:      clock,
			DataDir:  dataDir,
			Offsite: func(backup.OffsiteRepository) (backup.OffsiteRunner, vfs.VFS) {
				return e.fake, e.bucket
			},
		})),
	)
	return e
}

func (e offsiteEngine) put(body map[string]string) *httptest.ResponseRecorder {
	return testkit.DoJSON(e.Engine, http.MethodPut, "/api/v1/storage/offsite", body)
}

func (e offsiteEngine) status(t *testing.T) backup.OffsiteStatus {
	t.Helper()
	w := testkit.DoGet(e.Engine, "/api/v1/storage/offsite")
	var status backup.OffsiteStatus
	if err := json.Unmarshal(w.Body.Bytes(), &status); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET = %d %s (%v)", w.Code, w.Body.String(), err)
	}
	return status
}

func offsiteBody() map[string]string {
	return map[string]string{
		"provider": "backblaze-b2", "endpoint": "s3.us-west-004.backblazeb2.com", "bucket": "smith-family-quark",
		"accessKeyId": offsiteAccessKeyID, "secretAccessKey": offsiteSecretKey,
		"schedule": "overnight", "timeZone": "America/Chicago", "recoveryKey": offsiteRecoveryKey,
		"password": dbtest.AuthKey(adminPassword),
	}
}

// Setting up needs the admin's password again, saves nothing when refused,
// and never answers with a key.
func TestOffsite_SetUpOverHTTP(t *testing.T) {
	t.Parallel()
	e := newOffsiteEngine(t, offsiteAfternoon)
	if got := e.status(t); got.Configured || got.State != backup.OffsiteNotSetUp {
		t.Fatalf("before = %+v, want not set up", got)
	}

	refusals := []struct {
		name   string
		change func(map[string]string)
		want   int
	}{
		{"no password", func(b map[string]string) { delete(b, "password") }, http.StatusForbidden},
		{"wrong password", func(b map[string]string) { b["password"] = dbtest.AuthKey("not-the-password") }, http.StatusForbidden},
		{"raw password", func(b map[string]string) { b["password"] = adminPassword }, http.StatusUpgradeRequired},
		{"plain http", func(b map[string]string) { b["endpoint"] = "http://s3.example.com" }, http.StatusBadRequest},
		{"no recovery key", func(b map[string]string) { delete(b, "recoveryKey") }, http.StatusBadRequest},
		{"too large", func(b map[string]string) { b["bucket"] = strings.Repeat("a", 5<<10) }, http.StatusRequestEntityTooLarge},
	}
	for _, tc := range refusals {
		body := offsiteBody()
		tc.change(body)
		if w := e.put(body); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
		if e.status(t).Configured {
			t.Fatalf("%s: a refused setup was saved", tc.name)
		}
	}
	if has, _ := e.fake.HasKey(t.Context(), e.bucket, offsiteRecoveryKey); has {
		t.Error("a refused setup added the recovery key")
	}

	w := e.put(offsiteBody())
	if w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s, want 200", w.Code, w.Body.String())
	}
	for _, secret := range []string{offsiteAccessKeyID, offsiteSecretKey, "abandon", "accessKeyId", "secretAccessKey", "recoveryKey", "credentials"} {
		if strings.Contains(w.Body.String(), secret) {
			t.Errorf("the answer holds %q: %s", secret, w.Body.String())
		}
	}
	got := e.status(t)
	if !got.Configured || !got.HasRecoveryKey || got.Bucket != "smith-family-quark" || got.Schedule != "overnight" ||
		got.Speed != "faster" || got.NextCopyAt == nil {
		t.Errorf("after setup = %+v", got)
	}
	if has, err := e.fake.HasKey(t.Context(), e.bucket, offsiteRecoveryKey); err != nil || !has {
		t.Errorf("recovery key added = %v, %v; want true", has, err)
	}
	row, err := e.database.Queries.GetSetting(t.Context(), "offsiteTarget:cloud")
	if err != nil || strings.Contains(row, offsiteSecretKey) || strings.Contains(row, offsiteAccessKeyID) || strings.Contains(row, "abandon") {
		t.Errorf("settings row = %s, %v; want no key in the clear", row, err)
	}
}

// A copy starts by hand, a second is a 409, and the off-site backup cannot be
// turned off under one; with none running it turns off for the admin's
// password alone, and then is a 404.
func TestOffsite_CopyNowAndTurnOff(t *testing.T) {
	t.Parallel()
	e := newOffsiteEngine(t, offsiteAfternoon)
	start := func() *httptest.ResponseRecorder {
		return testkit.DoJSON(e.Engine, http.MethodPost, "/api/v1/storage/offsite/backup", nil)
	}
	turnOffWith := func(body any) *httptest.ResponseRecorder {
		return testkit.DoJSON(e.Engine, http.MethodDelete, "/api/v1/storage/offsite", body)
	}
	turnOff := func() *httptest.ResponseRecorder {
		return turnOffWith(map[string]string{"password": dbtest.AuthKey(adminPassword)})
	}
	if w := start(); w.Code != http.StatusNotFound {
		t.Fatalf("copy with nothing set up = %d %s, want 404", w.Code, w.Body.String())
	}
	if w := e.put(offsiteBody()); w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s", w.Code, w.Body.String())
	}

	w := start()
	var started struct {
		JobID string `json:"jobId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &started); w.Code != http.StatusAccepted || err != nil || started.JobID == "" {
		t.Fatalf("copy now = %d %s, want 202 and a job", w.Code, w.Body.String())
	}
	if got := e.status(t); got.State != backup.OffsiteCopying || got.JobID != started.JobID {
		t.Errorf("status = %+v, want copying as job %s", got, started.JobID)
	}
	if w := start(); w.Code != http.StatusConflict {
		t.Errorf("second copy = %d %s, want 409", w.Code, w.Body.String())
	}
	if w := turnOff(); w.Code != http.StatusConflict {
		t.Errorf("turn off under a copy = %d %s, want 409", w.Code, w.Body.String())
	}

	if _, err := e.database.Db.Exec(`UPDATE jobs SET status = 'canceled' WHERE status = 'pending'`); err != nil {
		t.Fatal(err)
	}
	refusals := []struct {
		name string
		body any
		want int
	}{
		{"no body", nil, http.StatusBadRequest},
		{"no password", map[string]string{}, http.StatusForbidden},
		{"wrong password", map[string]string{"password": dbtest.AuthKey("not-the-password")}, http.StatusForbidden},
		{"raw password", map[string]string{"password": adminPassword}, http.StatusUpgradeRequired},
	}
	for _, tc := range refusals {
		if w := turnOffWith(tc.body); w.Code != tc.want {
			t.Errorf("turn off with %s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
		if !e.status(t).Configured {
			t.Fatalf("turn off with %s: a refused request turned it off", tc.name)
		}
	}
	if w := turnOff(); w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"state":"not-set-up"`) {
		t.Errorf("turn off = %d %s, want 200 and not set up", w.Code, w.Body.String())
	}
	if w := turnOff(); w.Code != http.StatusNotFound {
		t.Errorf("turn off twice = %d %s, want 404", w.Code, w.Body.String())
	}
}

// Set up inside the overnight window, the schedule starts the first copy at
// once, and a copy asked for by hand is a 409. The clock is the router's:
// read from the machine, this failed the tests above between 01:00 and 06:00
// in Chicago.
func TestOffsite_SetUpInsideTheWindowStartsTheCopy(t *testing.T) {
	t.Parallel()
	e := newOffsiteEngine(t, offsiteNight)
	if w := e.put(offsiteBody()); w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s", w.Code, w.Body.String())
	}
	if got := e.status(t); got.State != backup.OffsiteCopying || got.JobID == "" {
		t.Errorf("status = %+v, want the first copy started", got)
	}
	if w := testkit.DoJSON(e.Engine, http.MethodPost, "/api/v1/storage/offsite/backup", nil); w.Code != http.StatusConflict {
		t.Errorf("copy now = %d %s, want 409", w.Code, w.Body.String())
	}
}
